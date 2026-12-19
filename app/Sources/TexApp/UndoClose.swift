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

    /// Records `id`'s place in whichever of `layouts` (the shown tab and the parked
    /// ones) holds it.
    static func capture(_ id: String, session: String, in layouts: [LayoutNode]) -> ClosedPaneRecord {
        capture(id, session: session, in: layouts.first { $0.contains(id) })
    }

    /// Whether `root` still has the pane's old place: its sibling subtree, or the leaf
    /// that touched it. A pane that was alone in its tab has no place in any other tab.
    func fits(in root: LayoutNode) -> Bool {
        guard !siblingLeaves.isEmpty, !root.contains(paneID) else { return false }
        return root.node(withLeaves: siblingLeaves) != nil || siblingLeaves.contains { root.contains($0) }
    }

    /// Puts the pane back into `root` (as Rex does): around its old sibling subtree if
    /// that is unchanged, else next to the old neighbouring leaf. Returns false, leaving
    /// `root` alone, when the place is gone; the caller then reopens it as its own tab.
    @discardableResult
    func place(in root: LayoutNode) -> Bool {
        guard fits(in: root) else { return false }
        if let node = root.node(withLeaves: siblingLeaves) {
            node.wrap(with: paneID, vertical: vertical, before: before, ratio: ratio)
            return true
        }
        // The neighbour is the sibling leaf that touched the pane.
        let candidates = before ? siblingLeaves : siblingLeaves.reversed()
        guard let n = candidates.first(where: { root.contains($0) }) else { return false }
        root.split(n, with: paneID, vertical: vertical, before: before)
        return true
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
        let layouts = sid == ui.sessionID
            ? (layoutRoot.map { [$0] } ?? []) + parked
            : (LayoutNode.load(session: sid).map { [$0] } ?? []) + LayoutNode.loadParked(session: sid)
        ClosedLayouts.shared.record(.capture(id, session: sid, in: layouts))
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
        let shown = (layoutRoot.map { [$0] } ?? []) + parked
        if shown.contains(where: { $0.contains(p.id) }) {
            activateLayout(for: p.id)
        } else if let host = shown.first(where: { rec.fits(in: $0) }) {
            // Its old split: bring that tab on screen and put the pane back in it.
            if host !== layoutRoot, let leaf = host.leaves.first { activateLayout(for: leaf) }
            if let root = layoutRoot { rec.place(in: root) }
        } else {
            // It was a tab of its own, or its place is gone: reopen it as its own tab.
            activateLayout(for: p.id)
        }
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
