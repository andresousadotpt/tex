import AppKit

/// Moving tabs: reordering inside a session and moving a tab to another session, like Rex's
/// `session.move_window` / `session.transfer_window`. The daemon owns the order and the
/// session of each pane (`move_panes`, PROTOCOL.md "Tab order"); split layouts are the
/// app's, so a split tab's layout is carried over here.
extension MainWindowController {
    /// Puts `tab` (its pane ids, layout order) just in front of `target` (a tab of session
    /// `dst`; nil = the end of it). `src` is the session the tab is in now. A tab that had
    /// focus is followed into its new session.
    func moveTab(_ tab: [String], before target: [String]?, from src: String, to dst: String) {
        guard let d = model.session(dst), model.session(src) != nil,
              let r = PaneGroups.moveRequest(tab: tab, before: target, sessionOrder: d.panes.map(\.id),
                                             sameSession: src == dst) else { return }
        guard src != dst else { model.movePanes(r.ids, before: r.before); return }

        let follow = ui.focusedPaneID.flatMap { tab.contains($0) ? $0 : nil }
        if tab.count > 1 { Self.carrySplit(tab, from: src, to: dst) }
        model.movePanes(r.ids, to: dst, before: r.before)
        if let follow { show(pane: follow) }
    }

    /// Takes the split layout that holds `tab` out of session `src` and parks it in `dst`,
    /// in every window and in the saved layouts, so the panes stay one tab.
    static func carrySplit(_ tab: [String], from src: String, to dst: String) {
        let windows = (NSApp.delegate as? AppDelegate)?.mainWindows ?? []
        guard let first = tab.first else { return }
        let holds = { (n: LayoutNode) in n.contains(first) }
        var layout: LayoutNode?
        // The freshest copy is in a window showing `src`; else the saved one.
        for wc in windows where wc.ui.sessionID == src {
            if let root = wc.layoutRoot, holds(root) { layout = layout ?? root.copy() }
            if let p = wc.parked.first(where: holds) { layout = layout ?? p.copy() }
            wc.parked.removeAll(where: holds)
        }
        if let saved = LayoutNode.load(session: src), holds(saved) {
            layout = layout ?? saved.copy()
            LayoutNode.removeSaved(session: src)
        }
        var savedParked = LayoutNode.loadParked(session: src)
        if let p = savedParked.first(where: holds) { layout = layout ?? p.copy() }
        savedParked.removeAll(where: holds)
        LayoutNode.saveParked(savedParked, session: src)
        guard let layout, layout.leaves.count > 1 else { return }

        LayoutNode.saveParked(LayoutNode.loadParked(session: dst) + [layout], session: dst)
        for wc in windows where wc.ui.sessionID == dst {
            wc.parked.append(layout.copy())
            wc.saveLayout()
        }
    }

    /// Move Tab to Previous / Next Session: the current tab goes to the end of the session
    /// above or below in the sidebar, and focus goes with it.
    @objc func moveTabToPreviousSession(_ sender: Any?) { moveTabToAdjacentSession(-1) }
    @objc func moveTabToNextSession(_ sender: Any?) { moveTabToAdjacentSession(1) }

    private func moveTabToAdjacentSession(_ d: Int) {
        guard let sid = ui.sessionID, let focused = ui.focusedPaneID,
              let i = model.sessions.firstIndex(where: { $0.id == sid }),
              model.sessions.indices.contains(i + d),
              let tab = currentTabs.first(where: { $0.panes.contains { $0.id == focused } }) else { NSSound.beep(); return }
        moveTab(tab.panes.map(\.id), before: nil, from: sid, to: model.sessions[i + d].id)
    }
}

extension LayoutNode {
    /// An independent copy (`pruned` changes a node in place, so windows never share one).
    func copy() -> LayoutNode {
        guard let d = try? JSONEncoder().encode(self), let n = try? JSONDecoder().decode(LayoutNode.self, from: d) else { return self }
        return n
    }

    static func removeSaved(session: String) {
        UserDefaults.standard.removeObject(forKey: "layout." + session)
    }
}
