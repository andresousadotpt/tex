import SwiftUI

struct SidebarActions {
    var select: (String) -> Void
    var toggleSidebar: () -> Void
    var palette: () -> Void
    var newSession: () -> Void
    var filter: () -> Void
    var killPane: (String) -> Void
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
                        sessionHeader(s, first: s.id == rows.first?.session.id)
                        ForEach(PaneGroups.rows(row.panes, groups: ui.paneGroups[s.id] ?? [])) { r in
                            if let p = PaneGroups.representative(r, focused: ui.focusedPaneID) {
                                PaneRow(model: model, pane: p, count: r.panes.count,
                                        selected: r.panes.contains { $0.id == ui.focusedPaneID })
                                    .contentShape(Rectangle())
                                    .onTapGesture { actions.select(p.id) }
                                    .contextMenu {
                                        Button("Show") { actions.select(p.id) }
                                        Button("Rename…") { actions.renamePane(p) }
                                        Button("New Pane in “\(s.name)”") { actions.newPaneIn(s.id) }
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

    private func sessionHeader(_ s: Session, first: Bool) -> some View {
        let unread = UnreadStore.shared.isUnread(s.id)
        let badge = ui.commandHeld
            ? model.sessions.firstIndex(where: { $0.id == s.id }).flatMap {
                CommandHoldTracker.badge(index: $0, count: model.sessions.count) }
            : nil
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
        // ⌘ held: the slot badge slides in over the row from the right, on a scrim that
        // fades out to the left so the session name stays readable.
        .overlay(alignment: .trailing) {
            if let badge {
                HStack(spacing: 0) {
                    LinearGradient(colors: [Color.texWindow.opacity(0), Color.texWindow],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 36)
                    SlotBadge(text: badge)
                        .padding(.leading, 2)
                        .padding(.trailing, 16)
                        .frame(maxHeight: .infinity)
                        .background(Color.texWindow)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .clipped()
        .animation(.easeOut(duration: 0.18), value: badge)
        .padding(.top, first ? 8 : 16)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, minHeight: 17, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu {
            Button("New Pane") { actions.newPaneIn(s.id) }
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

struct PaneRow: View {
    let model: AppModel
    let pane: Pane
    /// Panes in this row: more than one for a split group.
    var count = 1
    let selected: Bool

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
        .padding(.trailing, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.texRowSelected : Color.clear))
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
        guard NotificationSettings.shared.prefs.showActivityInSidebar,
              !selected, pane.runsNonShell, let t = Fmt.date(pane.lastActivity) else { return false }
        return model.now.timeIntervalSince(t) < 10
    }
}
