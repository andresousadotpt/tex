import AppKit

// Floating panes and moving panes in the layout. Owned by the layout agent.
// State lives in `floating` (FloatingLayout.swift); views in FloatingPaneView.swift.
extension MainWindowController {

    // MARK: plumbing

    func installFloatLayer() {
        floatLayer.makeCard = { [weak self] id in self?.makeCard(id) ?? PaneCardView() }
        floatLayer.onActivate = { [weak self] id in self?.focus(id) }
        floatLayer.onRestore = { [weak self] id in self?.restoreFloating(id) }
        floatLayer.onFrameChanged = { [weak self] id, f in
            guard let self else { return }
            if self.floating.zoomed == id { self.floating.zoomed = nil }
            self.floating.setFrame(id, f, in: self.floatLayer.area)
            self.syncFloating()
            self.saveLayout()
        }
    }

    func syncFloating() {
        floatLayer.update(floating) { [model] id in model.pane(id).map { $0.name ?? $0.titleParts.name } ?? "pane" }
    }

    /// The card showing `id`, docked or floating.
    func cardView(_ id: String) -> PaneCardView? { split.card(id) ?? floatLayer.card(id) }

    /// Panes that can take focus: docked leaves, then shown floating panes back to front.
    var focusablePanes: [String] { (layoutRoot?.leaves ?? []) + floating.visible }

    /// Frames of every shown card, in main-area coordinates.
    var visibleCardFrames: [String: NSRect] {
        var r: [String: NSRect] = [:]
        for (id, c) in split.cards where !c.isHidden { r[id] = c.frame }
        for id in floating.visible { if let f = floatLayer.cardFrame(id) { r[id] = f } }
        return r
    }

    /// `id` if it is docked, else the docked pane that last had focus, else the newest docked pane.
    func dockedAnchor(_ id: String?) -> String? {
        guard let root = layoutRoot else { return nil }
        if let id, root.contains(id) { return id }
        if let l = lastDockedFocus, root.contains(l) { return l }
        return newestPane(in: root.leaves)
    }

    /// Bookkeeping when a pane gets focus: floating panes come to the front.
    func noteFocus(_ id: String) {
        if floating.contains(id) {
            if floating.isMinimized(id) { floating.setMinimized(id, false) }
            floating.raise(id)
            syncFloating()
        } else if layoutRoot?.contains(id) == true {
            lastDockedFocus = id
        }
    }

    /// Focus after the focused floating pane went away: a docked pane, else another floating one.
    private func focusAfterHiding() {
        if let next = dockedAnchor(nil) ?? floating.top {
            focus(next)
        } else {
            ui.focusedPaneID = nil
            window?.makeFirstResponder(nil)
            refreshCards()
            saveLayout()
        }
    }

    func toggleFloatingZoom(_ id: String) {
        floating.zoomed = floating.zoomed == id ? nil : id
        syncFloating()
        focus(id)
    }

    private func restoreFloating(_ id: String) {
        floating.setMinimized(id, false)
        syncFloating()
        focus(id)
    }

    // MARK: float / dock

    @objc func toggleFloatPane(_ sender: Any?) {
        guard let f = ui.focusedPaneID, model.pane(f) != nil else { return }
        if floating.contains(f) { dock(f) } else { float(f) }
    }

    private func float(_ id: String) {
        guard let root = layoutRoot, root.contains(id) else { return }
        if split.zoomedPane == id { split.zoomedPane = nil }
        if !root.remove(id) { layoutRoot = nil }
        if lastDockedFocus == id { lastDockedFocus = nil }
        floating.add(id, in: floatLayer.area)
        reconcile()
        focus(id)
    }

    private func dock(_ id: String) {
        floating.remove(id)
        if let root = layoutRoot, let a = dockedAnchor(nil) {
            let fr = split.card(a)?.frame ?? split.bounds
            root.split(a, with: id, vertical: fr.height > fr.width)
        } else {
            layoutRoot = LayoutNode(pane: id)
        }
        split.zoomedPane = nil
        reconcile()
        focus(id)
    }

    // MARK: minimize

    @objc func minimizeFloating(_ sender: Any?) {
        switch floating.toggleMinimize(focused: ui.focusedPaneID) {
        case .minimized:
            syncFloating()
            focusAfterHiding()
        case .restored(let id):
            syncFloating()
            focus(id)
        case .none:
            return
        }
    }

    @objc func minimizeAllFloating(_ sender: Any?) {
        guard !floating.isEmpty else { return }
        let focusWasFloating = ui.focusedPaneID.map { floating.contains($0) } ?? false
        if floating.toggleMinimizeAll() {
            syncFloating()
            if focusWasFloating { focusAfterHiding() } else { saveLayout() }
        } else {
            syncFloating()
            if let t = floating.top { focus(t) }
        }
    }

    // MARK: move

    @objc func movePaneLeft(_ sender: Any?) { movePane(.left) }
    @objc func movePaneRight(_ sender: Any?) { movePane(.right) }
    @objc func movePaneUp(_ sender: Any?) { movePane(.up) }
    @objc func movePaneDown(_ sender: Any?) { movePane(.down) }

    private var layoutArea: NSRect { split.bounds.insetBy(dx: Theme.cardMargin, dy: Theme.cardMargin) }

    /// Swaps the focused docked pane with its neighbour in `d`. A zoomed layout is unzoomed
    /// first, so the move is visible.
    func movePane(_ d: PaneDirection) {
        guard let f = ui.focusedPaneID, let root = layoutRoot, root.contains(f) else { return }
        if split.zoomedPane != nil { split.zoomedPane = nil; split.reload() }
        if root.move(f, d, in: layoutArea) { split.reload() }
        saveLayout()
        refreshCards()
        focus(f)
    }

    // MARK: menus

    func validateLayoutTools(_ item: NSMenuItem) -> Bool? {
        let f = ui.focusedPaneID
        switch item.action {
        case #selector(toggleFloatPane(_:)):
            return model.isConnected && f.map { floating.contains($0) || layoutRoot?.contains($0) == true } ?? false
        case #selector(minimizeFloating(_:)):
            return f.map { floating.visible.contains($0) } == true || !floating.minimized.isEmpty
        case #selector(minimizeAllFloating(_:)):
            return !floating.isEmpty
        case #selector(movePaneLeft(_:)): return canMove(.left)
        case #selector(movePaneRight(_:)): return canMove(.right)
        case #selector(movePaneUp(_:)): return canMove(.up)
        case #selector(movePaneDown(_:)): return canMove(.down)
        default: return nil
        }
    }

    private func canMove(_ d: PaneDirection) -> Bool {
        guard let f = ui.focusedPaneID, let root = layoutRoot else { return false }
        return root.neighbor(of: f, d, in: layoutArea) != nil
    }
}
