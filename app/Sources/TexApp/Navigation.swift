import AppKit
import SwiftUI

// ⌘-hold badges, focus history, activity sidebar, and small session/app commands.
// Owned by the navigation agent. The state lives in `NavState` (NavigationModels.swift).
extension MainWindowController {
    var nav: NavState { NavState.of(ui) }

    /// Called once at the end of init: install event monitors (⌘ hold, …) here.
    func installFeatureMonitors() {
        let n = nav
        n.endFilter = { [weak self] in self?.endSidebarFilter() }

        let host = NSHostingView(rootView: ActivitySidebar(
            model: model, ui: ui,
            select: { [weak self] id in self?.show(pane: id) },
            close: { [weak self] in self?.toggleActivitySidebar(nil) }))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.isHidden = true
        rootView.addSubview(host)
        n.activityHost = host

        n.monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown]) { [weak self] e in
            guard let self else { return e }
            return self.navigationEvent(e) ? nil : e
        } as Any)

        let nc = NotificationCenter.default
        let resign: (Notification) -> Void = { [weak self] _ in
            guard let self else { return }
            self.nav.hold.reset()
            self.setCommandHeld(false)
        }
        n.observers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: resign))
        n.observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: resign))
        n.observers.append(nc.addObserver(forName: AppModel.sessionsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.model.loaded, self.model.isConnected else { return }
            UnreadStore.shared.prune(live: Set(self.model.sessions.map(\.id)))
        })
        n.observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            self?.removeFeatureMonitors()
        })
        layoutViews()
    }

    private func removeFeatureMonitors() {
        let n = nav
        n.monitors.forEach { NSEvent.removeMonitor($0) }
        n.observers.forEach { NotificationCenter.default.removeObserver($0) }
        n.monitors = []
        n.observers = []
        n.holdOverlay?.removeFromSuperview()
        n.activityHost?.removeFromSuperview()
        NavState.remove(ui)
    }

    /// Returns true to swallow the event.
    private func navigationEvent(_ e: NSEvent) -> Bool {
        guard let window, e.window === window else { return false }
        let n = nav
        switch e.type {
        case .flagsChanged:
            let f = e.modifierFlags.intersection([.command, .option, .control, .shift, .function])
            if let t = n.hold.modifiersChanged(commandOnly: f == .command, anyModifier: !f.isEmpty) {
                DispatchQueue.main.asyncAfter(deadline: .now() + CommandHoldTracker.delay) { [weak self] in
                    guard let self, self.window?.isKeyWindow == true, self.nav.hold.timerFired(t) else { return }
                    self.setCommandHeld(true)
                }
            }
            if !n.hold.isShowing { setCommandHeld(false) }
            return false
        case .keyDown:
            n.hold.interrupted()
            setCommandHeld(false)
            // Esc in the sidebar filter: clear it and go back to the terminal.
            if e.keyCode == 53, let tv = window.firstResponder as? NSView, tv.isDescendant(of: sidebarHost) {
                endSidebarFilter()
                return true
            }
            return false
        default:
            n.hold.interrupted()
            setCommandHeld(false)
            return false
        }
    }

    private func setCommandHeld(_ on: Bool) {
        if ui.commandHeld != on { ui.commandHeld = on }
        let n = nav
        if on && !ui.sidebarVisible && !model.sessions.isEmpty {
            if n.holdOverlay == nil {
                let h = PassthroughHostingView(rootView: CommandHoldOverlay(model: model, ui: ui))
                h.safeAreaRegions = []
                let size = h.fittingSize
                h.frame = NSRect(x: 16, y: 46, width: size.width, height: size.height)
                rootView.addSubview(h)
                n.holdOverlay = h
            }
        } else if let h = n.holdOverlay {
            h.removeFromSuperview()
            n.holdOverlay = nil
        }
    }

    /// Called whenever a pane gets focus in this window (for focus history).
    func didFocusPane(_ id: String) {
        let n = nav
        // Focus changes that bypassed focus() (session restore, reconcile) still count.
        if let cur = ui.focusedPaneID, cur != n.history.current, model.pane(cur) != nil, !n.navigating {
            n.history.visit(cur)
        }
        if !n.navigating { n.history.visit(id) }
        let sid = model.pane(id)?.sessionID
        if let sid, sid != n.lastSessionID { UnreadStore.shared.markRead(sid) }
        n.lastSessionID = sid
    }

    /// Width reserved on the right for the activity sidebar (0 = hidden).
    var activityWidth: CGFloat { ui.activityVisible ? ActivitySidebar.width : 0 }

    /// Places the activity sidebar in `frame` (root view coordinates).
    func layoutActivity(_ frame: NSRect) {
        guard let h = NavState.of(ui).activityHost else { return }
        h.isHidden = frame.width <= 0
        if !h.isHidden { h.frame = frame }
    }

    private func isLive(_ id: String) -> Bool { model.pane(id) != nil }

    @objc func navigateBack(_ sender: Any?) {
        let n = nav
        guard let id = n.history.goBack(isLive: isLive) else { return }
        navigate(to: id)
    }

    @objc func navigateForward(_ sender: Any?) {
        let n = nav
        guard let id = n.history.goForward(isLive: isLive) else { return }
        navigate(to: id)
    }

    private func navigate(to id: String) {
        let n = nav
        n.navigating = true
        defer { n.navigating = false }
        show(pane: id)
    }

    @objc func toggleActivitySidebar(_ sender: Any?) {
        ui.activityVisible.toggle()
        UserDefaults.standard.set(ui.activityVisible, forKey: "activityVisible")
        layoutViews()
    }

    /// The `list` reply has type `sessions`; sent without a callback, AppModel applies it
    /// like any pushed `sessions` event.
    @objc func refreshSessions(_ sender: Any?) { model.request(Req.list()) }

    @objc func goToPane(_ sender: Any?) {
        let n = nav
        if ui.paletteVisible {
            if n.paletteMode == .panes { hidePalette(); return }
            n.paletteMode = .panes
            paletteQuery("")
            return
        }
        n.paletteMode = .panes
        n.paletteModeRequested = true
        showCommandPalette(sender)
    }

    @objc func closeSession(_ sender: Any?) {
        if let s = model.session(ui.sessionID) { confirmKillSession(s) }
    }

    @objc func toggleUnread(_ sender: Any?) {
        if let sid = ui.sessionID { UnreadStore.shared.toggle(sid) }
    }

    @objc func focusSidebarFilter(_ sender: Any?) {
        if ui.paletteVisible { hidePalette() }
        if !ui.sidebarVisible { toggleTexSidebar(nil) }
        let n = nav
        n.filterVisible = true
        n.filterFocusToken += 1
    }

    func endSidebarFilter() {
        let n = nav
        n.filterText = ""
        n.filterVisible = false
        if let f = ui.focusedPaneID { focus(f) }
    }

    func validateNavigation(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(navigateBack(_:)):
            return nav.history.canGoBack(isLive: isLive)
        case #selector(navigateForward(_:)):
            return nav.history.canGoForward(isLive: isLive)
        case #selector(toggleActivitySidebar(_:)):
            item.title = ui.activityVisible ? "Hide Activity Sidebar" : "Show Activity Sidebar"
            return true
        case #selector(refreshSessions(_:)):
            return model.isConnected
        case #selector(goToPane(_:)):
            return model.isConnected && !model.allPanes.isEmpty
        case #selector(closeSession(_:)):
            return model.isConnected && model.session(ui.sessionID) != nil
        case #selector(toggleUnread(_:)):
            guard let sid = ui.sessionID, model.session(sid) != nil else { return false }
            item.title = UnreadStore.shared.isUnread(sid) ? "Mark as Read" : "Mark as Unread"
            return true
        case #selector(focusSidebarFilter(_:)):
            return !model.sessions.isEmpty
        default: return nil
        }
    }
}

extension AppDelegate {
    @objc func openDiagnostics(_ sender: Any?) { SettingsWindowController.shared.present(page: .texd) }
}
