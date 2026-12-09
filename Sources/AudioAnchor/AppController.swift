import AppKit
import AudioAnchorCore
import Combine
import Foundation

@MainActor
final class AppController: ObservableObject {
    @Published private(set) var config: AppConfig
    @Published private(set) var connectedOutputs: [AudioDeviceInfo] = []
    @Published private(set) var connectedInputs: [AudioDeviceInfo] = []
    @Published private(set) var currentOutputUID: String?
    @Published private(set) var currentInputUID: String?
    @Published private(set) var isCurrentOutputMuted = false
    @Published private(set) var activeOverrides: [AudioDirection: ManualOverride] = [:]
    @Published private(set) var pendingPrompts: [AudioDirection: PendingManualChange] = [:]
    @Published private(set) var disconnectToast: DisconnectToastState?
    @Published private(set) var launchAtLogin = false
    @Published var now = Date()

    let configStore: ConfigStore
    let backend: CoreAudioBackend
    let launchAgentManager: LaunchAgentManager
    let promptPanelController: OverridePromptPanelController

    private let engine: PolicyEngine
    private var tickTimer: Timer?
    private var defaultChangeDebounceTasks: [AudioDirection: Task<Void, Never>] = [:]
    private var toastHideTask: Task<Void, Never>?

    init(
        configStore: ConfigStore = ConfigStore(),
        backend: CoreAudioBackend = CoreAudioBackend(),
        launchAgentManager: LaunchAgentManager = LaunchAgentManager(),
        promptPanelController: OverridePromptPanelController? = nil
    ) {
        self.configStore = configStore
        self.backend = backend
        self.launchAgentManager = launchAgentManager
        self.promptPanelController = promptPanelController ?? OverridePromptPanelController()

        let initialOutputs = backend.listDevices(for: .output)
        let initialInputs = backend.listDevices(for: .input)
        let initialOutUID = backend.defaultDeviceUID(for: .output)
        let initialInUID = backend.defaultDeviceUID(for: .input)

        let loadedConfig: AppConfig
        if let existing = try? configStore.load() {
            loadedConfig = existing
            backend.log("Loaded config from \(configStore.fileURL.path)")
        } else {
            loadedConfig = ConfigStore.makeInitialConfig(
                outputs: initialOutputs,
                inputs: initialInputs,
                currentOutputUID: initialOutUID,
                currentInputUID: initialInUID
            )
            try? configStore.save(loadedConfig)
            backend.log("Created initial config at \(configStore.fileURL.path)")
        }

        self.config = loadedConfig
        self.engine = PolicyEngine(config: loadedConfig)
        self.connectedOutputs = initialOutputs
        self.connectedInputs = initialInputs
        self.currentOutputUID = initialOutUID
        self.currentInputUID = initialInUID
        self.launchAtLogin = launchAgentManager.isInstalled()

        let actions = engine.syncInitialState(
            outputs: initialOutputs,
            inputs: initialInputs,
            currentOutputUID: initialOutUID,
            currentInputUID: initialInUID,
            now: Date()
        )
        execute(actions: actions)
        refreshHardwareSnapshot()
        wireCoreAudioCallbacks()
        backend.start()
        backend.log("AudioAnchor started (output=\(initialOutUID ?? "nil"), input=\(initialInUID ?? "nil"))")
    }

    func shutdown() {
        tickTimer?.invalidate()
        tickTimer = nil
        defaultChangeDebounceTasks.values.forEach { $0.cancel() }
        defaultChangeDebounceTasks.removeAll()
        toastHideTask?.cancel()
        backend.stop()
    }

    // MARK: - CoreAudio Event Wiring

