import AppKit
import SwiftUI
import Observation

/// Per-window UI state shared with the SwiftUI sidebar and palette.
@Observable
final class WindowState {
    var sessionID: String?
    var focusedPaneID: String?
    var sidebarVisible = UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? true
    var paletteVisible = false
    /// ⌘ held alone for a moment: the sidebar shows ⌘1…⌘9 badges (CommandHold.swift).
    var commandHeld = false
    /// The activity sidebar on the right is open (ActivitySidebar.swift).
    var activityVisible = UserDefaults.standard.object(forKey: "activityVisible") as? Bool ?? false
    /// Split groups per session (PaneGroups.swift): each group is one sidebar row.
    var paneGroups: [String: [[String]]] = [:]
}

final class TexWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, TerminalViewDelegate, NSMenuItemValidation {
    let ui = WindowState()
    let model = AppModel.shared
    var layoutRoot: LayoutNode?
    /// The current session's other split layouts, off screen (PaneGroups.swift).
    var parked: [LayoutNode] = []
    /// Floating panes of the current session (FloatingPanes.swift).
    var floating = FloatingLayout()
    let floatLayer = FloatingContainerView()
    /// The docked pane that last had focus; floating panes dock back next to it.
    var lastDockedFocus: String?

    let rootView = RootView()
    var sidebarHost: NSHostingView<SidebarView>!
    let mainArea = NSView()
    let split = SplitContainerView()
    private var overlayHost: NSHostingView<AnyView>?
    private var overlayKind: String?
    private var updatePillHost: NSHostingView<UpdatePill>?
    /// The update version whose pill the user closed; it stays hidden until next launch.
    private var dismissedUpdate: String?
    private var paletteHost: NSHostingView<PaletteView>?
    private var paletteMonitor: Any?
    private let paletteModel = PaletteModel()

