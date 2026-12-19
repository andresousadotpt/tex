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
}

final class TexWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, TerminalViewDelegate, NSMenuItemValidation {
    let ui = WindowState()
    private let model = AppModel.shared
    private var layoutRoot: LayoutNode?

    private let rootView = RootView()
    private var sidebarHost: NSHostingView<SidebarView>!
    private let mainArea = NSView()
    private let split = SplitContainerView()
    private var overlayHost: NSHostingView<AnyView>?
    private var overlayKind: String?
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
        w.appearance = NSAppearance(named: .darkAqua)
        w.minSize = NSSize(width: 560, height: 320)
        w.isMovableByWindowBackground = false
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        self.init(window: w)
        w.delegate = self
        build()
        w.setFrameAutosaveName("TexMainWindow")
        if !w.setFrameUsingName("TexMainWindow") { w.center() }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(reconcile), name: AppModel.sessionsChanged, object: nil)
        nc.addObserver(self, selector: #selector(reconcile), name: AppModel.connectionChanged, object: nil)
        reconcile()
    }

    // MARK: view tree

    private func build() {
        guard let window else { return }
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = Theme.windowBG.cgColor
        window.contentView = rootView

        sidebarHost = NSHostingView(rootView: SidebarView(model: model, ui: ui, actions: sidebarActions()))
        sidebarHost.sizingOptions = []
        rootView.addSubview(sidebarHost)
        rootView.addSubview(mainArea)
        mainArea.addSubview(split)
        split.makeCard = { [weak self] id in self?.makeCard(id) ?? PaneCardView() }
        split.onLayoutChanged = { [weak self] in self?.saveLayout() }
        rootView.onLayout = { [weak self] in self?.layoutViews() }
        layoutViews()
    }

    private func layoutViews() {
        let b = rootView.bounds
        let sw = ui.sidebarVisible ? Theme.sidebarWidth : 0
        sidebarHost.frame = NSRect(x: 0, y: 0, width: Theme.sidebarWidth, height: b.height)
        sidebarHost.isHidden = !ui.sidebarVisible
        mainArea.frame = NSRect(x: sw, y: 0, width: b.width - sw, height: b.height)
        split.frame = mainArea.bounds
        split.topLeftHeaderInset = ui.sidebarVisible ? 0 : 70
        overlayHost?.frame = mainArea.bounds
        paletteHost?.frame = rootView.bounds
    }

    private func makeCard(_ id: String) -> PaneCardView {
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
        defer { refreshCards() }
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
        layoutRoot = layoutRoot?.pruned(keeping: live)
        if layoutRoot == nil, let newest = s.panes.last { layoutRoot = LayoutNode(pane: newest.id) }
        if let f = ui.focusedPaneID, !(layoutRoot?.contains(f) ?? false) { ui.focusedPaneID = nil }
        if ui.focusedPaneID == nil { ui.focusedPaneID = newestPane(in: layoutRoot?.leaves ?? []) }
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

    private func refreshCards() {
        let multi = (split.root?.leaves.count ?? 0) > 1 && split.zoomedPane == nil
        for (id, c) in split.cards {
            c.pane = model.pane(id)
            let f = id == ui.focusedPaneID
            c.focused = f && multi
            c.terminal.isFocusedPane = f
            c.terminal.dimmed = multi && !f
        }
        if let f = ui.focusedPaneID {
            model.markSeen(f)
            if let c = split.card(f), window?.firstResponder !== c.terminal, ui.paletteVisible == false,
               !(window?.firstResponder is NSTextView) {
                window?.makeFirstResponder(c.terminal)
            }
        }
        window?.title = model.session(ui.sessionID)?.name ?? "tex"
    }

    private func setSession(_ id: String?) {
        guard ui.sessionID != id || (id != nil && layoutRoot == nil) else { return }
        if let cur = ui.sessionID { saveLayout(for: cur) }
        ui.sessionID = id
        split.zoomedPane = nil
        layoutRoot = id.flatMap { LayoutNode.load(session: $0) }
        ui.focusedPaneID = id.flatMap { UserDefaults.standard.string(forKey: "focus." + $0) }
        if let id { UserDefaults.standard.set(id, forKey: "lastSession") }
    }

    private func saveLayout(for sid: String? = nil) {
        guard let sid = sid ?? ui.sessionID else { return }
        layoutRoot?.save(session: sid)
        if let f = ui.focusedPaneID { UserDefaults.standard.set(f, forKey: "focus." + sid) }
    }

    private func showOverlay(_ kind: String?, _ view: AnyView?) {
        if kind == overlayKind { return }
        overlayKind = kind
        overlayHost?.removeFromSuperview()
        overlayHost = nil
        split.isHidden = kind == "firstrun" || kind == "reconnecting" || kind == "empty"
        guard let view else { return }
        let h = NSHostingView(rootView: AnyView(view.ignoresSafeArea()))
        h.frame = mainArea.bounds
        mainArea.addSubview(h)
        overlayHost = h
    }

    // MARK: focus

    func terminalDidFocus(_ view: TerminalView) {
        guard let id = view.paneID, id != ui.focusedPaneID else { return }
        ui.focusedPaneID = id
        saveLayout()
        refreshCards()
    }

    func focus(_ id: String) {
        ui.focusedPaneID = id
        saveLayout()
        refreshCards()
        if let c = split.card(id) { window?.makeFirstResponder(c.terminal) }
    }

    /// Shows a pane in this window: switches session if needed and puts it in the layout.
    func show(pane id: String) {
        guard let p = model.pane(id) else { return }
        if p.sessionID != ui.sessionID { setSession(p.sessionID) }
        if layoutRoot == nil {
            layoutRoot = LayoutNode(pane: id)
        } else if !(layoutRoot!.contains(id)) {
            if let f = ui.focusedPaneID, layoutRoot!.contains(f) { layoutRoot!.replace(f, with: id) }
            else { layoutRoot = LayoutNode(pane: id) }
        }
        if split.zoomedPane != nil && split.zoomedPane != id { split.zoomedPane = nil }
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

    private var focusedPane: Pane? { model.pane(ui.focusedPaneID) }

    private var newPaneSize: (Int, Int) {
        if let f = ui.focusedPaneID, let c = split.card(f) { return c.terminal.attachSize }
        let fonts = TerminalFonts.shared
        let w = mainArea.bounds.width - 2 * Theme.cardMargin - 28
        let h = mainArea.bounds.height - 2 * Theme.cardMargin - Theme.cardHeader - 8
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

    func splitPane(vertical: Bool) {
        guard let sid = ui.sessionID, let f = ui.focusedPaneID else { newPane(nil); return }
        var (c, r) = newPaneSize
        if vertical { r = max(1, r / 2) } else { c = max(2, c / 2) }
        model.newPane(session: sid, cwd: focusedPane?.cwd, cols: c, rows: r) { [weak self] p in
            guard let self, sid == self.ui.sessionID else { return }
            self.split.zoomedPane = nil
            if self.layoutRoot?.contains(f) == true { self.layoutRoot?.split(f, with: p.id, vertical: vertical) }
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
            a.messageText = "Close “\(p.titleParts.name)”?"
            a.informativeText = "A process is still running in this pane. Closing it stops the process."
            a.addButton(withTitle: "Close Pane")
            a.addButton(withTitle: "Cancel")
            a.buttons[0].hasDestructiveAction = true
            a.beginSheetModal(for: window) { [weak self] r in
                if r == .alertFirstButtonReturn { self?.reallyClose(p.id) }
            }
        } else {
            reallyClose(p.id)
        }
    }

    /// Closes a pane. Focus moves to the most recently created pane that is left, so
    /// repeated ⌘W closes panes from newest to oldest.
    func reallyClose(_ id: String) {
        if let root = layoutRoot, !root.remove(id) { layoutRoot = nil }
        if layoutRoot == nil {
            // The last visible pane went away: show the session's newest other pane.
            let others = model.session(ui.sessionID)?.panes.map(\.id).filter { $0 != id } ?? []
            layoutRoot = others.last.map { LayoutNode(pane: $0) }
        }
        if ui.focusedPaneID == id || layoutRoot == nil {
            ui.focusedPaneID = newestPane(in: (layoutRoot?.leaves ?? []).filter { $0 != id })
        }
        model.killPane(id)
        reconcile()
        if let f = ui.focusedPaneID { focus(f) }
    }

    /// The most recently created of `ids`. Session panes are ordered by `created_at`
    /// (PROTOCOL.md), so the later index is the newer pane.
    private func newestPane(in ids: [String]) -> String? {
        let order = model.session(ui.sessionID)?.panes.map(\.id) ?? []
        return ids.max { (order.firstIndex(of: $0) ?? -1) < (order.firstIndex(of: $1) ?? -1) }
    }

    @objc func detachWindow(_ sender: Any?) { window?.close() }

    @objc func focusNextPane(_ sender: Any?) { cycleFocus(1) }
    @objc func focusPreviousPane(_ sender: Any?) { cycleFocus(-1) }

    private func cycleFocus(_ d: Int) {
        guard let leaves = layoutRoot?.leaves, !leaves.isEmpty else { return }
        let i = leaves.firstIndex(of: ui.focusedPaneID ?? "") ?? 0
        let id = leaves[(i + d + leaves.count) % leaves.count]
        if split.zoomedPane != nil { split.zoomedPane = id; split.reload() }
        focus(id)
    }

    func toggleZoom(_ id: String) {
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

    func confirmKillSession(_ s: Session) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = "Stop session “\(s.name)”?"
        a.informativeText = "All \(s.panes.count) pane\(s.panes.count == 1 ? "" : "s") in this session will be stopped."
        a.addButton(withTitle: "Stop Session")
        a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        a.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.model.killSession(s.id) }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleTexSidebar(_:)):
            item.title = ui.sidebarVisible ? "Hide Sidebar" : "Show Sidebar"
            return true
        case #selector(closePane(_:)), #selector(splitRight(_:)), #selector(splitDown(_:)),
             #selector(toggleZoomPane(_:)):
            return model.isConnected && ui.focusedPaneID != nil
        case #selector(focusNextPane(_:)), #selector(focusPreviousPane(_:)):
            return (layoutRoot?.leaves.count ?? 0) > 1
        case #selector(newSession(_:)), #selector(openFolder(_:)), #selector(newPane(_:)):
            return model.isConnected
        case #selector(renameCurrentSession(_:)):
            return model.isConnected && ui.sessionID != nil
        default:
            return true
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
        if let f = ui.focusedPaneID, let c = split.card(f) { window?.makeFirstResponder(c.terminal) }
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
        case 40 where cmd: hidePalette(); return true // ⌘K toggles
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

    // MARK: sidebar

    private func sidebarActions() -> SidebarActions {
        SidebarActions(
            select: { [weak self] id in self?.show(pane: id) },
            toggleSidebar: { [weak self] in self?.toggleTexSidebar(nil) },
            palette: { [weak self] in self?.showCommandPalette(nil) },
            newSession: { [weak self] in self?.newSession(nil) },
            killPane: { [weak self] id in
                guard let self else { return }
                if self.layoutRoot?.contains(id) == true { self.reallyClose(id) } else { self.model.killPane(id) }
            },
            newPaneIn: { [weak self] sid in
                guard let self else { return }
                if let s = self.model.session(sid) { self.show(session: s.id) }
                self.newPane(nil)
            },
            renameSession: { [weak self] s in self?.renameSession(s) },
            killSession: { [weak self] s in self?.confirmKillSession(s) })
    }

    // MARK: window delegate

    func windowWillClose(_ notification: Notification) {
        saveLayout()
        hidePalette()
        // Views detach when removed from the window; the daemon keeps every pane running.
        split.root = nil
        split.reload()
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
