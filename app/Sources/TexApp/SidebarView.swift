import SwiftUI
import UniformTypeIdentifiers

struct SidebarActions {
    var select: (String) -> Void
    var toggleSidebar: () -> Void
    var palette: () -> Void
    var newSession: () -> Void
    var filter: () -> Void
    var killPane: (String) -> Void
    /// Middle click on a row: closes the tab (every pane in it).
    var closeTab: ([Pane]) -> Void
    /// Drag a tab: (its pane ids, the tab it lands in front of or nil = the end,
    /// its session, the session it goes to).
    var moveTab: ([String], [String]?, String, String) -> Void
    var newPaneIn: (String) -> Void
    var renameSession: (Session) -> Void
    var renamePane: (Pane) -> Void
    var killSession: (Session) -> Void
}

struct SidebarView: View {
    let model: AppModel
    let ui: WindowState
    let actions: SidebarActions

    @FocusState private var filterFocused: Bool
    /// The tab being dragged, and where it would land.
    @State private var dragging: TabDrag?
    @State private var dropTarget: TabDropTarget?

    private var nav: NavState { NavState.of(ui) }

    var body: some View {
        let rows = SidebarFilter.apply(nav.filterText, to: model.sessions)
        VStack(spacing: 0) {
            toolbar
            if nav.filterVisible { filterField }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.loaded && model.sessions.isEmpty {
                        Text("No sessions yet")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.texFaint)
                            .padding(.leading, 18).padding(.top, 14)
                    } else if rows.isEmpty && !nav.filterText.isEmpty {
                        Text("No matches")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.texFaint)
                            .padding(.leading, 18).padding(.top, 14)
                    }
                    ForEach(rows, id: \.session.id) { row in
                        let s = row.session
                        let groups = ui.paneGroups[s.id] ?? []
                        // Drops are worked out over every tab of the session, so a filter
                        // never hides where a tab really lands.
                        let allTabs = PaneGroups.rows(s.panes, groups: groups).map { $0.panes.map(\.id) }
                        sessionHeader(s, first: s.id == rows.first?.session.id)
                            .onDrop(of: [.text], delegate: TabDropDelegate(
                                sessionID: s.id, tabOf: tabOf, tab: allTabs.first ?? [], next: allTabs.first, headerDrop: true,
                                dragging: $dragging, target: $dropTarget, move: actions.moveTab))
                        let badges = slotBadges(s)
                        ForEach(PaneGroups.rows(row.panes, groups: groups)) { r in
                            if let p = PaneGroups.representative(r, focused: ui.focusedPaneID) {
                                let ids = r.panes.map(\.id)
                                let next = allTabs.firstIndex(of: ids).flatMap { $0 + 1 < allTabs.count ? allTabs[$0 + 1] : nil }
                                PaneRow(model: model, pane: p, count: r.panes.count,
                                        selected: r.panes.contains { $0.id == ui.focusedPaneID },
                                        badge: badges[r.id])
                                    .overlay(alignment: dropTarget?.above == false ? .bottom : .top) {
                                        if dropTarget?.tab == ids { DropLine() }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { actions.select(p.id) }
                                    .onMiddleClick { actions.closeTab(r.panes) }
                                    .onDrag {
                                        dragging = TabDrag(sessionID: s.id, tab: ids)
                                        return NSItemProvider(object: p.id as NSString)
                                    }
                                    .onDrop(of: [.text], delegate: TabDropDelegate(
                                        sessionID: s.id, tabOf: tabOf, tab: ids, next: next, headerDrop: false,
                                        dragging: $dragging, target: $dropTarget, move: actions.moveTab))
                                    .contextMenu {
                                        Button("Show") { actions.select(p.id) }
                                        Button("Rename…") { actions.renamePane(p) }
                                        Button("New Tab in “\(s.name)”") { actions.newPaneIn(s.id) }
                                        Divider()
                                        Button(p.isRunning ? "Stop Pane" : "Remove Pane") { actions.killPane(p.id) }
                                    }
                            }
                        }
                    }
                }
                .padding(.bottom, 12)
            }
            footer
        }
        .frame(width: Theme.sidebarWidth)
        .background(Color.texWindow)
        .ignoresSafeArea()
    }

    /// ⌥⌘F. Hidden until used; Esc (handled in Navigation.swift) clears it and returns to the terminal.
    private var filterField: some View {
        HStack(spacing: 7) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 10.5))
                .foregroundStyle(Color.texMuted)
            TextField("", text: Bindable(nav).filterText,
                      prompt: Text("Filter sessions").foregroundStyle(Color.texFaint))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.texBright)
                .focused($filterFocused)
                .onSubmit {
                    // Return shows the first match.
                    if let p = SidebarFilter.apply(nav.filterText, to: model.sessions).first?.panes.first {
                        nav.filterText = ""
                        nav.filterVisible = false
                        actions.select(p.id)
                    }
                }
            if !nav.filterText.isEmpty {
                Button { nav.endFilter() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.texFaint)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.texPalette))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(filterFocused ? Color.texAccent.opacity(0.5) : Color.texBorder, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .onAppear { DispatchQueue.main.async { filterFocused = true } }
        .onChange(of: nav.filterFocusToken) { filterFocused = true }
        .onChange(of: filterFocused) {
            // Leaving an empty filter hides it again.
            if !filterFocused && nav.filterText.isEmpty { nav.filterVisible = false }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: 78)
            iconButton("sidebar.left", help: "Hide sidebar " + (ShortcutStore.shared.combo("toggle-sidebar")?.display ?? ""), action: actions.toggleSidebar)
            Spacer()
            iconButton("command", help: "Command palette " + (ShortcutStore.shared.combo("switch-session")?.display ?? ""), action: actions.palette)
            iconButton("plus", help: "New session ⌘N", action: actions.newSession)
                .padding(.trailing, 6)
        }
        .frame(height: 40)
    }

    private func iconButton(_ sym: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: sym)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(Color.texMuted)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// The tab (session id, pane ids in layout order) that holds pane `id`, over every
    /// session, as the sidebar shows it right now.
    private func tabOf(_ id: String) -> (String, [String])? {
        guard let s = model.sessions.first(where: { $0.panes.contains { $0.id == id } }) else { return nil }
        let row = PaneGroups.rows(s.panes, groups: ui.paneGroups[s.id] ?? []).first { $0.panes.contains { $0.id == id } }
        return row.map { (s.id, $0.panes.map(\.id)) }
    }

    /// ⌘ held: the ⌘1…⌘9 badge for each tab of the current session, by row id. Counted over
    /// all of the session's tabs, so a sidebar filter doesn't renumber them.
    private func slotBadges(_ s: Session) -> [String: String] {
        guard ui.commandHeld, s.id == ui.sessionID else { return [:] }
        let tabs = PaneGroups.rows(s.panes, groups: ui.paneGroups[s.id] ?? [])
        var out: [String: String] = [:]
        for (i, t) in tabs.enumerated() {
            if let b = CommandHoldTracker.badge(index: i, count: tabs.count) { out[t.id] = b }
        }
        return out
    }

    private func sessionHeader(_ s: Session, first: Bool) -> some View {
        let unread = UnreadStore.shared.isUnread(s.id)
        return HStack(spacing: 6) {
            Text(s.name)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(unread ? Color.texRow : Color.texMuted)
                .lineLimit(1)
            Spacer(minLength: 4)
            if unread {
                Circle().fill(Color.texAccent).frame(width: 6, height: 6)
                    .help("Marked as unread")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 16)
        .padding(.top, first ? 8 : 16)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, minHeight: 17, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            Button("New Tab") { actions.newPaneIn(s.id) }
            Button("Rename…") { actions.renameSession(s) }
            Button(unread ? "Mark as Read" : "Mark as Unread") { UnreadStore.shared.toggle(s.id) }
            Divider()
            Button("Stop Session…") { actions.killSession(s) }
        }
    }

    /// Rex-style bottom bar: filter at the left, new session at the right. Daemon status lives in Settings.
    private var footer: some View {
        let store = ShortcutStore.shared
        return HStack(spacing: 0) {
            iconButton("line.3.horizontal.decrease.circle",
                       help: "Filter Sessions " + (store.combo("sidebar-filter")?.display ?? ""),
                       action: actions.filter)
            Spacer()
            iconButton("rectangle.stack.badge.plus",
                       help: "New Session " + (store.combo("new-session")?.display ?? ""),
                       action: actions.newSession)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
    }
}