    private func wireCoreAudioCallbacks() {
        backend.onDevicesChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleHardwareDevicesChanged()
            }
        }

        backend.onDefaultOutputChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDefaultChanged(for: .output)
            }
        }

        backend.onDefaultInputChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDefaultChanged(for: .input)
            }
        }
    }

    private func handleHardwareDevicesChanged() {
        defaultChangeDebounceTasks.values.forEach { $0.cancel() }
        defaultChangeDebounceTasks.removeAll()

        let now = Date()
        let outputs = backend.listDevices(for: .output)
        let inputs = backend.listDevices(for: .input)
        let outUID = backend.defaultDeviceUID(for: .output)
        let inUID = backend.defaultDeviceUID(for: .input)

        var actions: [EngineAction] = []
        actions.append(contentsOf: engine.handleDevicesChanged(
            direction: .output,
            devices: outputs,
            currentDefaultUID: outUID,
            now: now
        ))
        actions.append(contentsOf: engine.handleDevicesChanged(
            direction: .input,
            devices: inputs,
            currentDefaultUID: inUID,
            now: now
        ))

        execute(actions: actions)
        refreshHardwareSnapshot()
        syncEngineStateToUI()
    }

    private func scheduleDefaultChanged(for direction: AudioDirection) {
        defaultChangeDebounceTasks[direction]?.cancel()
        defaultChangeDebounceTasks[direction] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.processDefaultChanged(for: direction)
        }
    }

    private func processDefaultChanged(for direction: AudioDirection) {
        let now = Date()
        let connected = backend.listDevices(for: direction)
        let newDefaultUID = backend.defaultDeviceUID(for: direction)

        let actions = engine.handleDefaultChanged(
            direction: direction,
            newDefaultUID: newDefaultUID,
            connected: connected,
            now: now
        )
        execute(actions: actions)
        refreshHardwareSnapshot()
        syncEngineStateToUI()
    }

    // MARK: - Action Execution & Tick Management

    private func execute(actions: [EngineAction]) {
        for action in actions {
            switch action {
            case .setDefaultDevice(let direction, let device):
                let ok = backend.setDefaultDevice(
                    uid: device.uid,
                    direction: direction,
                    syncSystemAlert: config.syncSystemAlertOutput
                )
                backend.log("Set default \(direction.rawValue) -> \(device.name) (\(device.uid)) ok=\(ok)")
                if ok {
                    if direction == .output {
                        currentOutputUID = device.uid
                    } else {
                        currentInputUID = device.uid
                    }
                }

            case .muteOutputDevice(let device, let disconnectedName):
                let ok = backend.setOutputMuted(true, uid: device.uid)
                backend.log("Auto-muted \(device.name) after \(disconnectedName) disconnected ok=\(ok)")
                if ok {
                    isCurrentOutputMuted = true
                    showDisconnectToast(disconnectedName: disconnectedName, mutedDevice: device)
                }

            case .showManualChangePrompt(let prompt):
                backend.log("Showing manual-change prompt for \(prompt.direction.rawValue): \(prompt.newDevice.name)")

            case .dismissManualChangePrompt(let direction):
                backend.log("Dismissed manual-change prompt for \(direction.rawValue)")
            }
        }
    }

    private func refreshHardwareSnapshot() {
        connectedOutputs = backend.listDevices(for: .output)
        connectedInputs = backend.listDevices(for: .input)
        currentOutputUID = backend.defaultDeviceUID(for: .output)
        currentInputUID = backend.defaultDeviceUID(for: .input)
        if let currentOutputUID {
            isCurrentOutputMuted = backend.isOutputMuted(uid: currentOutputUID)
        } else {
            isCurrentOutputMuted = false
        }
    }

    private func syncEngineStateToUI() {
        activeOverrides = engine.activeOverrides
        pendingPrompts = engine.pendingPrompts
        now = Date()

        updateTickTimerIfNeeded()
        updateFloatingPanels()
    }

    private func updateTickTimerIfNeeded() {
        let needsTimer = !engine.activeOverrides.isEmpty || !engine.pendingPrompts.isEmpty
        if needsTimer && tickTimer == nil {
            tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleTimerTick()
                }
            }
        } else if !needsTimer, let timer = tickTimer {
            timer.invalidate()
            tickTimer = nil
        }
    }

    private func handleTimerTick() {
        let tickNow = Date()
        now = tickNow
        let outUID = backend.defaultDeviceUID(for: .output)
        let inUID = backend.defaultDeviceUID(for: .input)
        let actions = engine.handleTick(now: tickNow, currentOutputUID: outUID, currentInputUID: inUID)
        if !actions.isEmpty {
            execute(actions: actions)
            refreshHardwareSnapshot()
        }
        syncEngineStateToUI()
    }

    private func updateFloatingPanels() {
        promptPanelController.update(
            prompts: pendingPrompts,
            disconnectToast: disconnectToast,
            onChooseDuration: { [weak self] direction, duration in
                self?.choosePromptDuration(direction: direction, duration: duration)
            },
            onRevertNow: { [weak self] direction in
                self?.revertNow(direction: direction)
            },
            onUnmute: { [weak self] in
                self?.unmuteFromToast()
            },
            onDismissToast: { [weak self] in
                self?.dismissDisconnectToast()
            }
        )
    }

    private func showDisconnectToast(disconnectedName: String, mutedDevice: AudioDeviceInfo) {
        toastHideTask?.cancel()
        disconnectToast = DisconnectToastState(
            disconnectedName: disconnectedName,
            mutedDevice: mutedDevice,
            shownAt: Date()
        )
        updateFloatingPanels()
        toastHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            self?.dismissDisconnectToast()
        }
    }

    func dismissDisconnectToast() {
        toastHideTask?.cancel()
        toastHideTask = nil
        disconnectToast = nil
        updateFloatingPanels()
    }

    func unmuteFromToast() {
        if let device = disconnectToast?.mutedDevice {
            _ = backend.setOutputMuted(false, uid: device.uid)
        } else if let currentOutputUID {
            _ = backend.setOutputMuted(false, uid: currentOutputUID)
        }
        refreshHardwareSnapshot()
        dismissDisconnectToast()
    }

    // MARK: - User Intents (Popup & Popover)

    func choosePromptDuration(direction: AudioDirection, duration: OverrideDuration) {
        guard let prompt = engine.pendingPrompts[direction] else { return }
        let currentUID = backend.defaultDeviceUID(for: direction)
        let actions = engine.applyOverride(
            direction: direction,
            targetDevice: prompt.newDevice,
            duration: duration,
            currentDefaultUID: currentUID,
            now: Date()
        )
        execute(actions: actions)
        refreshHardwareSnapshot()
        syncEngineStateToUI()
    }

    func revertNow(direction: AudioDirection) {
        let currentUID = backend.defaultDeviceUID(for: direction)
        let actions = engine.revertToPreferred(direction: direction, currentDefaultUID: currentUID, now: Date())
        execute(actions: actions)
        refreshHardwareSnapshot()
        syncEngineStateToUI()
    }

    func resumeDefaults(direction: AudioDirection) {
        revertNow(direction: direction)
    }

    func switchDeviceTemporarily(_ device: AudioDeviceInfo, duration: OverrideDuration) {
        let currentUID = backend.defaultDeviceUID(for: device.direction)
        let actions = engine.applyOverride(
            direction: device.direction,
            targetDevice: device,
            duration: duration,
            currentDefaultUID: currentUID,
            now: Date()
        )
        execute(actions: actions)
        refreshHardwareSnapshot()
        syncEngineStateToUI()
    }

    func toggleCurrentOutputMute() {
        guard let currentOutputUID else { return }
        let nextMuted = !isCurrentOutputMuted
        _ = backend.setOutputMuted(nextMuted, uid: currentOutputUID)
        refreshHardwareSnapshot()
    }

    // MARK: - Priority List Editing & Config Updates

    func movePriority(direction: AudioDirection, fromOffsets: IndexSet, toOffset: Int) {
        var entries = config.priorityList(for: direction)
        entries.move(fromOffsets: fromOffsets, toOffset: toOffset)
        var updated = config
        updated.setPriorityList(entries, for: direction)
        persistAndApplyConfig(updated)
    }

    func moveEntry(direction: AudioDirection, id: String, delta: Int) {
        var entries = config.priorityList(for: direction)
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + delta
        guard target >= 0 && target < entries.count else { return }
        entries.swapAt(idx, target)
        var updated = config
        updated.setPriorityList(entries, for: direction)
        persistAndApplyConfig(updated)
    }

    func pinUnknownDevice(_ device: AudioDeviceInfo) {
        var entries = config.priorityList(for: device.direction)
        guard !entries.contains(where: { $0.id == device.uid }) else { return }
        let newEntry = PriorityEntry.device(
            uid: device.uid,
            cachedName: device.name,
            transport: device.transport
        )
        if let placeholderIdx = entries.firstIndex(where: { $0.isUnknownPlaceholder }) {
            entries.insert(newEntry, at: placeholderIdx)
        } else {
            entries.append(newEntry)
        }
        var updated = config
        updated.setPriorityList(entries, for: device.direction)
        persistAndApplyConfig(updated)
    }

    func removeKnownDevice(direction: AudioDirection, uid: String) {
        var entries = config.priorityList(for: direction)
        entries.removeAll { $0.id == uid }
        var updated = config
        updated.setPriorityList(entries, for: direction)
        if direction == .output {
            updated.muteOnDisconnectDeviceUIDs.remove(uid)
        }
        persistAndApplyConfig(updated)
    }

    func toggleMuteOnDisconnectDevice(uid: String) {
        var updated = config
        if updated.muteOnDisconnectDeviceUIDs.contains(uid) {
            updated.muteOnDisconnectDeviceUIDs.remove(uid)
        } else {
            updated.muteOnDisconnectDeviceUIDs.insert(uid)
        }
        persistAndApplyConfig(updated)
    }

    func updateConfig(_ mutate: (inout AppConfig) -> Void) {
        var updated = config
        mutate(&updated)
        persistAndApplyConfig(updated)
    }

    func toggleEnabled() {
        updateConfig { $0.enabled.toggle() }
    }

    func toggleLaunchAtLogin() {
        do {
            if launchAgentManager.isInstalled() {
                try launchAgentManager.uninstall()
                launchAtLogin = false
            } else {
                try launchAgentManager.install()
                launchAtLogin = true
            }
        } catch {
            backend.log("Failed to toggle launch at login: \(error.localizedDescription)")
        }
    }

    func openConfigFolder() {
        let dir = configStore.fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([configStore.fileURL])
    }

    func openLogFile() {
        NSWorkspace.shared.open(launchAgentManager.logURL)
    }

    private func persistAndApplyConfig(_ updated: AppConfig) {
        let normalized = updated.normalized()
        config = normalized
        do {
            try configStore.save(normalized)
        } catch {
            backend.log("Failed saving config: \(error.localizedDescription)")
        }
        let actions = engine.updateConfig(
            normalized,
            currentOutputUID: backend.defaultDeviceUID(for: .output),
            currentInputUID: backend.defaultDeviceUID(for: .input),
            now: Date()
        )
        execute(actions: actions)
        refreshHardwareSnapshot()
        syncEngineStateToUI()
    }

    // MARK: - View Helpers

    func connectedDevices(for direction: AudioDirection) -> [AudioDeviceInfo] {
        direction == .output ? connectedOutputs : connectedInputs
    }

    func unknownConnectedDevices(for direction: AudioDirection) -> [AudioDeviceInfo] {
        let entries = config.priorityList(for: direction)
        let knownUIDs = Set(entries.compactMap { entry -> String? in
            if case .device(let uid, _, _) = entry { return uid }
            return nil
        })
        return connectedDevices(for: direction).filter { !knownUIDs.contains($0.uid) }
    }

    func activeOverrideSummary(for direction: AudioDirection) -> String? {
        guard let override = activeOverrides[direction] else { return nil }
        if let expiresAt = override.expiresAt {
            let remaining = max(0, Int(ceil(expiresAt.timeIntervalSince(now))))
            let mins = remaining / 60
            let secs = remaining % 60
            if mins > 0 {
                return "\(mins)m \(secs)s"
            }
            return "\(secs)s"
        }
        return "Until changed back"
    }

    var menuBarBadgeText: String? {
        if let outOverride = activeOverrides[.output] {
            return badgeText(for: outOverride)
        }
        if let inOverride = activeOverrides[.input] {
            return badgeText(for: inOverride)
        }
        return nil
    }

    private func badgeText(for override: ManualOverride) -> String {
        guard let expiresAt = override.expiresAt else { return "∞" }
        let mins = max(1, Int(ceil(expiresAt.timeIntervalSince(now) / 60.0)))
        return "\(mins)m"
    }
}
