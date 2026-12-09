import AppKit
import AudioAnchorCore
import Combine
import SwiftUI

@main
@MainActor
final class AudioAnchorApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var controller: AppController?
    private var cancellables: Set<AnyCancellable> = []

    static func main() {
        let app = NSApplication.shared
        let delegate = AudioAnchorApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            if running.contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
                NSApp.terminate(nil)
                return
            }
        }

        let promptPanelController = OverridePromptPanelController()
        let appController = AppController(promptPanelController: promptPanelController)
        self.controller = appController

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.statusItem = item

        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.imagePosition = .imageLeading
        }

        promptPanelController.statusItemScreenFrameProvider = { [weak self] in
            guard let button = self?.statusItem?.button,
                  let window = button.window else { return nil }
            let rectInWindow = button.convert(button.bounds, to: nil)
            return window.convertToScreen(rectInWindow)
        }

        let pop = NSPopover()
        pop.contentSize = NSSize(width: 394, height: 560)
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = NSHostingController(rootView: PopoverView(controller: appController))
        self.popover = pop

        bindStatusItem(to: appController)
        updateStatusItemAppearance()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
    }

    private func bindStatusItem(to controller: AppController) {
        controller.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateStatusItemAppearance()
                }
            }
            .store(in: &cancellables)
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button, let controller else { return }

        let symbolName: String
        if !controller.config.enabled {
            symbolName = "pause.circle"
        } else if controller.isCurrentOutputMuted {
            symbolName = "speaker.slash.fill"
        } else {
            symbolName = "speaker.wave.2.fill"
        }

        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "AudioAnchor")
        image?.isTemplate = true
        button.image = image

        if let badge = controller.menuBarBadgeText {
            button.title = " \(badge)"
        } else {
            button.title = ""
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
