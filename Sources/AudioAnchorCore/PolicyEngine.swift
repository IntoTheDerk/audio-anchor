import Foundation

public enum EngineAction: Equatable, Sendable {
    case setDefaultDevice(direction: AudioDirection, device: AudioDeviceInfo)
    case muteOutputDevice(device: AudioDeviceInfo, disconnectedName: String)
    case showManualChangePrompt(PendingManualChange)
    case dismissManualChangePrompt(direction: AudioDirection)
}

public final class PolicyEngine {
    public private(set) var config: AppConfig
    public private(set) var connectedDevices: [AudioDirection: [AudioDeviceInfo]]
    public private(set) var activeOverrides: [AudioDirection: ManualOverride]
    public private(set) var pendingPrompts: [AudioDirection: PendingManualChange]

    private var lastKnownActiveUID: [AudioDirection: String] = [:]
    private var lastKnownActiveOutputDevice: AudioDeviceInfo?
    private var lastTopologyChangeAt: [AudioDirection: Date] = [:]
    private var lastSelfSwitch: [AudioDirection: (uid: String, at: Date)] = [:]
    private var lastAutoMutedDisconnectUID: String?

    private let selfEchoSuppressionSeconds: TimeInterval = 1.5

    public init(config: AppConfig) {
        self.config = config.normalized()
        self.connectedDevices = [.output: [], .input: []]
        self.activeOverrides = [:]
        self.pendingPrompts = [:]
    }

    // MARK: - Priority Resolution

    public func rank(of uid: String, direction: AudioDirection) -> Int {
        let entries = config.priorityList(for: direction)
        if let idx = entries.firstIndex(where: {
            if case .device(let entryUID, _, _) = $0 {
                return entryUID == uid
            }
            return false
        }) {
            return idx
        }
        if let placeholderIdx = entries.firstIndex(where: { $0.isUnknownPlaceholder }) {
            return placeholderIdx
        }
        return entries.count
    }

    public func isKnownDevice(uid: String, direction: AudioDirection) -> Bool {
        config.priorityList(for: direction).contains {
            if case .device(let entryUID, _, _) = $0 {
                return entryUID == uid
            }
            return false
        }
    }

