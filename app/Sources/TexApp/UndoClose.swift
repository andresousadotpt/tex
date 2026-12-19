import AppKit

// Reopen closed panes and sessions (⇧⌘T). The daemon keeps closed panes running for a
// while (`close_pane` / `close_session` / `undo_close`, PROTOCOL.md "Closing and
// reopening"); the app remembers where each pane sat in its split layout.

/// Where a closed pane sat in its window's layout, so reopening can put it back.
struct ClosedPaneRecord: Equatable {
    var paneID: String
    var sessionID: String
    /// Leaves of the subtree that shared the pane's split (empty: the pane was alone).
    var siblingLeaves: [String] = []
    /// The split the pane was in.
    var vertical = false
    /// The pane was the first child (left / above).
    var before = false
    var ratio: Double = 0.5

    /// Records `id`'s place in `root` (call before removing it).
    static func capture(_ id: String, session: String, in root: LayoutNode?) -> ClosedPaneRecord {
        var rec = ClosedPaneRecord(paneID: id, sessionID: session)
        guard let root, let (parent, index) = root.parentOfLeaf(id) else { return rec }
        let sibling = parent.children[1 - index]
        rec.siblingLeaves = sibling.leaves
        rec.vertical = parent.vertical
        rec.before = index == 0
        rec.ratio = parent.ratio
        return rec
    }

    /// The layout with the pane put back: around its old sibling subtree if that is still
    /// there unchanged, else next to the old neighbouring leaf, else next to `focused`,
    /// else as the only pane. Returns `root` unchanged if it already shows the pane.
    func restore(into root: LayoutNode?, focused: String?) -> LayoutNode {
        guard let root else { return LayoutNode(pane: paneID) }
        if root.contains(paneID) { return root }
        if !siblingLeaves.isEmpty, let node = root.node(withLeaves: siblingLeaves) {
            node.wrap(with: paneID, vertical: vertical, before: before, ratio: ratio)
            return root
        }
        // The neighbour is the sibling leaf that touched the pane.
        let candidates = before ? siblingLeaves : siblingLeaves.reversed()
        if let n = candidates.first(where: { root.contains($0) }) {
            root.split(n, with: paneID, vertical: vertical, before: before)
            return root
        }
        if let f = focused, root.contains(f) {
            root.split(f, with: paneID, vertical: false)
            return root
        }
        if let first = root.leaves.first {
            root.split(first, with: paneID, vertical: false)
            return root
        }
        return LayoutNode(pane: paneID)
    }
}

extension LayoutNode {
    /// The split holding leaf `id` and the leaf's index in it.
    func parentOfLeaf(_ id: String) -> (LayoutNode, Int)? {
        for (i, c) in children.enumerated() {
            if c.paneID == id { return (self, i) }
            if let r = c.parentOfLeaf(id) { return r }
        }
        return nil
    }

    /// The node whose leaves are exactly `ids`, in order.
    func node(withLeaves ids: [String]) -> LayoutNode? {
        let mine = leaves
        if mine == ids { return self }
        guard Set(ids).isSubset(of: Set(mine)) else { return nil }
        for c in children { if let n = c.node(withLeaves: ids) { return n } }
        return nil
    }

    /// Turns this node into a split of (a copy of) itself and a new leaf.
    func wrap(with newID: String, vertical v: Bool, before: Bool, ratio r: Double) {
        let moved = LayoutNode(pane: "")
        moved.paneID = paneID
        moved.vertical = vertical
        moved.ratio = ratio
        moved.children = children
        moved.dragged = dragged
        let new = LayoutNode(pane: newID)
        paneID = nil
        vertical = v
        ratio = r
        dragged = nil
        children = before ? [new, moved] : [moved, new]
    }
}

/// Layout records for panes closed in any window of this app run, newest last.
final class ClosedLayouts {
    static let shared = ClosedLayouts()
    private(set) var panes: [ClosedPaneRecord] = []
    /// Mirrors the daemon's bound; older records can't be reopened anyway.
    let limit = 20

    func record(_ r: ClosedPaneRecord) {
        panes.removeAll { $0.paneID == r.paneID }
        panes.append(r)
        if panes.count > limit { panes.removeFirst(panes.count - limit) }
    }

    func take(_ paneID: String) -> ClosedPaneRecord? {
        guard let i = panes.lastIndex(where: { $0.paneID == paneID }) else { return nil }
        return panes.remove(at: i)
    }
}

extension MainWindowController {
    /// Called just before a pane is closed from this window (⌘W, palette, sidebar).
    func willClosePane(_ id: String) {
        let sid = model.pane(id)?.sessionID ?? ui.sessionID ?? ""
        let root = sid == ui.sessionID ? layoutRoot : nil
        ClosedLayouts.shared.record(.capture(id, session: sid, in: root))
    }

    /// Called just before a session is stopped from this window. Its layout is saved per
    /// session, so reopening it restores the splits.
    func willCloseSession(_ id: String) {
        if id == ui.sessionID { saveLayout(for: id) }
    }

    @objc func reopenClosed(_ sender: Any?) {
        model.undoClose { [weak self] result in
            guard let self else { return }
            switch result {
            case nil: NSSound.beep()
            case .session(let s): self.show(session: s.id)
            case .pane(let p): self.restoreClosedPane(p)
            }
        }
    }

    private func restoreClosedPane(_ p: Pane) {
        let rec = ClosedLayouts.shared.take(p.id) ?? ClosedPaneRecord(paneID: p.id, sessionID: p.sessionID)
        let sid = p.sessionID.isEmpty ? rec.sessionID : p.sessionID
        guard model.session(sid) != nil else { return }
        if ui.sessionID != sid { setSession(sid) }
        layoutRoot = rec.restore(into: layoutRoot, focused: ui.focusedPaneID)
        split.zoomedPane = nil
        ui.focusedPaneID = p.id
        reconcile()
        focus(p.id)
    }

    func validateUndoClose(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        // The daemon's stack outlives the app, so this is enabled whenever connected;
        // with nothing to reopen it beeps.
        case #selector(reopenClosed(_:)): return model.isConnected
        default: return nil
        }
    }
}
