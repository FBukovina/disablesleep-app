import AppKit
import SwiftUI

@main
@MainActor
enum DisableSleepMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let controller = SleepController()
    private var eventMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupPopover()

        controller.onStateChange = { [weak self] in
            self?.updateStatusButton()
        }
        updateStatusButton()

        // Dismiss popover cleanly on outside clicks
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                if let self, self.popover.isShown {
                    self.popover.performClose(nil)
                }
            }
        }

        let launchedAtLogin = CommandLine.arguments.contains("--launched-at-login")
        if !launchedAtLogin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.showPopover()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPopover()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        controller.cleanupBeforeTermination()
    }

    // MARK: - Status Item & Popover

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeading
    }

    private func setupPopover() {
        popover.behavior = .transient
        popover.animates = true
        let hostingController = NSHostingController(rootView: PopoverView(controller: controller))
        hostingController.sizingOptions = .preferredContentSize
        popover.contentViewController = hostingController
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }

        let isOptionClick = event.modifierFlags.contains(.option)
        let isRightClick = (event.type == .rightMouseUp)

        if isOptionClick || isRightClick {
            controller.toggle()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        Task {
            await controller.refreshSystemState()
            await controller.pollAgentsAndEvaluateLifecycle()
        }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else { return }

        let active = controller.isSleepDisabled
        button.image = Self.makeMenuBarIcon(
            active: active,
            transitioning: controller.isTransitioning
        )
        button.alphaValue = active || controller.isTransitioning ? 1.0 : 0.82

        if active && controller.showTimerInMenuBar {
            if !controller.isAutoManagedSession, let secs = controller.remainingSeconds {
                button.title = " " + TimeFormatter.formatCompactMenuBar(secs)
            } else if controller.isAutoManagedSession {
                if let cooldown = controller.autoCooldownRemainingSeconds {
                    button.title = " \(cooldown)s"
                } else if let first = controller.activeAgents.first {
                    button.title = controller.activeAgents.count > 1
                        ? " \(controller.activeAgents.count)×"
                        : " \(first.shortBadgeLabel)"
                } else {
                    button.title = " auto"
                }
            } else {
                button.title = " on"
            }
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        } else {
            button.title = ""
        }

        if active {
            if controller.isAutoManagedSession && !controller.activeAgents.isEmpty {
                button.toolTip = "DisableSleep — Awake for \(controller.activeAgentsSummary). Restores sleep when idle."
            } else {
                button.toolTip = "DisableSleep — Lid-Closed Awake active. ⌥-Click to restore normal sleep."
            }
        } else {
            button.toolTip = "DisableSleep — Normal sleep. Click to open, ⌥-Click to toggle."
        }
    }

    /// Custom template vector icon: hollow laptop outline when inactive, solid filled screen + knocked-out status dot when awake.
    private static func makeMenuBarIcon(active: Bool, transitioning: Bool) -> NSImage {
        let size = NSSize(width: 17, height: 13)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            NSColor.black.set()

            let screenRect = NSRect(x: 2.5, y: 3.5, width: 12.0, height: 8.0)
            let screenPath = NSBezierPath(roundedRect: screenRect, xRadius: 1.6, yRadius: 1.6)

            if transitioning {
                screenPath.lineWidth = 1.3
                screenPath.stroke()
                let dotY: CGFloat = 7.5
                for dx: CGFloat in [6.5, 8.5, 10.5] {
                    cg.fillEllipse(in: CGRect(x: dx - 0.7, y: dotY - 0.7, width: 1.4, height: 1.4))
                }
            } else if active {
                // Solid filled display block with crisp negative-space awake indicator dot
                screenPath.fill()
                cg.saveGState()
                cg.setBlendMode(.clear)
                cg.fillEllipse(in: CGRect(x: 8.5 - 1.55, y: 7.5 - 1.55, width: 3.1, height: 3.1))
                cg.restoreGState()
            } else {
                // Quiet hollow outline when normal sleep is active
                screenPath.lineWidth = 1.25
                screenPath.stroke()
            }

            // Crisp MacBook base deck line
            let base = NSBezierPath()
            base.lineCapStyle = .round
            base.lineWidth = active ? 1.5 : 1.25
            base.move(to: NSPoint(x: 1.0, y: 1.4))
            base.line(to: NSPoint(x: 16.0, y: 1.4))
            base.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }
}