    convenience init() {
        let w = TexWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 740),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = "tex"
        w.backgroundColor = Theme.windowBG
        w.appearance = Appearance.shared.nsAppearance
        w.minSize = NSSize(width: 560, height: 320)
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        self.init(window: w)
        w.delegate = self
        build()
        // TEX_UI_DEMO runs share the user's defaults: keep the default size, never save the frame.
        if ProcessInfo.processInfo.environment["TEX_UI_DEMO"] != nil {
            w.center()
        } else {
            w.setFrameAutosaveName("TexMainWindow")
            if !w.setFrameUsingName("TexMainWindow") { w.center() }
        }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(reconcile), name: AppModel.sessionsChanged, object: nil)
        nc.addObserver(self, selector: #selector(reconcile), name: AppModel.connectionChanged, object: nil)
        nc.addObserver(self, selector: #selector(appearanceChanged), name: Appearance.changed, object: nil)
        nc.addObserver(self, selector: #selector(refreshUpdatePill), name: Updater.pendingChanged, object: nil)
        reconcile()
        refreshUpdatePill()
        installFeatureMonitors()
    }

    // MARK: view tree

    private func build() {
        guard let window else { return }
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = Theme.windowBG.cgColor
        window.contentView = rootView
        Appearance.refresh(window: window, content: rootView)

        sidebarHost = NSHostingView(rootView: SidebarView(model: model, ui: ui, actions: sidebarActions()))
        sidebarHost.sizingOptions = []
        rootView.addSubview(sidebarHost)
        rootView.addSubview(mainArea)
        mainArea.addSubview(split)
        mainArea.addSubview(floatLayer)
        split.makeCard = { [weak self] id in self?.makeCard(id) ?? PaneCardView() }
        installFloatLayer()
        split.onLayoutChanged = { [weak self] in self?.saveLayout() }
        rootView.onLayout = { [weak self] in self?.layoutViews() }
        layoutViews()
    }

    @objc private func appearanceChanged() {
        guard let window else { return }
        Appearance.refresh(window: window, content: rootView)
    }

    func layoutViews() {
        let b = rootView.bounds
        let sw = ui.sidebarVisible ? Theme.sidebarWidth : 0
        sidebarHost.frame = NSRect(x: 0, y: 0, width: Theme.sidebarWidth, height: b.height)
        sidebarHost.isHidden = !ui.sidebarVisible
        let aw = activityWidth
        mainArea.frame = NSRect(x: sw, y: 0, width: b.width - sw - aw, height: b.height)
        layoutActivity(NSRect(x: b.width - aw, y: 0, width: aw, height: b.height))
        split.frame = mainArea.bounds
        floatLayer.frame = mainArea.bounds
        split.topLeftHeaderInset = ui.sidebarVisible ? 0 : 70
        overlayHost?.frame = mainArea.bounds
        layoutUpdatePill()
        paletteHost?.frame = rootView.bounds
    }

    // MARK: update pill

    @objc private func refreshUpdatePill() {
        guard let v = Updater.shared.pendingUpdate, v != dismissedUpdate else {
            updatePillHost?.removeFromSuperview()
            updatePillHost = nil
            return
        }
        let pill = UpdatePill(version: v,
                              update: { Updater.shared.showPendingUpdate() },
                              dismiss: { [weak self] in
                                  self?.dismissedUpdate = v
                                  self?.refreshUpdatePill()
                              })
        if let h = updatePillHost {
            h.rootView = pill
        } else {
            let h = NSHostingView(rootView: pill)
            mainArea.addSubview(h)
            updatePillHost = h
        }
        layoutUpdatePill()
    }

    /// Centred at the bottom of the pane area, above panes and overlays.
    private func layoutUpdatePill() {
        guard let h = updatePillHost else { return }
        if mainArea.subviews.last !== h {
            h.removeFromSuperview()
            mainArea.addSubview(h)
        }
        let s = h.fittingSize
        h.frame = NSRect(x: ((mainArea.bounds.width - s.width) / 2).rounded(),
                         y: Theme.cardMargin + 12, width: s.width, height: s.height)
    }

    func makeCard(_ id: String) -> PaneCardView {
        let c = PaneCardView(frame: .zero)
        c.terminal.delegate = self
        c.terminal.paneID = id
        c.pane = model.pane(id)
        c.onSplitRight = { [weak self] in self?.focus(id); self?.splitPane(vertical: false) }
        c.onSplitDown = { [weak self] in self?.focus(id); self?.splitPane(vertical: true) }
        c.onZoom = { [weak self] in self?.toggleZoom(id) }
        return c
    }

    // MARK: reconcile with model

    @objc func reconcile() {
        defer { syncFloating(); refreshCards(); publishGroups() }
        if !model.loaded {
            showOverlay("reconnecting", AnyView(ConnectingView(model: model)))
            return
        }
        if model.sessions.isEmpty {
            setSession(nil)
            showOverlay(model.state == .connected ? "firstrun" : "reconnecting",
                        model.state == .connected
                            ? AnyView(FirstRunView(newSession: { [weak self] in self?.newSession(nil) },
                                                   openFolder: { [weak self] in self?.openFolder(nil) }))
                            : AnyView(ConnectingView(model: model)))
            return
        }
        if model.session(ui.sessionID) == nil {
            let last = UserDefaults.standard.string(forKey: "lastSession")
            setSession(model.session(last)?.id ?? model.sessions.first?.id)
        }
        guard let s = model.session(ui.sessionID) else { return }
        let live = Set(s.panes.map(\.id))
        floating.prune(keeping: live)
        layoutRoot = layoutRoot?.pruned(keeping: live.subtracting(floating.ids))
        pruneParked(live: live)
        if layoutRoot == nil, let newest = s.panes.last(where: { !floating.contains($0.id) }) {
            layoutRoot = takeLayout(for: newest.id)
        }
        if let f = ui.focusedPaneID, !focusablePanes.contains(f) { ui.focusedPaneID = nil }
        if ui.focusedPaneID == nil { ui.focusedPaneID = newestPane(in: layoutRoot?.leaves ?? []) ?? floating.top }
        if split.zoomedPane.map({ !live.contains($0) }) ?? false { split.zoomedPane = nil }
        split.root = layoutRoot
        split.reload()
        saveLayout()

        if model.state != .connected {
            showOverlay("reconnecting-banner", AnyView(ReconnectingBanner()))
        } else if s.panes.isEmpty {
            showOverlay("empty", AnyView(EmptySessionView(name: s.name, newPane: { [weak self] in self?.newPane(nil) })))
        } else {
            showOverlay(nil, nil)
        }
    }

    func refreshCards() {
        let docked = split.zoomedPane == nil ? (split.root?.leaves.count ?? 0) : 1
        let multi = docked + floating.visible.count > 1
        for (id, c) in split.cards {
            c.pane = model.pane(id)
            let f = id == ui.focusedPaneID
            c.focused = f && multi
            c.terminal.isFocusedPane = f
            c.terminal.dimmed = multi && !f
        }
        for (id, v) in floatLayer.views {
            let c = v.card
            c.pane = model.pane(id)
            let f = id == ui.focusedPaneID
            c.focused = f
            c.terminal.isFocusedPane = f
            c.terminal.dimmed = !f && !v.isHidden
        }
        model.setOnScreen(window?.isVisible == true
            ? Set(split.cards.keys).union(floating.visible) : [])
        if let f = ui.focusedPaneID {
            model.markSeen(f)
            if let c = cardView(f), window?.firstResponder !== c.terminal, ui.paletteVisible == false,
               !(window?.firstResponder is NSTextView) {
                window?.makeFirstResponder(c.terminal)
            }
        }
        window?.title = model.session(ui.sessionID)?.name ?? "tex"
    }

    func setSession(_ id: String?) {
        guard ui.sessionID != id || (id != nil && layoutRoot == nil) else { return }
        if let cur = ui.sessionID { saveLayout(for: cur) }
        ui.sessionID = id
        split.zoomedPane = nil
        layoutRoot = id.flatMap { LayoutNode.load(session: $0) }
        parked = id.map { LayoutNode.loadParked(session: $0) } ?? []
        floating = id.map { FloatingLayout.load(session: $0) } ?? FloatingLayout()
        lastDockedFocus = nil
        ui.focusedPaneID = id.flatMap { UserDefaults.standard.string(forKey: "focus." + $0) }
        if let id { UserDefaults.standard.set(id, forKey: "lastSession") }
    }

    func saveLayout(for sid: String? = nil) {
        guard let sid = sid ?? ui.sessionID else { return }
        layoutRoot?.save(session: sid)
        LayoutNode.saveParked(parked, session: sid)
        floating.save(session: sid)
        if let f = ui.focusedPaneID { UserDefaults.standard.set(f, forKey: "focus." + sid) }
    }

    private func showOverlay(_ kind: String?, _ view: AnyView?) {
        if kind == overlayKind { return }
        overlayKind = kind
        overlayHost?.removeFromSuperview()
        overlayHost = nil
        split.isHidden = kind == "firstrun" || kind == "reconnecting" || kind == "empty"
        floatLayer.isHidden = split.isHidden
        guard let view else { return }
        let h = NSHostingView(rootView: AnyView(view.ignoresSafeArea()))
        h.frame = mainArea.bounds
        mainArea.addSubview(h)
        overlayHost = h
        layoutUpdatePill()
    }

    // MARK: focus

    func terminalDidFocus(_ view: TerminalView) {
        guard let id = view.paneID, id != ui.focusedPaneID else { return }
        didFocusPane(id)
        noteFocus(id)
        ui.focusedPaneID = id
        saveLayout()
        refreshCards()
    }

    func focus(_ id: String) {
        didFocusPane(id)
        noteFocus(id)
        ui.focusedPaneID = id
        saveLayout()
        refreshCards()
        if let c = cardView(id) { window?.makeFirstResponder(c.terminal) }
    }

    /// Shows a pane in this window: switches session if needed and puts it in the layout.
    func show(pane id: String) {
        guard let p = model.pane(id) else { return }
        if p.sessionID != ui.sessionID { setSession(p.sessionID) }
        if floating.contains(id) {
            if floating.isMinimized(id) { floating.setMinimized(id, false) }
            floating.raise(id)
        } else if layoutRoot?.contains(id) != true {
            // Like switching tabs: the pane's own layout (its split group, or just the pane)
            // replaces the one on screen, which keeps its splits.
            activateLayout(for: id)
        }
        if split.zoomedPane != nil && split.zoomedPane != id && !floating.contains(id) { split.zoomedPane = nil }
        ui.focusedPaneID = id
        reconcile()
        focus(id)
    }

    func show(session id: String) {
        guard let s = model.session(id) else { return }
        setSession(id)
        reconcile()
        if let f = ui.focusedPaneID ?? s.panes.first?.id { focus(f) }
    }

    var focusedPane: Pane? { model.pane(ui.focusedPaneID) }

    var newPaneSize: (Int, Int) {
        if let f = ui.focusedPaneID, let c = cardView(f) { return c.terminal.attachSize }
        let fonts = TerminalFonts.shared
        let pad = TerminalAppearance.shared.settings.insets
        let w = mainArea.bounds.width - 2 * Theme.cardMargin - pad.left - pad.right
        let h = mainArea.bounds.height - 2 * Theme.cardMargin - Theme.cardHeader - pad.top - pad.bottom
        return (max(20, Int(w / fonts.cellWidth)), max(5, Int(h / fonts.cellHeight)))
    }

    // MARK: actions (responder chain)

    @objc func newSession(_ sender: Any?) { createSession(name: nil, cwd: nil) }

    func createSession(name: String?, cwd: String?) {
        let (c, r) = newPaneSize
        model.newSession(name: name, cwd: cwd, cols: c, rows: r) { [weak self] s in
            guard let self else { return }
            self.setSession(s.id)
            self.layoutRoot = s.panes.first.map { LayoutNode(pane: $0.id) }
            self.parked = []
            self.ui.focusedPaneID = s.panes.first?.id
            self.reconcile()
            if let f = self.ui.focusedPaneID { self.focus(f) }
        }
    }

    @objc func openFolder(_ sender: Any?) {
        guard let window else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Open"
        p.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = p.url else { return }
            self?.createSession(name: nil, cwd: url.path)
        }
    }

    @objc func newPane(_ sender: Any?) {
        guard let sid = ui.sessionID else { newSession(nil); return }
        let (c, r) = newPaneSize
        model.newPane(session: sid, cwd: focusedPane?.cwd, cols: c, rows: r) { [weak self] p in
            self?.show(pane: p.id)
        }
    }

    @objc func splitRight(_ sender: Any?) { splitPane(vertical: false) }
    @objc func splitDown(_ sender: Any?) { splitPane(vertical: true) }
    @objc func splitLeft(_ sender: Any?) { splitPane(vertical: false, before: true) }
    @objc func splitUp(_ sender: Any?) { splitPane(vertical: true, before: true) }
    /// Splits along the focused pane's longer side (cells are about twice as tall as wide).
    @objc func splitAuto(_ sender: Any?) {
        let f = dockedAnchor(ui.focusedPaneID).flatMap { split.card($0)?.frame } ?? mainArea.bounds
        splitPane(vertical: f.height > f.width)
    }

    func splitPane(vertical: Bool, before: Bool = false) {
        guard let sid = ui.sessionID, ui.focusedPaneID != nil else { newPane(nil); return }
        let f = dockedAnchor(ui.focusedPaneID)
        var (c, r) = newPaneSize
        if vertical { r = max(1, r / 2) } else { c = max(2, c / 2) }
        model.newPane(session: sid, cwd: focusedPane?.cwd, cols: c, rows: r) { [weak self] p in
            guard let self, sid == self.ui.sessionID else { return }
            self.split.zoomedPane = nil
            if let f, self.layoutRoot?.contains(f) == true { self.layoutRoot?.split(f, with: p.id, vertical: vertical, before: before) }
            else { self.layoutRoot = LayoutNode(pane: p.id) }
            self.ui.focusedPaneID = p.id
            self.reconcile()
            self.focus(p.id)
        }
    }

    @objc func closePane(_ sender: Any?) {
        guard let p = focusedPane else { return }
        if p.runsNonShell, let window {
            let a = NSAlert()
            a.messageText = "Close “\(p.name ?? p.titleParts.name)”?"
            let reopen = ShortcutStore.shared.combo("reopen-closed").map { " (\($0.display))" } ?? ""
            a.informativeText = "A process is still running in this pane. It keeps running for 10 minutes so you can reopen the pane\(reopen); after that it is stopped."
            a.addButton(withTitle: "Close Pane")
            a.addButton(withTitle: "Cancel")
            a.buttons[0].hasDestructiveAction = true
            a.buttons[0].keyEquivalent = "\r" // destructive buttons lose Return; ⏎ confirms, ⎋ cancels
            a.beginSheetModal(for: window) { [weak self] r in
                if r == .alertFirstButtonReturn { self?.reallyClose(p.id) }
            }
        } else {
            reallyClose(p.id)
        }
    }

    /// Middle click on a sidebar row: closes the tab, every pane in it. Asks first, like ⌘W,
    /// when a process is still running in one of them.
    func closeTab(_ panes: [Pane]) {
        guard !panes.isEmpty else { return }
        let close = { [weak self] in
            guard let self else { return }
            for p in panes {
                if self.layoutRoot?.contains(p.id) == true || self.floating.contains(p.id) { self.reallyClose(p.id) }
                else { self.willClosePane(p.id); self.model.closePane(p.id) }
            }
        }
        guard let busy = panes.first(where: \.runsNonShell), let window else { close(); return }
        let a = NSAlert()
        a.messageText = "Close “\(busy.name ?? busy.titleParts.name)”?"
        let reopen = ShortcutStore.shared.combo("reopen-closed").map { " (\($0.display))" } ?? ""
        a.informativeText = "A process is still running in this tab. It keeps running for 10 minutes so you can reopen the tab\(reopen); after that it is stopped."
        a.addButton(withTitle: "Close Tab")
        a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        a.buttons[0].keyEquivalent = "\r" // destructive buttons lose Return; ⏎ confirms, ⎋ cancels
        a.beginSheetModal(for: window) { r in
            if r == .alertFirstButtonReturn { close() }
        }
    }

    /// Closes a pane. Focus moves to the most recently created pane that is left, so
    /// repeated ⌘W closes panes from newest to oldest.
    func reallyClose(_ id: String) {
        willClosePane(id)
        let wasFloating = floating.remove(id)
        if let root = layoutRoot, !root.remove(id) { layoutRoot = nil }
        if layoutRoot == nil && !wasFloating {
            // The last visible pane went away: show the session's newest other pane.
            let others = model.session(ui.sessionID)?.panes.map(\.id).filter { $0 != id && !floating.contains($0) } ?? []
            layoutRoot = others.last.map { takeLayout(for: $0) }
        }
        if ui.focusedPaneID == id || (layoutRoot == nil && floating.visible.isEmpty) {
            let left = focusablePanes.filter { $0 != id }
            ui.focusedPaneID = newestPane(in: layoutRoot?.leaves ?? []) ?? floating.top ?? newestPane(in: left)
        }
        model.closePane(id)
        reconcile()
        if let f = ui.focusedPaneID { focus(f) }
    }

    /// The most recently created of `ids`. Session panes are ordered by `created_at`
    /// (PROTOCOL.md), so the later index is the newer pane.
    func newestPane(in ids: [String]) -> String? {
        let order = model.session(ui.sessionID)?.panes.map(\.id) ?? []
        return ids.max { (order.firstIndex(of: $0) ?? -1) < (order.firstIndex(of: $1) ?? -1) }
    }

    @objc func detachWindow(_ sender: Any?) { window?.close() }

    @objc func focusNextPane(_ sender: Any?) { cycleFocus(1) }
    @objc func focusPreviousPane(_ sender: Any?) { cycleFocus(-1) }

    private func cycleFocus(_ d: Int) {
        let all = focusablePanes
        guard !all.isEmpty else { return }
        let i = all.firstIndex(of: ui.focusedPaneID ?? "") ?? 0
        let id = all[(i + d + all.count) % all.count]
        if split.zoomedPane != nil, layoutRoot?.contains(id) == true { split.zoomedPane = id; split.reload() }
        focus(id)
    }

    @objc func focusPaneLeft(_ sender: Any?) { focusDirection(dx: -1, dy: 0) }
    @objc func focusPaneRight(_ sender: Any?) { focusDirection(dx: 1, dy: 0) }
    @objc func focusPaneUp(_ sender: Any?) { focusDirection(dx: 0, dy: -1) }
    @objc func focusPaneDown(_ sender: Any?) { focusDirection(dx: 0, dy: 1) }

    /// Focuses the nearest pane (docked or floating) whose frame lies in the given
    /// direction (flipped coords: dy = -1 is up).
    private func focusDirection(dx: CGFloat, dy: CGFloat) {
        let d: PaneDirection = dx < 0 ? .left : dx > 0 ? .right : dy < 0 ? .up : .down
        let frames = visibleCardFrames
        guard let f = ui.focusedPaneID, let cur = frames[f] else { return }
        if let id = PaneGeometry.neighbor(of: cur, among: frames, excluding: f, d) { focus(id) }
    }

    // MARK: sessions

    @objc func showSessionSwitcher(_ sender: Any?) { showCommandPalette(sender) }
    @objc func nextSession(_ sender: Any?) { stepSession(1) }
    @objc func previousSession(_ sender: Any?) { stepSession(-1) }

    private func stepSession(_ d: Int) {
        let ss = model.sessions
        guard ss.count > 1, let i = ss.firstIndex(where: { $0.id == ui.sessionID }) else { return }
        show(session: ss[(i + d + ss.count) % ss.count].id)
    }

    @objc func nextPaneAnySession(_ sender: Any?) { stepPaneAnySession(1) }
    @objc func previousPaneAnySession(_ sender: Any?) { stepPaneAnySession(-1) }

    /// ⌃⇥ / ⌃⇧⇥: every tab (sidebar row) of every session, in sidebar order, wrapping
    /// around at either end. A split tab is one stop, not one per pane.
    private func stepPaneAnySession(_ d: Int) {
        let order = PaneGroups.cycleOrder(model.sessions, groups: ui.paneGroups)
        if let id = PaneGroups.step(order, from: ui.focusedPaneID, by: d) { show(pane: id) }
    }

    /// ⌘1…⌘8 pick a session by its sidebar position; ⌘9 picks the last one.
    /// The current session's tabs (sidebar rows), in sidebar order.
    var currentTabs: [PaneGroups.Row] {
        guard let sid = ui.sessionID, let s = model.session(sid) else { return [] }
        return PaneGroups.rows(s.panes, groups: ui.paneGroups[sid] ?? [])
    }

    /// Drag in the sidebar: puts `tab` (its pane ids) just in front of `target` (nil = the
    /// end of the session). The daemon owns the order, so every window and the CLI agree.
    func moveTab(_ tab: [String], before target: [String]?, in sessionID: String) {
        guard let s = model.session(sessionID),
              let r = PaneGroups.moveRequest(tab: tab, before: target, sessionOrder: s.panes.map(\.id)) else { return }
        model.movePanes(r.ids, before: r.before)
    }

    /// ⌃⇧⇞ / ⌃⇧⇟: move the current tab one place up or down, like Rex's
    /// `client.tab.move.backward` / `.forward`. It stops at either end.
    @objc func moveTabBackward(_ sender: Any?) { stepTab(-1) }
    @objc func moveTabForward(_ sender: Any?) { stepTab(1) }

    private func stepTab(_ d: Int) {
        guard let sid = ui.sessionID, let focused = ui.focusedPaneID else { return }
        let tabs = currentTabs.map { $0.panes.map(\.id) }
        guard let i = tabs.firstIndex(where: { $0.contains(focused) }),
              let target = PaneGroups.neighbourTarget(tabs, index: i, by: d) else { NSSound.beep(); return }
        moveTab(tabs[i], before: target, in: sid)
    }

    /// ⌘1…⌘9: the Nth tab of the current session (⌘9 the last), like Rex's `client.tab.goto`.
    @objc func selectTabSlot(_ sender: Any?) {
        guard let id = (sender as? NSMenuItem)?.identifier?.rawValue, id.hasPrefix("tab-"),
              let n = Int(id.dropFirst("tab-".count)) else { return }
        let tabs = currentTabs
        guard let i = CommandHoldTracker.index(slot: n, count: tabs.count),
              let p = PaneGroups.representative(tabs[i], focused: ui.focusedPaneID) else { return }
        show(pane: p.id)
    }

    // MARK: find

    var focusedCard: PaneCardView? { ui.focusedPaneID.flatMap { cardView($0) } }

    @objc func openFind(_ sender: Any?) { focusedCard?.openFind() }
    @objc func findNext(_ sender: Any?) { focusedCard?.findStep("next") }
    @objc func findPrevious(_ sender: Any?) { focusedCard?.findStep("previous") }

    // MARK: scrolling

    @objc func scrollToPreviousPrompt(_ sender: Any?) { focusedCard?.terminal.scroll(prompts: -1) }
    @objc func scrollToNextPrompt(_ sender: Any?) { focusedCard?.terminal.scroll(prompts: 1) }
    @objc func scrollToTop(_ sender: Any?) { focusedCard?.terminal.scroll(to: "top") }
    @objc func scrollToBottom(_ sender: Any?) { focusedCard?.terminal.scroll(to: "bottom") }
    @objc func scrollTerminalPageUp(_ sender: Any?) { focusedCard?.terminal.scrollPage(-1) }
    @objc func scrollTerminalPageDown(_ sender: Any?) { focusedCard?.terminal.scrollPage(1) }

    func toggleZoom(_ id: String) {
        if floating.contains(id) { toggleFloatingZoom(id); return }
        split.zoomedPane = split.zoomedPane == nil ? id : nil
        split.reload()
        refreshCards()
        focus(id)
    }

    @objc func toggleZoomPane(_ sender: Any?) { if let f = ui.focusedPaneID { toggleZoom(f) } }

    @objc func toggleTexSidebar(_ sender: Any?) {
        ui.sidebarVisible.toggle()
        UserDefaults.standard.set(ui.sidebarVisible, forKey: "sidebarVisible")
        NSAnimationContext.runAnimationGroup { _ in layoutViews() }
    }

    @objc func biggerFont(_ sender: Any?) { TerminalFonts.shared.setSize(TerminalFonts.shared.size + 1) }
    @objc func smallerFont(_ sender: Any?) { TerminalFonts.shared.setSize(TerminalFonts.shared.size - 1) }
    @objc func resetFont(_ sender: Any?) { TerminalFonts.shared.setSize(TerminalFonts.defaultSize) }

    @objc func renameCurrentSession(_ sender: Any?) {
        if let s = model.session(ui.sessionID) { renameSession(s) }
    }

    func renameSession(_ s: Session) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = "Rename session"
        let tf = NSTextField(string: s.name)
        tf.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = tf
        a.addButton(withTitle: "Rename")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tf
        a.beginSheetModal(for: window) { [weak self] r in
            let name = tf.stringValue.trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, !name.isEmpty { self?.model.renameSession(s.id, to: name) }
        }
    }

    func renamePane(_ p: Pane) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = "Rename pane"
        a.informativeText = "Leave empty to show the program's title."
        let tf = NSTextField(string: p.name ?? "")
        tf.placeholderString = p.title.isEmpty ? p.titleParts.name : p.title
        tf.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        a.accessoryView = tf
        a.addButton(withTitle: "Rename")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tf
        a.beginSheetModal(for: window) { [weak self] r in
            let name = tf.stringValue.trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, name != (p.name ?? "") { self?.model.renamePane(p.id, to: name) }
        }
    }

    func confirmKillSession(_ s: Session) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = "Stop session “\(s.name)”?"
        let reopen = ShortcutStore.shared.combo("reopen-closed").map { " (\($0.display))" } ?? ""
        a.informativeText = "All \(s.panes.count) pane\(s.panes.count == 1 ? "" : "s") in this session will be stopped after 10 minutes unless you reopen the session\(reopen)."
        a.addButton(withTitle: "Stop Session")
        a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        a.buttons[0].keyEquivalent = "\r" // destructive buttons lose Return; ⏎ confirms, ⎋ cancels
        a.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.willCloseSession(s.id); self?.model.closeSession(s.id) }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleTexSidebar(_:)):
            item.title = ui.sidebarVisible ? "Hide Sidebar" : "Show Sidebar"
            return true
        case #selector(closePane(_:)), #selector(splitRight(_:)), #selector(splitDown(_:)),
             #selector(splitLeft(_:)), #selector(splitUp(_:)), #selector(splitAuto(_:)),
             #selector(toggleZoomPane(_:)), #selector(openFind(_:)):
            return model.isConnected && ui.focusedPaneID != nil
        case #selector(findNext(_:)), #selector(findPrevious(_:)):
            return focusedCard?.isFinding ?? false
        case #selector(findInAllSessions(_:)):
            return model.isConnected && !model.sessions.isEmpty
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)),
             #selector(focusPaneLeft(_:)), #selector(focusPaneRight(_:)),
             #selector(focusPaneUp(_:)), #selector(focusPaneDown(_:)):
            return focusablePanes.count > 1
        case #selector(nextSession(_:)), #selector(previousSession(_:)):
            return model.sessions.count > 1
        case #selector(nextPaneAnySession(_:)), #selector(previousPaneAnySession(_:)):
            return model.sessions.reduce(0) { $0 + $1.panes.count } > 1
        case #selector(scrollToPreviousPrompt(_:)), #selector(scrollToNextPrompt(_:)), #selector(scrollToTop(_:)),
             #selector(scrollToBottom(_:)), #selector(scrollTerminalPageUp(_:)), #selector(scrollTerminalPageDown(_:)):
            return ui.focusedPaneID != nil
        case #selector(newSession(_:)), #selector(openFolder(_:)), #selector(newPane(_:)):
            return model.isConnected
        case #selector(selectTabSlot(_:)):
            guard let id = item.identifier?.rawValue, let n = Int(id.dropFirst("tab-".count)) else { return false }
            return CommandHoldTracker.index(slot: n, count: currentTabs.count) != nil
        case #selector(renameCurrentSession(_:)):
            return model.isConnected && ui.sessionID != nil
        default:
            return validateUndoClose(item) ?? validateLayoutTools(item) ?? validateTerminalTools(item)
                ?? validateNavigation(item) ?? true
        }
    }

    // MARK: palette

    @objc func showCommandPalette(_ sender: Any?) {
        if ui.paletteVisible { hidePalette(); return }
        ui.paletteVisible = true
        paletteModel.query = ""
        paletteModel.selection = 0
        let v = PaletteView(model: model, ui: ui, pm: paletteModel, perform: { [weak self] item, alt in
            self?.performPalette(item, alt: alt)
        }, dismiss: { [weak self] in self?.hidePalette() })
        let h = NSHostingView(rootView: v)
        h.safeAreaRegions = []
        h.frame = rootView.bounds
        rootView.addSubview(h)
        paletteHost = h
        paletteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.ui.paletteVisible, e.window === self.window else { return e }
            return self.paletteKey(e) ? nil : e
        }
    }

    func paletteQuery(_ q: String) { paletteModel.query = q; paletteModel.selection = 0 }

    func hidePalette() {
        ui.paletteVisible = false
        paletteHost?.removeFromSuperview()
        paletteHost = nil
        if let m = paletteMonitor { NSEvent.removeMonitor(m) }
        paletteMonitor = nil
        if let f = ui.focusedPaneID, let c = cardView(f) { window?.makeFirstResponder(c.terminal) }
    }

    private func paletteKey(_ e: NSEvent) -> Bool {
        let items = paletteModel.items(model: model, ui: ui)
        let cmd = e.modifierFlags.contains(.command)
        switch Int(e.keyCode) {
        case 126: // up
            paletteModel.selection = max(0, paletteModel.selection - 1); return true
        case 125: // down
            paletteModel.selection = min(max(0, items.count - 1), paletteModel.selection + 1); return true
        case 36, 76: // return
            if cmd {
                performPalette(.newSession(paletteModel.query), alt: false)
            } else if items.indices.contains(paletteModel.selection) {
                performPalette(items[paletteModel.selection], alt: false)
            }
            return true
        case 53: hidePalette(); return true
        case 51 where cmd: // ⌘⌫ kill
            if items.indices.contains(paletteModel.selection) { performPalette(items[paletteModel.selection], alt: true) }
            return true
        case _ where KeyCombo(event: e).map({ c in
                ["command-palette", "switch-session"].contains { ShortcutStore.shared.combo($0) == c } }) ?? false:
            hidePalette(); return true // the palette's own shortcuts toggle it
        default:
            return false
        }
    }

    private func performPalette(_ item: PaletteItem, alt: Bool) {
        hidePalette()
        switch item {
        case .session(let s): alt ? confirmKillSession(s) : show(session: s.id)
        case .pane(let p, _):
            if alt { show(pane: p.id); closePane(nil) } else { show(pane: p.id) }
        case .newSession(let q):
            let name = q.trimmingCharacters(in: .whitespaces)
            createSession(name: name.isEmpty ? nil : name, cwd: nil)
        case .action(let a):
            guard !alt else { return }
            switch a {
            case .newPane: newPane(nil)
            case .splitRight: splitPane(vertical: false)
            case .splitDown: splitPane(vertical: true)
            case .closePane: closePane(nil)
            case .detach: detachWindow(nil)
            case .toggleSidebar: toggleTexSidebar(nil)
            case .openFolder: openFolder(nil)
            case .rename: renameCurrentSession(nil)
            }
        }
    }

    // MARK: find in all sessions

    private var findAllHost: NSHostingView<FindAllView>?
    private var findAllMonitor: Any?
    private let findAllModel = FindAllModel()

    @objc func findInAllSessions(_ sender: Any?) {
        if findAllHost != nil { hideFindAll(); return }
        if ui.paletteVisible { hidePalette() }
        findAllModel.selection = 0
        if !findAllModel.query.isEmpty { findAllModel.search(model: model) }
        let v = FindAllView(model: model, fm: findAllModel, open: { [weak self] hit in self?.openFindHit(hit) },
                            dismiss: { [weak self] in self?.hideFindAll() })
        let h = NSHostingView(rootView: v)
        h.safeAreaRegions = []
        h.frame = rootView.bounds
        rootView.addSubview(h)
        findAllHost = h
        findAllMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.findAllHost != nil, e.window === self.window else { return e }
            return self.findAllKey(e) ? nil : e
        }
    }

    func hideFindAll() {
        findAllHost?.removeFromSuperview()
        findAllHost = nil
        if let m = findAllMonitor { NSEvent.removeMonitor(m) }
        findAllMonitor = nil
        if let c = focusedCard, !c.isFinding { window?.makeFirstResponder(c.terminal) }
    }

    private func findAllKey(_ e: NSEvent) -> Bool {
        let hits = findAllModel.hits
        switch Int(e.keyCode) {
        case 126: findAllModel.selection = max(0, findAllModel.selection - 1); return true
        case 125: findAllModel.selection = min(max(0, hits.count - 1), findAllModel.selection + 1); return true
        case 36, 76:
            if hits.indices.contains(findAllModel.selection) { openFindHit(hits[findAllModel.selection]) }
            return true
        case 53: hideFindAll(); return true
        default: return false
        }
    }

    /// TEX_UI_DEMO hooks (dev only).
    func demoFind(_ q: String) { focusedCard?.openFind(query: q) }
    func demoFindAll(_ q: String) {
        if findAllHost == nil { findInAllSessions(nil) }
        findAllModel.query = q
        findAllModel.search(model: model)
    }

    /// Shows the pane of a result and opens its find bar on that match.
    private func openFindHit(_ hit: FindAllHit) {
        let q = findAllModel.query
        hideFindAll()
        show(pane: hit.paneID)
        cardView(hit.paneID)?.openFind(query: q, index: hit.line.index)
    }

    // MARK: sidebar

    private func sidebarActions() -> SidebarActions {
        SidebarActions(
            select: { [weak self] id in self?.show(pane: id) },
            toggleSidebar: { [weak self] in self?.toggleTexSidebar(nil) },
            palette: { [weak self] in self?.showCommandPalette(nil) },
            newSession: { [weak self] in self?.newSession(nil) },
            filter: { [weak self] in self?.focusSidebarFilter(nil) },
            killPane: { [weak self] id in
                guard let self else { return }
                if self.layoutRoot?.contains(id) == true { self.reallyClose(id) } else { self.willClosePane(id); self.model.closePane(id) }
            },
            closeTab: { [weak self] panes in self?.closeTab(panes) },
            moveTab: { [weak self] tab, target, sid in self?.moveTab(tab, before: target, in: sid) },
            newPaneIn: { [weak self] sid in
                guard let self else { return }
                if let s = self.model.session(sid) { self.show(session: s.id) }
                self.newPane(nil)
            },
            renameSession: { [weak self] s in self?.renameSession(s) },
            renamePane: { [weak self] p in self?.renamePane(p) },
            killSession: { [weak self] s in self?.confirmKillSession(s) })
    }

    // MARK: window delegate

    func windowWillClose(_ notification: Notification) {
        saveLayout()
        hidePalette()
        hideFindAll()
        // Views detach when removed from the window; the daemon keeps every pane running.
        split.root = nil
        split.reload()
        floatLayer.removeAll()
        (NSApp.delegate as? AppDelegate)?.windowClosed(self)
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshCards() }
}

/// Content view that reports layout passes.
final class RootView: NSView {
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); onLayout?() }
    override func resizeSubviews(withOldSize oldSize: NSSize) { super.resizeSubviews(withOldSize: oldSize); onLayout?() }
}
