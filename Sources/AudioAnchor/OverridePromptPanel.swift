import AppKit
import AudioAnchorCore
import SwiftUI

struct DisconnectToastState: Equatable {
    let disconnectedName: String
    let mutedDevice: AudioDeviceInfo
    let shownAt: Date
}

@MainActor
final class OverridePromptPanelController {
    private var panel: NSPanel?
    private var toastDismissTask: Task<Void, Never>?

    var statusItemScreenFrameProvider: (() -> NSRect?)?

    func update(
        prompts: [AudioDirection: PendingManualChange],
        disconnectToast: DisconnectToastState?,
        onChooseDuration: @escaping (AudioDirection, OverrideDuration) -> Void,
        onRevertNow: @escaping (AudioDirection) -> Void,
        onUnmute: @escaping () -> Void,
        onDismissToast: @escaping () -> Void
    ) {
        let orderedPrompts = [AudioDirection.output, AudioDirection.input].compactMap { prompts[$0] }

        if orderedPrompts.isEmpty && disconnectToast == nil {
            panel?.orderOut(nil)
            return
        }

        let view = FloatingOverlayStackView(
            prompts: orderedPrompts,
            disconnectToast: disconnectToast,
            onChooseDuration: onChooseDuration,
            onRevertNow: onRevertNow,
            onUnmute: onUnmute,
            onDismissToast: onDismissToast
        )

        let hosting = NSHostingView(rootView: view)
        let fittingSize = hosting.fittingSize
        let width: CGFloat = max(360, fittingSize.width)
        let height: CGFloat = max(84, fittingSize.height)

        let targetPanel = ensurePanel()
        targetPanel.contentView = hosting
        targetPanel.setContentSize(NSSize(width: width, height: height))

        let origin = computeOrigin(for: NSSize(width: width, height: height))
        targetPanel.setFrameOrigin(origin)
        targetPanel.orderFrontRegardless()
    }

    private func ensurePanel() -> NSPanel {
        if let panel {
            return panel
        }
        let created = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 370, height: 180),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.level = .floating
        created.backgroundColor = .clear
        created.isOpaque = false
        created.hasShadow = false
        created.hidesOnDeactivate = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel = created
        return created
    }

    private func computeOrigin(for size: NSSize) -> NSPoint {
        let anchorRect = statusItemScreenFrameProvider?()
        let screen: NSScreen? = {
            if let anchorRect {
                return NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) })
            }
            return NSScreen.main ?? NSScreen.screens.first
        }()

        guard let visibleFrame = screen?.visibleFrame else {
            return NSPoint(x: 100, y: 100)
        }

        let margin: CGFloat = 12
        var x = visibleFrame.maxX - size.width - margin
        if let anchorRect {
            let centered = anchorRect.midX - size.width / 2
            x = min(max(visibleFrame.minX + margin, centered), visibleFrame.maxX - size.width - margin)
        }
        let y = visibleFrame.maxY - size.height - 10
        return NSPoint(x: x, y: y)
    }
}

private struct FloatingOverlayStackView: View {
    let prompts: [PendingManualChange]
    let disconnectToast: DisconnectToastState?
    let onChooseDuration: (AudioDirection, OverrideDuration) -> Void
    let onRevertNow: (AudioDirection) -> Void
    let onUnmute: () -> Void
    let onDismissToast: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if let disconnectToast {
                DisconnectToastCard(
                    toast: disconnectToast,
                    onUnmute: onUnmute,
                    onDismiss: onDismissToast
                )
            }
            ForEach(prompts, id: \.direction) { prompt in
                ManualChangePromptCard(
                    prompt: prompt,
                    onChooseDuration: { duration in
                        onChooseDuration(prompt.direction, duration)
                    },
                    onRevertNow: {
                        onRevertNow(prompt.direction)
                    }
                )
            }
        }
        .padding(8)
        .fixedSize()
    }
}

private struct ManualChangePromptCard: View {
    let prompt: PendingManualChange
    let onChooseDuration: (OverrideDuration) -> Void
    let onRevertNow: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let total = max(1, prompt.autoRevertAt.timeIntervalSince(prompt.detectedAt))
            let remaining = max(0, prompt.autoRevertAt.timeIntervalSince(context.date))
            let progress = min(1, max(0, remaining / total))
            let secondsLeft = Int(ceil(remaining))

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: prompt.direction == .output ? "speaker.wave.2.fill" : "mic.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(prompt.direction.displayName) switched to \(prompt.newDevice.name)")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(2)
                        Text("Normally anchored to \(prompt.expectedPreferred.name). Keep for:")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                HStack(spacing: 6) {
                    durationButton("15 min", duration: .minutes(15))
                    durationButton("30 min", duration: .minutes(30))
                    durationButton("1 hr", duration: .minutes(60))
                }

                HStack(spacing: 6) {
                    Button {
                        onChooseDuration(.untilChangedBack)
                    } label: {
                        Text("Until I change back")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        onRevertNow()
                    } label: {
                        Text("Revert (\(secondsLeft)s)")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.1))
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: geo.size.width * progress)
                    }
                }
                .frame(height: 3)
            }
            .padding(14)
            .frame(width: 354)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 6)
        }
    }

    private func durationButton(_ title: String, duration: OverrideDuration) -> some View {
        Button {
            onChooseDuration(duration)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

private struct DisconnectToastCard: View {
    let toast: DisconnectToastState
    let onUnmute: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.orange)
                .frame(width: 28, height: 28)
                .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text("\(toast.disconnectedName) disconnected")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text("Auto-muted \(toast.mutedDevice.name)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("Unmute", action: onUnmute)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 354)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.2), radius: 12, x: 0, y: 5)
    }
}
