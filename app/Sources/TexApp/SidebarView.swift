import SwiftUI

struct SidebarActions {
    var select: (String) -> Void
    var toggleSidebar: () -> Void
    var palette: () -> Void
    var newSession: () -> Void
    var killPane: (String) -> Void
    var newPaneIn: (String) -> Void
    var renameSession: (Session) -> Void
    var killSession: (Session) -> Void
}

struct SidebarView: View {
    let model: AppModel
    let ui: WindowState
    let actions: SidebarActions

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if model.loaded && model.sessions.isEmpty {
                        Text("No sessions yet")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Color.texFaint)
                            .padding(.leading, 18).padding(.top, 14)
                    }
                    ForEach(model.sessions) { s in
                        sessionHeader(s)
                        ForEach(s.panes) { p in
                            PaneRow(model: model, pane: p, selected: p.id == ui.focusedPaneID)
                                .contentShape(Rectangle())
                                .onTapGesture { actions.select(p.id) }
                                .contextMenu {
                                    Button("Show") { actions.select(p.id) }
                                    Button("New Pane in “\(s.name)”") { actions.newPaneIn(s.id) }
                                    Divider()
                                    Button(p.isRunning ? "Stop Pane" : "Remove Pane") { actions.killPane(p.id) }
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

    private var toolbar: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: 78)
            iconButton("sidebar.left", help: "Hide sidebar ⌃⌘S", action: actions.toggleSidebar)
            Spacer()
            iconButton("command", help: "Command palette ⌘K", action: actions.palette)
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

    private func sessionHeader(_ s: Session) -> some View {
        Text(s.name)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.texMuted)
            .lineLimit(1)
            .padding(.leading, 18)
            .padding(.top, s.id == model.sessions.first?.id ? 8 : 16)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .contextMenu {
                Button("New Pane") { actions.newPaneIn(s.id) }
                Button("Rename…") { actions.renameSession(s) }
                Divider()
                Button("Stop Session…") { actions.killSession(s) }
            }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color(Theme.rowSelected)).frame(height: 1).padding(.horizontal, 14)
            HStack(spacing: 10) {
                Image(nsImage: Logo.mark)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 13, height: 20)
                    .padding(.leading, 2)
                    .opacity(model.state == .connected ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 1) {
                    Text("texd").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.texPrimary)
                    Text(statusLine).font(.system(size: 11)).foregroundStyle(Color.texMuted).lineLimit(1)
                        .fixedSize()
                }
                Spacer()
                Circle().fill(model.state == .connected ? Color.texGreen : Color.texAccent)
                    .frame(width: 7, height: 7)
                    .padding(.trailing, 4)
            }
            .padding(.horizontal, 12)
            .frame(height: 52)
        }
    }

    private var statusLine: String {
        switch model.state {
        case .connecting: return "starting…"
        case .reconnecting: return "reconnecting…"
        case .connected:
            let n = model.totalPanes
            var s = "running · \(n) pane\(n == 1 ? "" : "s")"
            let started = Fmt.date(model.status?.startedAt ?? model.hello?.startedAt)
            if let started {
                let up = model.now.timeIntervalSince(started)
                s += up < 60 ? " · just started" : " · up \(Fmt.duration(up))"
            }
            return s
        }
    }
}

struct PaneRow: View {
    let model: AppModel
    let pane: Pane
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
        pane.title.isEmpty ? pane.titleParts.name : pane.title
    }

    private var isClaude: Bool { pane.titleParts.name.lowercased().hasPrefix("claude") }

    private var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(isClaude ? Color.texAccent.opacity(0.18) : Color(Theme.rowSelected))
            if isClaude {
                Text("✳").font(.system(size: 10)).foregroundStyle(Color.texAccent)
            } else {
                Text(">_").font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.texMuted)
            }
        }
        .frame(width: 16, height: 16)
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.04), lineWidth: 1))
    }

    @ViewBuilder private var status: some View {
        let bells = model.unseenBells(pane)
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
        guard !selected, pane.runsNonShell, let t = Fmt.date(pane.lastActivity) else { return false }
        return model.now.timeIntervalSince(t) < 10
    }
}
