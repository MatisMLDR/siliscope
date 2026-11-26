import AppKit
import SwiftUI

@main
struct SiliscopeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

/// The popover's life cycle drives the readings, even when a click outside closes it.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let monitor = SystemMonitor()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var processWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Variable length: the readings styles are wider than the icon.
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Siliscope")
            button.target = self
            button.action = #selector(togglePanel)
        }
        statusItem = item
        updateStatusItem()
        monitor.onSystemReading = { [weak self] in self?.updateStatusItem() }

        popover.behavior = .transient
        // A single engine animates the panel's size, keeping it anchored to the menu bar.
        popover.animates = true
        popover.delegate = self
        let controller = NSHostingController(rootView: PanelView(
            monitor: monitor,
            openProcesses: { [weak self] in self?.showProcesses() }
        ))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        button.image = MenuBarRenderer.image(for: monitor)
        button.toolTip = MenuBarRenderer.toolTip(for: monitor)
    }

    @objc private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = statusItem?.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showProcesses() {
        popover.performClose(nil)
        if processWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: ProcessExplorerView(monitor: monitor)))
            window.title = String(localized: "Processes")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 1180, height: 760))
            window.center()
            window.setFrameAutosaveName("Processes")
            window.delegate = self
            processWindow = window
        }
        // The detailed readings run only while the window is open.
        monitor.processWindowVisible = true
        NSApp.activate()
        processWindow?.makeKeyAndOrderFront(nil)
        // Cooperative activation can be refused to a menu bar app: come to the front anyway.
        processWindow?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === processWindow {
            monitor.processWindowVisible = false
        }
    }

    func popoverWillShow(_ notification: Notification) {
        // The hidden panel did not follow the background readings: show them as they are when it
        // appears, without animating the change since it was last open.
        withTransaction(\.disablesAnimations, true) {
            monitor.panelVisible = true
        }
    }

    func popoverWillClose(_ notification: Notification) {
        monitor.panelVisible = false
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }
}
