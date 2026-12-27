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
    private let historyState = HistoryWindowState()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var processWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var lastMenuBarKey: MenuBarRenderer.CacheKey?
    private var lastToolTip: String?
    private var sleepObserver: NSObjectProtocol?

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
            openProcesses: { [weak self] in self?.showProcesses() },
            openHistory: { [weak self] metric in self?.showHistory(metric) }
        ))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller

        // Flush history cleanly before Mac sleeps so buffered points are never lost.
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.flushHistory() }
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        // Only redraw and assign `button.image` when the visible menu bar content actually changed:
        // avoids redundant NSStatusItem replicant updates across displays every 2 s / 10 s.
        let key = MenuBarRenderer.cacheKey(for: monitor)
        if key != lastMenuBarKey {
            lastMenuBarKey = key
            button.image = MenuBarRenderer.image(for: monitor)
        }
        let tip = MenuBarRenderer.toolTip(for: monitor)
        if tip != lastToolTip {
            lastToolTip = tip
            button.toolTip = tip
        }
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
        // The detailed readings run only while the window is visible.
        monitor.processWindowVisible = true
        NSApp.activate()
        processWindow?.makeKeyAndOrderFront(nil)
        // Cooperative activation can be refused to a menu bar app: come to the front anyway.
        processWindow?.orderFrontRegardless()
    }

    private func showHistory(_ metric: HistoryMetric?) {
        popover.performClose(nil)
        historyState.selection = metric
        if historyWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: HistoryView(monitor: monitor, state: historyState)))
            window.title = String(localized: "History")
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.contentMinSize = NSSize(width: 820, height: 580)
            window.setContentSize(NSSize(width: 1020, height: 680))
            window.center()
            window.setFrameAutosaveName("History")
            window.delegate = self
            historyWindow = window
        }
        withTransaction(\.disablesAnimations, true) {
            monitor.historyWindowVisible = true
        }
        NSApp.activate()
        historyWindow?.makeKeyAndOrderFront(nil)
        historyWindow?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === processWindow {
            monitor.processWindowVisible = false
        } else if window === historyWindow {
            monitor.historyWindowVisible = false
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        updateWindowVisibility(for: notification.object as? NSWindow, visible: false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        updateWindowVisibility(for: notification.object as? NSWindow, visible: true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === historyWindow else { return }
        let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        updateWindowVisibility(for: window, visible: visible)
    }

    private func updateWindowVisibility(for window: NSWindow?, visible: Bool) {
        guard let window else { return }
        if window === processWindow {
            monitor.processWindowVisible = visible
        } else if window === historyWindow {
            if visible && !monitor.historyWindowVisible {
                withTransaction(\.disablesAnimations, true) {
                    monitor.historyWindowVisible = true
                }
            } else {
                monitor.historyWindowVisible = visible
            }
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
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
        monitor.stop()
    }
}