    public func resolvePreferred(
        for direction: AudioDirection,
        connected: [AudioDeviceInfo]? = nil,
        currentDefaultUID: String? = nil
    ) -> AudioDeviceInfo? {
        let pool = connected ?? connectedDevices[direction] ?? []
        guard !pool.isEmpty else { return nil }

        let ranked = pool.map { ($0, rank(of: $0.uid, direction: direction)) }
        guard let minRank = ranked.map(\.1).min() else { return nil }

        let tied = ranked.filter { $0.1 == minRank }.map(\.0)
        if let currentDefaultUID, let currentMatch = tied.first(where: { $0.uid == currentDefaultUID }) {
            return currentMatch
        }

        return tied.sorted { lhs, rhs in
            if lhs.name != rhs.name {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return lhs.uid < rhs.uid
        }.first
    }

    // MARK: - Initial Sync & Config Updates

    @discardableResult
    public func syncInitialState(
        outputs: [AudioDeviceInfo],
        inputs: [AudioDeviceInfo],
        currentOutputUID: String?,
        currentInputUID: String?,
        now: Date
    ) -> [EngineAction] {
        connectedDevices[.output] = outputs
        connectedDevices[.input] = inputs

        if let currentOutputUID {
            lastKnownActiveUID[.output] = currentOutputUID
            lastKnownActiveOutputDevice = outputs.first(where: { $0.uid == currentOutputUID })
        }
        if let currentInputUID {
            lastKnownActiveUID[.input] = currentInputUID
        }

        var actions: [EngineAction] = []
        actions.append(contentsOf: enforceIfNeeded(direction: .output, currentDefaultUID: currentOutputUID, now: now))
        actions.append(contentsOf: enforceIfNeeded(direction: .input, currentDefaultUID: currentInputUID, now: now))
        return actions
    }

    @discardableResult
    public func updateConfig(
        _ newConfig: AppConfig,
        currentOutputUID: String?,
        currentInputUID: String?,
        now: Date
    ) -> [EngineAction] {
        config = newConfig.normalized()
        var actions: [EngineAction] = []

        for direction in AudioDirection.allCases {
            let currentUID = direction == .output ? currentOutputUID : currentInputUID
            let preferred = resolvePreferred(for: direction, currentDefaultUID: currentUID)

            if !config.isEnforced(direction: direction) {
                if pendingPrompts.removeValue(forKey: direction) != nil {
                    actions.append(.dismissManualChangePrompt(direction: direction))
                }
                continue
            }

            if let override = activeOverrides[direction] {
                if let preferred, preferred.uid == override.targetUID {
                    activeOverrides.removeValue(forKey: direction)
                } else {
                    continue
                }
            }

            if let prompt = pendingPrompts[direction], let preferred, prompt.newDevice.uid == preferred.uid {
                pendingPrompts.removeValue(forKey: direction)
                actions.append(.dismissManualChangePrompt(direction: direction))
            }

            if pendingPrompts[direction] == nil {
                actions.append(contentsOf: enforceIfNeeded(direction: direction, currentDefaultUID: currentUID, now: now))
            }
        }

        return actions
    }

    // MARK: - Hardware Events

    @discardableResult
    public func handleDevicesChanged(
        direction: AudioDirection,
        devices: [AudioDeviceInfo],
        currentDefaultUID: String?,
        now: Date
    ) -> [EngineAction] {
        let oldDevices = connectedDevices[direction] ?? []
        let oldUIDs = Set(oldDevices.map(\.uid))
        let newUIDs = Set(devices.map(\.uid))

        let addedUIDs = newUIDs.subtracting(oldUIDs)
        let removedUIDs = oldUIDs.subtracting(newUIDs)

        connectedDevices[direction] = devices

        if !addedUIDs.isEmpty || !removedUIDs.isEmpty {
            lastTopologyChangeAt[direction] = now
        }

        var actions: [EngineAction] = []

        // Check auto-mute on output disconnect before clearing active state.
        var mutedTargetUID: String?
        if direction == .output {
            if let prevOut = lastKnownActiveOutputDevice,
               removedUIDs.contains(prevOut.uid),
               lastAutoMutedDisconnectUID != prevOut.uid,
               shouldMuteOnDisconnect(device: prevOut) {
                lastAutoMutedDisconnectUID = prevOut.uid
                if let fallback = resolveTargetAfterDisconnect(currentDefaultUID: currentDefaultUID) {
                    if currentDefaultUID != fallback.uid {
                        actions.append(contentsOf: emitSelfSwitch(direction: .output, device: fallback, now: now))
                    }
                    actions.append(.muteOutputDevice(device: fallback, disconnectedName: prevOut.name))
                    mutedTargetUID = fallback.uid
                }
            }
            if !addedUIDs.isEmpty, let lastMuted = lastAutoMutedDisconnectUID, addedUIDs.contains(lastMuted) {
                lastAutoMutedDisconnectUID = nil
            }
        }

        // If a pending prompt's new or preferred device disappeared, dismiss it cleanly.
        if let prompt = pendingPrompts[direction] {
            if !newUIDs.contains(prompt.newDevice.uid) || !newUIDs.contains(prompt.expectedPreferred.uid) {
                pendingPrompts.removeValue(forKey: direction)
                actions.append(.dismissManualChangePrompt(direction: direction))
            }
        }

        // Handle active override lifecycle on topology change.
        if let override = activeOverrides[direction] {
            if removedUIDs.contains(override.targetUID) {
                activeOverrides.removeValue(forKey: direction)
            } else if config.reassertOnHigherPriorityConnect {
                let overrideRank = rank(of: override.targetUID, direction: direction)
                let newlyConnectedHigherPriority = devices.contains { device in
                    addedUIDs.contains(device.uid)
                        && !override.connectedAtStart.contains(device.uid)
                        && rank(of: device.uid, direction: direction) < overrideRank
                }
                if newlyConnectedHigherPriority {
                    activeOverrides.removeValue(forKey: direction)
                }
            }
        }

        // Enforce priority if not currently overridden or waiting on a valid manual prompt.
        let effectiveCurrentUID = mutedTargetUID ?? currentDefaultUID
        if config.isEnforced(direction: direction),
           activeOverrides[direction] == nil,
           pendingPrompts[direction] == nil {
            actions.append(contentsOf: enforceIfNeeded(direction: direction, currentDefaultUID: effectiveCurrentUID, now: now))
        }

        // Keep lastKnownActive updated if no switch was just emitted.
        if let effectiveCurrentUID,
           let currentDev = devices.first(where: { $0.uid == effectiveCurrentUID }),
           actions.allSatisfy({
               if case .setDefaultDevice(let d, _) = $0 { return d != direction }
               return true
           }) {
            lastKnownActiveUID[direction] = effectiveCurrentUID
            if direction == .output {
                lastKnownActiveOutputDevice = currentDev
            }
        }

        return actions
    }

    @discardableResult
    public func handleDefaultChanged(
        direction: AudioDirection,
        newDefaultUID: String?,
        connected: [AudioDeviceInfo],
        now: Date
    ) -> [EngineAction] {
        connectedDevices[direction] = connected
        guard let newDefaultUID else { return [] }

        // Suppress echoes of our own CoreAudio default-device switches.
        if let lastSelf = lastSelfSwitch[direction],
           lastSelf.uid == newDefaultUID,
           now.timeIntervalSince(lastSelf.at) <= selfEchoSuppressionSeconds {
            lastKnownActiveUID[direction] = newDefaultUID
            if direction == .output, let dev = connected.first(where: { $0.uid == newDefaultUID }) {
                lastKnownActiveOutputDevice = dev
            }
            return []
        }

        var actions: [EngineAction] = []
        let previousUID = lastKnownActiveUID[direction]
        let connectedUIDs = Set(connected.map(\.uid))

        // Detect output disconnect when DefaultChanged arrives before DevicesChanged.
        if direction == .output,
           let prevOut = lastKnownActiveOutputDevice,
           prevOut.uid != newDefaultUID,
           !connectedUIDs.contains(prevOut.uid),
           lastAutoMutedDisconnectUID != prevOut.uid,
           shouldMuteOnDisconnect(device: prevOut) {
            lastAutoMutedDisconnectUID = prevOut.uid
            lastTopologyChangeAt[.output] = now
            if let fallback = resolveTargetAfterDisconnect(currentDefaultUID: newDefaultUID) {
                if newDefaultUID != fallback.uid {
                    actions.append(contentsOf: emitSelfSwitch(direction: .output, device: fallback, now: now))
                }
                actions.append(.muteOutputDevice(device: fallback, disconnectedName: prevOut.name))
                return actions
            }
        }

        guard let newDevice = connected.first(where: { $0.uid == newDefaultUID }) else {
            return actions
        }

        let previousStillConnected = previousUID.map { connectedUIDs.contains($0) } ?? true
        let withinTopologyGrace: Bool = {
            guard let lastTopo = lastTopologyChangeAt[direction] else { return false }
            return now.timeIntervalSince(lastTopo) <= config.topologyGraceWindowSeconds
        }()

        // Update tracked active device.
        lastKnownActiveUID[direction] = newDefaultUID
        if direction == .output {
            lastKnownActiveOutputDevice = newDevice
            if newDefaultUID != lastAutoMutedDisconnectUID {
                lastAutoMutedDisconnectUID = nil
            }
        }

        guard config.isEnforced(direction: direction) else {
            return actions
        }

        // If topology just changed or previous device disappeared, treat as OS auto-switch and enforce silently.
        if withinTopologyGrace || !previousStillConnected {
            if activeOverrides[direction] == nil, pendingPrompts[direction] == nil {
                actions.append(contentsOf: enforceIfNeeded(direction: direction, currentDefaultUID: newDefaultUID, now: now))
            }
            return actions
        }

        guard let preferred = resolvePreferred(for: direction, currentDefaultUID: newDefaultUID) else {
            return actions
        }

        // User switched back to preferred device: complete any override or prompt.
        if newDevice.uid == preferred.uid {
            activeOverrides.removeValue(forKey: direction)
            if pendingPrompts.removeValue(forKey: direction) != nil {
                actions.append(.dismissManualChangePrompt(direction: direction))
            }
            return actions
        }

        // User switched to the already-active override target.
        if activeOverrides[direction]?.targetUID == newDevice.uid {
            return actions
        }

        // Genuine manual switch away from preferred (or away from current override).
        if previousUID == nil || previousUID == newDevice.uid {
            // No prior change baseline; enforce preferred silently.
            if activeOverrides[direction] == nil {
                actions.append(contentsOf: enforceIfNeeded(direction: direction, currentDefaultUID: newDefaultUID, now: now))
            }
            return actions
        }

        let prompt = PendingManualChange(
            direction: direction,
            newDevice: newDevice,
            expectedPreferred: preferred,
            detectedAt: now,
            autoRevertAt: now.addingTimeInterval(TimeInterval(config.promptAutoRevertSeconds))
        )
        pendingPrompts[direction] = prompt
        actions.append(.showManualChangePrompt(prompt))
        return actions
    }

    // MARK: - User Actions & Timers

    @discardableResult
    public func applyOverride(
        direction: AudioDirection,
        targetDevice: AudioDeviceInfo,
        duration: OverrideDuration,
        currentDefaultUID: String?,
        now: Date
    ) -> [EngineAction] {
        var actions: [EngineAction] = []

        if pendingPrompts.removeValue(forKey: direction) != nil {
            actions.append(.dismissManualChangePrompt(direction: direction))
        }

        let preferred = resolvePreferred(for: direction, currentDefaultUID: targetDevice.uid)
        if preferred?.uid == targetDevice.uid {
            activeOverrides.removeValue(forKey: direction)
        } else {
            let connectedUIDs = Set((connectedDevices[direction] ?? []).map(\.uid))
            activeOverrides[direction] = ManualOverride(
                direction: direction,
                targetUID: targetDevice.uid,
                targetName: targetDevice.name,
                startedAt: now,
                expiresAt: duration.expirationDate(from: now),
                connectedAtStart: connectedUIDs
            )
        }

        if currentDefaultUID != targetDevice.uid {
            actions.append(contentsOf: emitSelfSwitch(direction: direction, device: targetDevice, now: now))
        } else {
            lastKnownActiveUID[direction] = targetDevice.uid
            if direction == .output {
                lastKnownActiveOutputDevice = targetDevice
            }
        }

        return actions
    }

    @discardableResult
    public func revertToPreferred(
        direction: AudioDirection,
        currentDefaultUID: String?,
        now: Date
    ) -> [EngineAction] {
        var actions: [EngineAction] = []
        activeOverrides.removeValue(forKey: direction)
        if pendingPrompts.removeValue(forKey: direction) != nil {
            actions.append(.dismissManualChangePrompt(direction: direction))
        }
        actions.append(contentsOf: enforceIfNeeded(direction: direction, currentDefaultUID: currentDefaultUID, now: now))
        return actions
    }

    @discardableResult
    public func handleTick(
        now: Date,
        currentOutputUID: String?,
        currentInputUID: String?
    ) -> [EngineAction] {
        var actions: [EngineAction] = []

        for direction in AudioDirection.allCases {
            let currentUID = direction == .output ? currentOutputUID : currentInputUID

            if let prompt = pendingPrompts[direction], now >= prompt.autoRevertAt {
                pendingPrompts.removeValue(forKey: direction)
                actions.append(.dismissManualChangePrompt(direction: direction))
                if config.isEnforced(direction: direction) {
                    if let override = activeOverrides[direction],
                       let overrideDev = (connectedDevices[direction] ?? []).first(where: { $0.uid == override.targetUID }) {
                        if currentUID != overrideDev.uid {
                            actions.append(contentsOf: emitSelfSwitch(direction: direction, device: overrideDev, now: now))
                        }
                    } else {
                        actions.append(contentsOf: enforceIfNeeded(direction: direction, currentDefaultUID: currentUID, now: now))
                    }
                }
            }

            if let override = activeOverrides[direction],
               let expiresAt = override.expiresAt,
               now >= expiresAt {
                activeOverrides.removeValue(forKey: direction)
                if config.isEnforced(direction: direction) && pendingPrompts[direction] == nil {
                    actions.append(contentsOf: enforceIfNeeded(direction: direction, currentDefaultUID: currentUID, now: now))
                }
            }
        }

        return actions
    }

    // MARK: - Helpers

    private func shouldMuteOnDisconnect(device: AudioDeviceInfo) -> Bool {
        guard config.muteOnDisconnectEnabled else { return false }
        if config.muteOnDisconnectDeviceUIDs.contains(device.uid) {
            return true
        }
        if config.muteOnDisconnectAllBluetooth && device.transport == .bluetooth {
            return true
        }
        return false
    }

    private func resolveTargetAfterDisconnect(currentDefaultUID: String?) -> AudioDeviceInfo? {
        if let override = activeOverrides[.output],
           let overrideDev = (connectedDevices[.output] ?? []).first(where: { $0.uid == override.targetUID }) {
            return overrideDev
        }
        return resolvePreferred(for: .output, currentDefaultUID: currentDefaultUID)
    }

    private func enforceIfNeeded(
        direction: AudioDirection,
        currentDefaultUID: String?,
        now: Date
    ) -> [EngineAction] {
        guard config.isEnforced(direction: direction) else { return [] }
        guard let preferred = resolvePreferred(for: direction, currentDefaultUID: currentDefaultUID) else {
            return []
        }
        guard currentDefaultUID != preferred.uid else {
            lastKnownActiveUID[direction] = preferred.uid
            if direction == .output {
                lastKnownActiveOutputDevice = preferred
            }
            return []
        }
        return emitSelfSwitch(direction: direction, device: preferred, now: now)
    }

    private func emitSelfSwitch(
        direction: AudioDirection,
        device: AudioDeviceInfo,
        now: Date
    ) -> [EngineAction] {
        lastSelfSwitch[direction] = (device.uid, now)
        lastKnownActiveUID[direction] = device.uid
        if direction == .output {
            lastKnownActiveOutputDevice = device
        }
        return [.setDefaultDevice(direction: direction, device: device)]
    }
}
