import SwiftUI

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
    @State private var drag: TabDrag?
    @State private var preview: TabPreview?
    /// Item frames in the list, read when a drag starts. Not observed: they change on
    /// every layout and nothing draws from them.
    @State private var frames = FrameStore()

    private var nav: NavState { NavState.of(ui) }

    var body: some View {
        let rows = SidebarFilter.apply(nav.filterText, to: model.sessions)
        let shown = arranged(rows.map { ($0.session, PaneGroups.rows($0.panes, groups: ui.paneGroups[$0.session.id] ?? [])) })
        let items = sidebarItems(shown)
        VStack(spacing: 0) {
            toolbar
            if nav.filterVisible { filterField }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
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
                    ForEach(items) { item in
                        Group {
                            switch item {
                            case let .header(sess, first):
                                sessionHeader(sess, first: first)
                            case let .tab(sess, r, badge):
                                tabRow(sess, r, badge: badge, items: items)
                            }
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.listSpace)) } action: {
                            frames.rects[item.id] = $0
                        }
                    }
                }
                .coordinateSpace(name: Self.listSpace)
                .overlay(alignment: .topLeading) { liftedRow(shown) }
                .padding(.bottom, 12)
            }
            footer
        }
        .frame(width: Theme.sidebarWidth)
        .background(Color.texWindow)
        .ignoresSafeArea()
        // The daemon's new order arrived: the list now shows it on its own.
        .onChange(of: model.sessions.flatMap { [$0.id] + $0.panes.map(\.id) }) {
            if drag?.settling ?? true { preview = nil }
        }
    }

    private func tabRow(_ s: Session, _ r: PaneGroups.Row, badge: String?, items: [SidebarItem]) -> some View {
        let ids = r.panes.map(\.id)
        let p = PaneGroups.representative(r, focused: ui.focusedPaneID) ?? r.panes[0]
        return PaneRow(model: model, pane: p, count: r.panes.count,
                       selected: r.panes.contains { $0.id == ui.focusedPaneID },
                       badge: badge, hoverable: drag == nil, close: { actions.closeTab(r.panes) })
            // The dragged tab leaves a gap where it would land; the lifted copy is drawn over
            // the list. Not quite 0: a fully transparent view stops getting its own drag.
            .opacity(drag?.tab == ids ? 0.001 : 1)
            .contentShape(Rectangle())
            .onTapGesture { actions.select(p.id) }
            .onMiddleClick { actions.closeTab(r.panes) }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.listSpace))
                .onChanged { dragMoved(s.id, ids, $0, items: items) }
                .onEnded { _ in dragEnded() })
            .contextMenu {
                Button("Show") { actions.select(p.id) }
                Button("Rename…") { actions.renamePane(p) }
                Button("New Tab in “\(s.name)”") { actions.newPaneIn(s.id) }
                Divider()
                Button(p.isRunning ? "Stop Pane" : "Remove Pane") { actions.killPane(p.id) }
            }
    }

    /// Headers and tab rows, in the order the sidebar shows them.
    private func sidebarItems(_ shown: [(Session, [PaneGroups.Row])]) -> [SidebarItem] {
        var out: [SidebarItem] = []
        for (i, (s, tabs)) in shown.enumerated() {
            out.append(.header(s, first: i == 0))
            let badges = slotBadges(s)
            out += tabs.map { .tab(s, $0, badge: badges[$0.id]) }
        }
        return out
    }

    // MARK: Dragging tabs
    //
    // Like Rex's `SidebarView+TabDrag`: no system drag session. The row lifts off and follows
    // the pointer exactly, its place in the list becomes a gap, and the other rows spring out
    // of the way as the gap moves to the slot nearest the lifted row. On release the row
    // settles into the gap right away and the new order shows at once; the daemon's
    // `move_panes` catches up behind it.

    private static let listSpace = "sidebarList"
    private static let spring = Animation.spring(response: 0.26, dampingFraction: 0.86)

    /// `lists` (tabs per session) with the dragged tab moved to the preview slot.
    private func arranged(_ lists: [(Session, [PaneGroups.Row])]) -> [(Session, [PaneGroups.Row])] {
        guard let p = preview else { return lists }
        var moved: PaneGroups.Row?
        var out = lists.map { s, tabs in
            (s, tabs.filter { r in
                guard r.panes.map(\.id) == p.tab else { return true }
                moved = r
                return false
            })
        }
        guard let moved, let i = out.firstIndex(where: { $0.0.id == p.session }) else { return lists }
        let at = p.before.flatMap { b in out[i].1.firstIndex { $0.panes.map(\.id) == b } } ?? out[i].1.count
        out[i].1.insert(moved, at: at)
        return out
    }

    /// Every tab of session `id` (pane ids), in the daemon's order, ignoring the filter.
    private func tabsOf(_ id: String) -> [[String]] {
        guard let s = model.session(id) else { return [] }
        return PaneGroups.rows(s.panes, groups: ui.paneGroups[s.id] ?? []).map { $0.panes.map(\.id) }
    }

    private func dragMoved(_ sid: String, _ ids: [String], _ v: DragGesture.Value, items: [SidebarItem]) {
        if drag == nil {
            // Measure the list as it is now; slots stay fixed for the whole drag.
            let layout: [SidebarDragLayout.Item] = items.compactMap { it in
                guard let f = frames.rects[it.id] else { return nil }
                switch it {
                case let .header(s, _): return .init(session: s.id, tab: nil, minY: f.minY, height: f.height)
                case let .tab(s, r, _): return .init(session: s.id, tab: r.panes.map(\.id), minY: f.minY, height: f.height)
                }
            }
            guard let f = frames.rects["tab:" + (ids.first ?? "")], layout.count == items.count else { return }
            let bottom = (layout.last.map { $0.minY + $0.height } ?? f.maxY) - f.height
            drag = TabDrag(sessionID: sid, tab: ids, height: f.height, grab: v.startLocation.y - f.minY,
                           top: f.minY, minTop: layout.first?.minY ?? 0, maxTop: bottom,
                           slots: SidebarDragLayout.slots(layout, dragged: ids))
        }
        guard var d = drag, !d.settling else { return }
        d.top = min(max(v.location.y - d.grab, d.minTop), d.maxTop)
        drag = d
        guard let slot = SidebarDragLayout.nearest(d.slots, top: d.top) else { return }
        let p = TabPreview(tab: d.tab, session: slot.session, before: slot.before)
        guard preview != p else { return }
        if preview != nil {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        withAnimation(Self.spring) { preview = p }
    }

    private func dragEnded() {
        guard var d = drag, !d.settling else { return }
        let p = preview
        let slot = d.slots.first { $0.session == p?.session && $0.before == p?.before }
        d.settling = true
        drag = d
        if let p {
            let all = tabsOf(d.sessionID)
            let next = all.firstIndex(of: d.tab).flatMap { $0 + 1 < all.count ? all[$0 + 1] : nil }
            if p.session != d.sessionID || p.before != next {
                actions.moveTab(d.tab, p.before, d.sessionID, p.session)
            }
        }
        withAnimation(Self.spring) { drag?.top = slot?.y ?? d.top } completion: {
            drag = nil
            // The daemon's order normally arrives first and clears this (see onChange).
            // If the move was refused, the tab goes back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if drag == nil, preview == p { withAnimation(Self.spring) { preview = nil } }
            }
        }
    }

    /// The copy of the dragged row that follows the pointer.
    @ViewBuilder private func liftedRow(_ shown: [(Session, [PaneGroups.Row])]) -> some View {
        if let d = drag, let r = shown.lazy.flatMap(\.1).first(where: { $0.panes.map(\.id) == d.tab }),
           let p = PaneGroups.representative(r, focused: ui.focusedPaneID) ?? r.panes.first {
            PaneRow(model: model, pane: p, count: r.panes.count,
                    selected: r.panes.contains { $0.id == ui.focusedPaneID }, hoverable: false, lifted: !d.settling)
                .frame(maxWidth: .infinity)
                .frame(height: d.height)
                .shadow(color: .black.opacity(d.settling ? 0 : 0.3), radius: 8, y: 3)
                .offset(y: d.top)
                .allowsHitTesting(false)
        }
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

/// A tab being dragged in the sidebar, in the list's coordinates.
struct TabDrag {
    var sessionID: String
    var tab: [String]
    var height: CGFloat
    /// Pointer y minus the row's top when the drag started.
    var grab: CGFloat
    /// Where the lifted row's top is now, kept inside the list.
    var top: CGFloat
    var minTop: CGFloat
    var maxTop: CGFloat
    var slots: [SidebarDragLayout.Slot]
    /// Released: the row is easing into its slot.
    var settling = false
}

final class FrameStore {
    var rects: [String: CGRect] = [:]
}

/// Where a dragged tab would land: in session `session`, in front of the tab `before`
/// (nil = at the end).
struct TabPreview: Equatable {
    var tab: [String]
    var session: String
    var before: [String]?
}

private enum SidebarItem: Identifiable {
    case header(Session, first: Bool)
    case tab(Session, PaneGroups.Row, badge: String?)

    var id: String {
        switch self {
        case let .header(s, _): "session:" + s.id
        case let .tab(_, r, _): "tab:" + r.id
        }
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
    /// Off while a tab is dragged: rows slide under the pointer then.
    var hoverable = true
    /// The copy that follows the pointer while the tab is dragged.
    var lifted = false
    /// The ✕ shown on hover: closes the tab, like a middle click.
    var close: (() -> Void)? = nil

    @State private var hovering = false

    private var lit: Bool { hovering && hoverable && !selected }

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
            if hovering, hoverable, badge == nil, let close {
                CloseButton(action: close)
            } else {
                status
            }
        }
        .padding(.leading, 7)
        .padding(.trailing, 12)
        .frame(height: 28)
        // Rex's selection: a pill with a hairline rim, not a filled box.
        .background {
            if lifted {
                Capsule().fill(Color.texRowSelected)
                    .overlay(Capsule().strokeBorder(Color.texBorder, lineWidth: 1))
            } else if selected {
                Capsule().fill(Color.texRowSelected.opacity(0.7))
                    .overlay(Capsule().strokeBorder(Color.texBorder, lineWidth: 1))
            } else if lit {
                // Hover: the same fill without the rim, so the selected row still stands out.
                Capsule().fill(Color.texRowSelected.opacity(0.45))
            }
        }
        // ⌘ held: the slot badge slides in from the right over the row's status, on a scrim
        // that fades out to the left so the title stays readable.
        .overlay(alignment: .trailing) {
            if let badge {
                let bg = selected || lit ? Color.texRowSelected : Color.texWindow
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
        .animation(.easeOut(duration: 0.12), value: lit)
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
        .onHover { hovering = $0 }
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

/// The ✕ on a hovered tab row. Brightens under the pointer.
private struct CloseButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(hovering ? Color.texBright : Color.texMuted)
                .frame(width: 18, height: 18)
                .background(Circle().fill(hovering ? Color.texBorder : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Close Tab")
    }
}