/// A tab being dragged in the sidebar.
struct TabDrag: Equatable {
    var sessionID: String
    var tab: [String]
}

/// Where a dragged tab would land: above or below the tab with these pane ids.
struct TabDropTarget: Equatable {
    var tab: [String]
    var above: Bool
}

/// The accent line between rows that shows where a dragged tab lands.
private struct DropLine: View {
    var body: some View {
        Capsule().fill(Color.texAccent)
            .frame(height: 2)
            .padding(.horizontal, 12)
            .allowsHitTesting(false)
    }
}

/// Drops on a tab row (upper half = in front of it, lower half = after it) or on a
/// session header (in front of its first tab). A tab dropped in another session moves
/// there (the daemon's `move_panes` with `session_id`).
///
/// SwiftUI tells nobody when a drag is cancelled, so `dragging` can be stale. It only
/// drives the hover feedback; the drop itself moves the tab that holds the dragged pane id,
/// looked up when it lands.
private struct TabDropDelegate: DropDelegate {
    /// The session this row or header belongs to: where the tab goes.
    let sessionID: String
    /// The tab (session, pane ids) that holds a pane, over every session.
    let tabOf: (String) -> (String, [String])?
    /// This row's tab (for a header: the session's first tab).
    let tab: [String]
    /// The tab after this row in the session, nil for the last.
    let next: [String]?
    let headerDrop: Bool
    @Binding var dragging: TabDrag?
    @Binding var target: TabDropTarget?
    let move: ([String], [String]?, String, String) -> Void

