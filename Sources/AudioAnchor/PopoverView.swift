import AppKit
import AudioAnchorCore
import SwiftUI

struct PopoverView: View {
    @ObservedObject var controller: AppController
    @State private var selectedTab: PopoverTab = .output

    enum PopoverTab: String, CaseIterable {
        case output = "Output"
        case input = "Input"
        case settings = "Settings"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            nowActiveSection
            overrideBannersSection
            Divider()

            Picker("", selection: $selectedTab) {
                ForEach(PopoverTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Group {
                switch selectedTab {
                case .output:
                    PriorityQueueListView(controller: controller, direction: .output)
                case .input:
                    PriorityQueueListView(controller: controller, direction: .input)
                case .settings:
                    SettingsTabView(controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 394, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "anchor.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(controller.config.enabled ? Color.accentColor : Color.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text("AudioAnchor")
                    .font(.system(size: 14, weight: .semibold))
                Text(controller.config.enabled ? "Enforcing device priority" : "Paused")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                controller.toggleEnabled()
            } label: {
                Label(
                    controller.config.enabled ? "Pause" : "Resume",
                    systemImage: controller.config.enabled ? "pause.fill" : "play.fill"
                )
                .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Quit AudioAnchor")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var nowActiveSection: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text("Output:")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(currentDeviceName(for: .output))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Button {
                    controller.toggleCurrentOutputMute()
                } label: {
                    Image(systemName: controller.isCurrentOutputMuted ? "speaker.slash.fill" : "speaker.wave.2")
                        .font(.system(size: 11))
                        .foregroundStyle(controller.isCurrentOutputMuted ? .orange : .secondary)
                }
                .buttonStyle(.borderless)
                .help(controller.isCurrentOutputMuted ? "Unmute current output" : "Mute current output")
            }

            HStack(spacing: 8) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text("Input:")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(currentDeviceName(for: .input))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
    }

    @ViewBuilder
    private var overrideBannersSection: some View {
        let activeDirections = AudioDirection.allCases.filter { controller.activeOverrides[$0] != nil }
        if !activeDirections.isEmpty {
            VStack(spacing: 6) {
                ForEach(activeDirections, id: \.self) { direction in
                    if let override = controller.activeOverrides[direction] {
                        HStack(spacing: 8) {
                            Image(systemName: "clock.badge.exclamationmark")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.orange)

                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(direction.displayName) override: \(override.targetName)")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                                if let summary = controller.activeOverrideSummary(for: direction) {
                                    Text(summary)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }

                            Spacer()

                            Button("Resume") {
                                controller.resumeDefaults(direction: direction)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    private func currentDeviceName(for direction: AudioDirection) -> String {
        let uid = direction == .output ? controller.currentOutputUID : controller.currentInputUID
        guard let uid else { return "None" }
        return controller.connectedDevices(for: direction).first(where: { $0.uid == uid })?.name ?? "Unknown"
    }
}

private struct PriorityQueueListView: View {
    @ObservedObject var controller: AppController
    let direction: AudioDirection

    var body: some View {
        let entries = controller.config.priorityList(for: direction)
        let connected = controller.connectedDevices(for: direction)
        let connectedMap = Dictionary(uniqueKeysWithValues: connected.map { ($0.uid, $0) })
        let duplicateNames = computeDuplicateNames(entries: entries, connectedMap: connectedMap)
        let currentUID = direction == .output ? controller.currentOutputUID : controller.currentInputUID
        let unknownConnected = controller.unknownConnectedDevices(for: direction)

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Drag or use arrows to rank priority (top wins)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                if !controller.config.isEnforced(direction: direction) {
                    Text("Lock Off")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            List {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if entry.isUnknownPlaceholder {
                        UnknownPlaceholderRow(
                            rank: index + 1,
                            unknownDevices: unknownConnected,
                            canMoveUp: index > 0,
                            canMoveDown: index < entries.count - 1,
                            onMoveUp: { controller.moveEntry(direction: direction, id: entry.id, delta: -1) },
                            onMoveDown: { controller.moveEntry(direction: direction, id: entry.id, delta: 1) },
                            onPinDevice: { controller.pinUnknownDevice($0) },
                            onUseTemporarily: { dev, dur in
                                controller.switchDeviceTemporarily(dev, duration: dur)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
                        .listRowSeparator(.visible)
                    } else if case .device(let uid, let cachedName, let cachedTransport) = entry {
                        let liveDevice = connectedMap[uid]
                        let displayName = liveDevice?.name ?? cachedName
                        let transport = liveDevice?.transport ?? cachedTransport
                        let isActive = currentUID == uid
                        let isDuplicate = duplicateNames.contains(displayName)
                        let muteOnDisconnect = direction == .output && controller.config.muteOnDisconnectDeviceUIDs.contains(uid)

                        KnownDeviceRow(
                            rank: index + 1,
                            name: displayName,
                            transport: transport,
                            isDuplicateName: isDuplicate,
                            liveDevice: liveDevice,
                            isActive: isActive,
                            direction: direction,
                            muteOnDisconnect: muteOnDisconnect,
                            canMoveUp: index > 0,
                            canMoveDown: index < entries.count - 1,
                            onMoveUp: { controller.moveEntry(direction: direction, id: entry.id, delta: -1) },
                            onMoveDown: { controller.moveEntry(direction: direction, id: entry.id, delta: 1) },
                            onUseTemporarily: { duration in
                                if let liveDevice {
                                    controller.switchDeviceTemporarily(liveDevice, duration: duration)
                                }
                            },
                            onToggleMuteOnDisconnect: {
                                controller.toggleMuteOnDisconnectDevice(uid: uid)
                            },
                            onRemove: {
                                controller.removeKnownDevice(direction: direction, uid: uid)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
                        .listRowSeparator(.visible)
                    }
                }
                .onMove { offsets, destination in
                    controller.movePriority(direction: direction, fromOffsets: offsets, toOffset: destination)
                }
            }
            .listStyle(.plain)
        }
    }

    private func computeDuplicateNames(entries: [PriorityEntry], connectedMap: [String: AudioDeviceInfo]) -> Set<String> {
        var counts: [String: Int] = [:]
        for entry in entries {
            if case .device(let uid, let cachedName, _) = entry {
                let name = connectedMap[uid]?.name ?? cachedName
                counts[name, default: 0] += 1
            }
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }
}

private struct KnownDeviceRow: View {
    let rank: Int
    let name: String
    let transport: DeviceTransport
    let isDuplicateName: Bool
    let liveDevice: AudioDeviceInfo?
    let isActive: Bool
    let direction: AudioDirection
    let muteOnDisconnect: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onUseTemporarily: (OverrideDuration) -> Void
    let onToggleMuteOnDisconnect: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("\(rank)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 18, alignment: .trailing)

            Image(systemName: transport.symbolName)
                .font(.system(size: 13))
                .foregroundStyle(liveDevice != nil ? .primary : .tertiary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(isDuplicateName ? "\(name) (\(transport.displayLabel))" : name)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                        .foregroundStyle(liveDevice != nil ? .primary : .secondary)
                        .lineLimit(1)

                    if isActive {
                        Text("Active")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(.green)
                    } else if liveDevice != nil {
                        Text("Connected")
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("Offline")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(transport.displayLabel)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            if liveDevice != nil && !isActive {
                Menu {
                    Button("Use for 15 min") { onUseTemporarily(.minutes(15)) }
                    Button("Use for 30 min") { onUseTemporarily(.minutes(30)) }
                    Button("Use for 1 hr") { onUseTemporarily(.minutes(60)) }
                    Button("Use until I change back") { onUseTemporarily(.untilChangedBack) }
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11.5))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 22)
                .help("Temporarily switch to this device")
            }

            if direction == .output {
                Button(action: onToggleMuteOnDisconnect) {
                    Image(systemName: muteOnDisconnect ? "speaker.slash.circle.fill" : "speaker.slash.circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(muteOnDisconnect ? .orange : .secondary)
                }
                .buttonStyle(.borderless)
                .help(muteOnDisconnect ? "Auto-mute speakers if this disconnects (enabled)" : "Auto-mute speakers if this disconnects")
            }

            HStack(spacing: 2) {
                Button(action: onMoveUp) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .disabled(!canMoveUp)

                Button(action: onMoveDown) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .disabled(!canMoveDown)
            }

            if liveDevice == nil {
                Button(action: onRemove) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Remove offline device from priority list")
            }
        }
        .padding(.vertical, 2)
    }
}

private struct UnknownPlaceholderRow: View {
    let rank: Int
    let unknownDevices: [AudioDeviceInfo]
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onPinDevice: (AudioDeviceInfo) -> Void
    let onUseTemporarily: (AudioDeviceInfo, OverrideDuration) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(rank)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 18, alignment: .trailing)

                Image(systemName: "sparkles")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text("New / Unknown Devices")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Priority slot for devices not listed above")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 2) {
                    Button(action: onMoveUp) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canMoveUp)

                    Button(action: onMoveDown) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canMoveDown)
                }
            }

            if !unknownDevices.isEmpty {
                VStack(spacing: 4) {
                    ForEach(unknownDevices) { dev in
                        HStack(spacing: 6) {
                            Image(systemName: dev.transport.symbolName)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Text(dev.name)
                                .font(.system(size: 11))
                                .lineLimit(1)
                            Spacer()
                            Menu {
                                Button("Use for 15 min") { onUseTemporarily(dev, .minutes(15)) }
                                Button("Use for 30 min") { onUseTemporarily(dev, .minutes(30)) }
                                Button("Use for 1 hr") { onUseTemporarily(dev, .minutes(60)) }
                                Button("Use until I change back") { onUseTemporarily(dev, .untilChangedBack) }
                            } label: {
                                Text("Use…")
                                    .font(.system(size: 10.5))
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()

                            Button("Pin") {
                                onPinDevice(dev)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.leading, 28)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct SettingsTabView: View {
    @ObservedObject var controller: AppController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Enforcement") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Lock Output Device", isOn: binding(\.enforceOutput))
                        Toggle("Lock Input Device", isOn: binding(\.enforceInput))
                        Toggle("Sync System Alert Sounds with Output", isOn: binding(\.syncSystemAlertOutput))
                        Toggle("Re-assert if higher-priority device reconnects", isOn: binding(\.reassertOnHigherPriorityConnect))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("Headphone Disconnect Safety") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Auto-mute speakers when headphones disconnect", isOn: binding(\.muteOnDisconnectEnabled))
                        Toggle("Apply to all Bluetooth audio outputs", isOn: binding(\.muteOnDisconnectAllBluetooth))
                            .disabled(!controller.config.muteOnDisconnectEnabled)
                        Text("You can also toggle auto-mute per device using the speaker-slash icon in the Output tab.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("Manual Switch Popup & Startup") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Auto-revert popup timeout")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: binding(\.promptAutoRevertSeconds)) {
                                Text("10s").tag(10)
                                Text("15s").tag(15)
                                Text("30s").tag(30)
                            }
                            .labelsHidden()
                            .frame(width: 80)
                        }

                        Toggle("Launch at login (LaunchAgent)", isOn: Binding(
                            get: { controller.launchAtLogin },
                            set: { _ in controller.toggleLaunchAtLogin() }
                        ))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("Why aren't cameras included?") {
                    Text("macOS does not expose a global default camera setting that modern apps respect. FaceTime, Zoom, Chrome, and Slack each track their own camera preference independently.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                }

                HStack {
                    Button("Open Config Folder") {
                        controller.openConfigFolder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("View Log") {
                        controller.openLogFile()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button("Quit") {
                        NSApplication.shared.terminate(nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(14)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<AppConfig, Value>) -> Binding<Value> {
        Binding(
            get: { controller.config[keyPath: keyPath] },
            set: { newValue in
                controller.updateConfig { $0[keyPath: keyPath] = newValue }
            }
        )
    }
}
