import Foundation

/// Tabs, like Rex tabs. Nomenclature: a *pane* is one shell (one daemon pane, one card
/// on screen); a *tab* is one sidebar row, either a lone pane or every pane of a split
/// layout. A session has one active layout on screen and any number of parked ones (other
/// splits the user switched away from). A pane outside every layout is a tab of its own.
enum PaneGroups {
    /// One tab (sidebar row): a lone pane, or every pane of a split group.
    struct Row: Identifiable {
        var panes: [Pane]
        var id: String { panes.first?.id ?? "" }
    }

    /// Rows for `panes` (in session order). A group's row sits where its first pane would,
    /// and lists its panes in layout order. Panes missing from `panes` (filtered out) are
    /// left out of the row; a group with no panes left has no row.
    static func rows(_ panes: [Pane], groups: [[String]]) -> [Row] {
        let byID = Dictionary(panes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var groupOf: [String: Int] = [:]
        for (i, g) in groups.enumerated() where g.count > 1 {
            for id in g where groupOf[id] == nil { groupOf[id] = i }
        }
        var emitted = Set<Int>()
        var rows: [Row] = []
        for p in panes {
            guard let g = groupOf[p.id] else { rows.append(Row(panes: [p])); continue }
            guard emitted.insert(g).inserted else { continue }
            rows.append(Row(panes: groups[g].filter { groupOf[$0] == g }.compactMap { byID[$0] }))
        }
        return rows
    }

    /// Every tab of `sessions` in sidebar order (sessions in order, then each session's
    /// rows), as the pane ids of each tab in layout order.
    static func cycleOrder(_ sessions: [Session], groups: [String: [[String]]]) -> [[String]] {
        sessions.flatMap { s in rows(s.panes, groups: groups[s.id] ?? []).map { $0.panes.map(\.id) } }
    }

    /// The pane ⌃⇥ (`d` = 1) or ⌃⇧⇥ (`d` = -1) lands on: the first pane of the next or
    /// previous tab, wrapping around. It never steps through the panes of a split.
    static func step(_ order: [[String]], from focused: String?, by d: Int) -> String? {
        guard order.count > 1 else { return nil }
        let i = order.firstIndex { $0.contains(focused ?? "") } ?? (d > 0 ? -1 : 0)
        return order[(i + d + order.count) % order.count].first
    }

    /// The `move_panes` request that puts `tab` (its pane ids, layout order) just in front
    /// of `target` (a tab of the destination session; nil = the end). `sessionOrder` is the
    /// destination's pane ids in daemon order; `sameSession` says whether the tab is already
    /// in it. `before` is the target's first pane in session order, since that is where its
    /// row sits. Nil when nothing would change.
    static func moveRequest(tab: [String], before target: [String]?, sessionOrder: [String],
                            sameSession: Bool = true) -> (ids: [String], before: String?)? {
        guard !tab.isEmpty else { return nil }
        let moving = Set(tab)
        var before: String?
        if let target {
            if target.contains(where: moving.contains) { return nil }
            let t = Set(target)
            guard let first = sessionOrder.first(where: t.contains) else { return nil }
            before = first
        }
        if sameSession, reordered(sessionOrder, id: { $0 }, moving: tab, before: before) == sessionOrder { return nil }
        return (tab, before)
    }

    /// `items` after `move_panes`: `ids` taken out and put back, in that order, just before
    /// `before` (nil or unknown = the end). The daemon does the same (PROTOCOL.md "Tab order").
    static func reordered<T>(_ items: [T], id: (T) -> String, moving ids: [String], before: String?) -> [T] {
        let moving = Set(ids)
        let byID = Dictionary(items.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
        let rest = items.filter { !moving.contains(id($0)) }
        let at = before.flatMap { b in rest.firstIndex { id($0) == b } } ?? rest.count
        return Array(rest[..<at]) + ids.compactMap { byID[$0] } + Array(rest[at...])
    }

    /// The tab ⌃⇧⇞ (`d` = -1) or ⌃⇧⇟ (`d` = 1) moves the tab at `index` in front of, as
    /// `move_panes` wants it: `.some(nil)` = the end; nil = it can't move that way.
    static func neighbourTarget(_ tabs: [[String]], index i: Int, by d: Int) -> [String]?? {
        guard tabs.indices.contains(i) else { return nil }
        if d < 0 { return i > 0 ? .some(tabs[i - 1]) : nil }
        guard i + 1 < tabs.count else { return nil }
        return i + 2 < tabs.count ? .some(tabs[i + 2]) : .some(nil)
    }

    /// The pane a row stands for: the focused one if it is in the row, else the first.
    static func representative(_ row: Row, focused: String?) -> Pane? {
        row.panes.first { $0.id == focused } ?? row.panes.first
    }
}

extension LayoutNode {
    static func loadParked(session: String) -> [LayoutNode] {
        guard let d = UserDefaults.standard.data(forKey: "parked." + session) else { return [] }
        return (try? JSONDecoder().decode([LayoutNode].self, from: d)) ?? []
    }

    static func saveParked(_ layouts: [LayoutNode], session: String) {
        if layouts.isEmpty { UserDefaults.standard.removeObject(forKey: "parked." + session); return }
        if let d = try? JSONEncoder().encode(layouts) { UserDefaults.standard.set(d, forKey: "parked." + session) }
    }
}

extension MainWindowController {
    /// Removes the parked layout that holds `id` and returns it, or a new one-pane layout.
    func takeLayout(for id: String) -> LayoutNode {
        if let i = parked.firstIndex(where: { $0.contains(id) }) { return parked.remove(at: i) }
        return LayoutNode(pane: id)
    }

    /// Puts the layout that holds `id` on screen. The current layout is parked if it is a
    /// split; a lone pane needs no parking, it is its own sidebar row.
    func activateLayout(for id: String) {
        let next = takeLayout(for: id)
        if let cur = layoutRoot, cur.leaves.count > 1 { parked.append(cur) }
        layoutRoot = next
    }

    /// Drops gone panes from parked layouts, and any pane that is now on screen or floating.
    /// A parked layout left with one pane is no longer a group.
    func pruneParked(live: Set<String>) {
        let keep = live.subtracting(layoutRoot?.leaves ?? []).subtracting(floating.ids)
        parked = parked.compactMap { $0.pruned(keeping: keep) }.filter { $0.leaves.count > 1 }
    }

    /// Publishes every session's split groups for the sidebar.
    func publishGroups() {
        var all: [String: [[String]]] = [:]
        for s in model.sessions {
            let layouts: [LayoutNode] = s.id == ui.sessionID
                ? (layoutRoot.map { [$0] } ?? []) + parked
                : (LayoutNode.load(session: s.id).map { [$0] } ?? []) + LayoutNode.loadParked(session: s.id)
            let groups = layouts.map(\.leaves).filter { $0.count > 1 }
            if !groups.isEmpty { all[s.id] = groups }
        }
        if all != ui.paneGroups { ui.paneGroups = all }
    }
}