    /// PaneRow's height including its padding.
    private static let rowHeight: CGFloat = 30

    private func above(_ info: DropInfo) -> Bool { headerDrop || info.location.y < Self.rowHeight / 2 }

    func validateDrop(info: DropInfo) -> Bool { dragging != nil && !tab.isEmpty }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .forbidden) }
        let t = TabDropTarget(tab: tab, above: above(info))
        if target != t { target = t }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if target?.tab == tab { target = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let before = above(info) ? tab : next
        dragging = nil
        target = nil
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        let tabOf = tabOf, dst = sessionID, move = move
        _ = provider.loadObject(ofClass: NSString.self) { obj, _ in
            guard let id = obj as? String else { return }
            DispatchQueue.main.async {
                guard let t = tabOf(id), t.1 != before else { return }
                move(t.1, before, t.0, dst)
            }
        }
        return true
    }
}

struct PaneRow: View {
    let model: AppModel
    let pane: Pane
    /// Panes in this row: more than one for a split group.
    var count = 1
    let selected: Bool
    /// ⌘ held: the shortcut that selects this tab ("⌘1").
    var badge: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            icon
            Text(displayTitle)
                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.texBright : Color.texRow)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if count > 1 {
                HStack(spacing: 2) {
                    Image(systemName: "rectangle.split.2x1").font(.system(size: 9))
                    Text(verbatim: "\(count)").font(.system(size: 10.5))
                }
                .foregroundStyle(Color.texFaint)
                .help("\(count) panes in this split")
            }
            status
        }
        .padding(.leading, 7)
        .padding(.trailing, 12)
        .frame(height: 28)
        // Rex's selection: a pill with a hairline rim, not a filled box.
        .background {
            if selected {
                Capsule().fill(Color.texRowSelected.opacity(0.7))
                    .overlay(Capsule().strokeBorder(Color.texBorder, lineWidth: 1))
            }
        }
        // ⌘ held: the slot badge slides in from the right over the row's status, on a scrim
        // that fades out to the left so the title stays readable.
        .overlay(alignment: .trailing) {
            if let badge {
                let bg = selected ? Color.texRowSelected : Color.texWindow
                HStack(spacing: 0) {
                    LinearGradient(colors: [bg.opacity(0), bg], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 28)
                    SlotBadge(text: badge, onSelected: selected)
                        .padding(.leading, 2)
                        .padding(.trailing, 6)
                        .frame(maxHeight: .infinity)
                        .background(bg)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .clipShape(Capsule())
        .animation(.easeOut(duration: 0.18), value: badge)
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
    }

    private var displayTitle: String {
        pane.agentLabel
    }

    @ViewBuilder private var icon: some View {
        if let agent = pane.agent {
            AgentBadge(agent: agent)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Color(Theme.rowSelected))
                Text(">_").font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.texMuted)
            }
            .frame(width: 16, height: 16)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.04), lineWidth: 1))
        }
    }

    @ViewBuilder private var status: some View {
        let bells = NotificationSettings.shared.prefs.showActivityInSidebar ? model.unseenBells(pane) : 0
        if bells > 0 {
            Text(verbatim: "\(bells)")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.texAccent)
                .padding(.horizontal, 7).frame(height: 16)
                .background(Capsule().fill(Color.texAccent.opacity(0.2)))
        } else if !pane.isRunning {
            if (pane.exitCode ?? 0) == 0 {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark").font(.system(size: 8.5, weight: .semibold))
                    if let d = runtime { Text(d) }
                }
                .font(.system(size: 11)).foregroundStyle(Color.texGreen)
            } else {
                HStack(spacing: 3) {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .semibold))
                    Text(verbatim: "\(pane.exitCode ?? 1)")
                }
                .font(.system(size: 11)).foregroundStyle(Color.texRed)
            }
        } else if let port = pane.ports?.first {
            HStack(spacing: 4) {
                Text(verbatim: ":\(port)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.texMuted)
                Circle().fill(Color.texGreen).frame(width: 6, height: 6)
            }
        } else if recentlyActive {
            Circle().fill(Color.texAccent).frame(width: 6, height: 6)
        }
    }

    private var runtime: String? {
        guard let a = Fmt.date(pane.createdAt), let b = Fmt.date(pane.lastActivity) else { return nil }
        return Fmt.duration(b.timeIntervalSince(a))
    }

    /// Output in the last 10 s from a pane that isn't on screen and isn't a bare shell.
    private var recentlyActive: Bool {
        NotificationSettings.shared.prefs.showActivityInSidebar && !selected && pane.runsNonShell
            && model.recentlyActive(pane)
    }
}
