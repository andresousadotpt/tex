import SwiftUI
import Observation

enum PaletteAction: CaseIterable {
    case newPane, splitRight, splitDown, closePane, detach, toggleSidebar, openFolder, rename

    var label: String {
        switch self {
        case .newPane: return "New pane"
        case .splitRight: return "Split right"
        case .splitDown: return "Split down"
        case .closePane: return "Close pane"
        case .detach: return "Detach this window"
        case .toggleSidebar: return "Toggle sidebar"
        case .openFolder: return "Open folder…"
        case .rename: return "Rename session…"
        }
    }
    var shortcutID: String {
        switch self {
        case .newPane: return "new-pane"
        case .splitRight: return "split-right"
        case .splitDown: return "split-down"
        case .closePane: return "close-pane"
        case .detach: return "detach-window"
        case .toggleSidebar: return "toggle-sidebar"
        case .openFolder: return "open-folder"
        case .rename: return "rename-session"
        }
    }
    var shortcut: String { ShortcutStore.shared.combo(shortcutID)?.display ?? "" }
    var symbol: String {
        switch self {
        case .newPane: return "plus.rectangle"
        case .splitRight: return "rectangle.split.2x1"
        case .splitDown: return "rectangle.split.1x2"
        case .closePane: return "xmark"
        case .detach: return "arrow.down.to.line"
        case .toggleSidebar: return "sidebar.left"
        case .openFolder: return "folder"
        case .rename: return "pencil"
        }
    }
}

enum PaletteItem: Identifiable {
    case session(Session)
    case pane(Pane, Session)
    case newSession(String)
    case action(PaletteAction)

    var id: String {
        switch self {
        case .session(let s): return "s" + s.id
        case .pane(let p, _): return "p" + p.id
        case .newSession: return "new"
        case .action(let a): return "a\(a)"
        }
    }
}

@Observable
final class PaletteModel {
    var query = ""
    var selection = 0

    /// Subsequence fuzzy match; higher is better, nil = no match.
    static func score(_ q: String, _ text: String) -> Int? {
        let q = q.lowercased(), t = text.lowercased()
        if q.isEmpty { return 0 }
        if t.hasPrefix(q) { return 1000 - t.count }
        if t.contains(q) { return 800 - t.count }
        var score = 0, ti = t.startIndex, last: String.Index?
        for ch in q {
            guard let found = t[ti...].firstIndex(of: ch) else { return nil }
            score += (last.map { t.index(after: $0) == found } ?? false) ? 10 : 1
            last = found
            ti = t.index(after: found)
        }
        return score
    }

    func items(model: AppModel, ui: WindowState) -> [PaletteItem] {
        items(model: model, ui: ui, mode: NavState.of(ui).paletteMode)
    }

    /// ⌘P Go to Pane: panes only, grouped by session (the session of the best match first).
    static func paneItems(_ sessions: [Session], query: String) -> [PaletteItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var panes = sessions.flatMap { s in s.panes.map { ($0, s) } }
        if !q.isEmpty {
            panes = panes.compactMap { x in
                score(q, "\(x.0.title.isEmpty ? x.0.titleParts.name : x.0.title) \(x.1.name)").map { (x, $0) }
            }
            .sorted { $0.1 > $1.1 }.map(\.0)
        }
        var order: [String] = [], groups: [String: [PaletteItem]] = [:]
        for (p, s) in panes {
            if groups[s.id] == nil { order.append(s.id) }
            groups[s.id, default: []].append(.pane(p, s))
        }
        return order.flatMap { groups[$0] ?? [] }
    }

    func items(model: AppModel, ui: WindowState, mode: PaletteMode) -> [PaletteItem] {
        if mode == .panes { return Self.paneItems(model.sessions, query: query) }
        let q = query.trimmingCharacters(in: .whitespaces)
        func ranked<T>(_ xs: [T], _ key: (T) -> String) -> [T] {
            if q.isEmpty { return xs }
            return xs.compactMap { x in Self.score(q, key(x)).map { (x, $0) } }
                .sorted { $0.1 > $1.1 }.map(\.0)
        }
        var out: [PaletteItem] = []
        out += ranked(model.sessions) { $0.name }.map { .session($0) }
        let panes = model.sessions.flatMap { s in s.panes.map { ($0, s) } }
        out += ranked(panes) { "\($0.0.title) \($0.1.name)" }.map { .pane($0.0, $0.1) }
        if !q.isEmpty { out.append(.newSession(q)) }
        if q.isEmpty { out.append(.newSession("")) }
        var acts = ranked(PaletteAction.allCases) { $0.label }
        if !q.isEmpty && acts.count < 2 {
            // Keep the most common actions reachable while searching.
            acts += [.splitRight, .detach].filter { !acts.contains($0) }
        }
        out += acts.map { .action($0) }
        return out
    }
}

struct PaletteView: View {
    let model: AppModel
    let ui: WindowState
    @Bindable var pm: PaletteModel
    let perform: (PaletteItem, Bool) -> Void
    let dismiss: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let items = pm.items(model: model, ui: ui)
        ZStack(alignment: .top) {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Color.texMuted)
                    TextField("", text: $pm.query, prompt: Text(paneMode ? "Go to pane" : "Search sessions, panes, actions").foregroundStyle(Color.texFaint))
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.texBright)
                        .focused($fieldFocused)
                        .onChange(of: pm.query) { pm.selection = 0 }
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
                Rectangle().fill(Color.texBorder).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(sections(items).enumerated()), id: \.offset) { _, sec in
                                Text(sec.title)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.texMuted)
                                    .padding(.leading, 18).padding(.top, 12).padding(.bottom, 4)
                                ForEach(sec.rows, id: \.1.id) { idx, item in
                                    row(item, selected: idx == pm.selection)
                                        .id(idx)
                                        .contentShape(Rectangle())
                                        .onTapGesture { perform(item, false) }
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .frame(maxHeight: 380)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: pm.selection) { proxy.scrollTo(pm.selection) }
                }
                Rectangle().fill(Color.texBorder).frame(height: 1)
                HStack(spacing: 16) {
                    hint("↑↓", "navigate"); hint("↵", "attach"); hint("⌘⌫", "kill")
                    Spacer()
                    Text(verbatim: "\(items.count) result\(items.count == 1 ? "" : "s")")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Color.texMuted)
                .padding(.horizontal, 18)
                .frame(height: 38)
            }
            .frame(width: 560)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.texPalette))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.07), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
            .padding(.top, 110)
        }
        .onAppear {
            // ⌘P asks for pane mode just before opening; ⌘K / ⇧⌘P always get the full palette.
            let n = NavState.of(ui)
            if !n.paletteModeRequested { n.paletteMode = .all }
            n.paletteModeRequested = false
            DispatchQueue.main.async { fieldFocused = true }
        }
    }

    private var paneMode: Bool { NavState.of(ui).paletteMode == .panes }

    private func hint(_ k: String, _ label: String) -> some View {
        HStack(spacing: 4) { Text(k); Text(label) }
    }

    private struct Section { var title: String; var rows: [(Int, PaletteItem)] }

    private func sections(_ items: [PaletteItem]) -> [Section] {
        if paneMode {
            // A tree: one section per session, in item order (indices stay contiguous).
            var out: [Section] = []
            for (i, it) in items.enumerated() {
                guard case .pane(_, let s) = it else { continue }
                if out.last?.title == s.name, case .pane(_, let prev)? = out.last?.rows.last?.1, prev.id == s.id {
                    out[out.count - 1].rows.append((i, it))
                } else {
                    out.append(Section(title: s.name, rows: [(i, it)]))
                }
            }
            return out
        }
        var s: [Section] = [], p: [Section] = [], a: [Section] = []
        var ss: [(Int, PaletteItem)] = [], ps: [(Int, PaletteItem)] = [], acts: [(Int, PaletteItem)] = []
        for (i, it) in items.enumerated() {
            switch it {
            case .session: ss.append((i, it))
            case .pane: ps.append((i, it))
            default: acts.append((i, it))
            }
        }
        if !ss.isEmpty { s.append(Section(title: "Sessions", rows: ss)) }
        if !ps.isEmpty { p.append(Section(title: "Panes", rows: ps)) }
        if !acts.isEmpty { a.append(Section(title: "Actions", rows: acts)) }
        return s + p + a
    }

    @ViewBuilder private func row(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            leading(item).frame(width: 14)
            HStack(spacing: 0) {
                Text(label(item))
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.texBright : Color.texRow)
                if let c = context(item) {
                    Text("  —  " + c).font(.system(size: 13)).foregroundStyle(Color.texMuted)
                }
            }
            .lineLimit(1)
            Spacer()
            Text(trailing(item, selected: selected))
                .font(.system(size: 11.5))
                .foregroundStyle(selected ? Color.texRow : Color.texMuted)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.texPaletteSelected : .clear))
        .padding(.horizontal, 6)
    }

    @ViewBuilder private func leading(_ item: PaletteItem) -> some View {
        switch item {
        case .session(let s):
            Circle().fill(s.panes.contains(where: \.isRunning) ? Color.texGreen : Color.texFaint).frame(width: 6, height: 6)
        case .pane:
            Text(">_").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(Color.texMuted)
        case .newSession:
            Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(Color.texMuted)
        case .action(let a):
            Image(systemName: a.symbol).font(.system(size: 11)).foregroundStyle(Color.texMuted)
        }
    }

    private func label(_ item: PaletteItem) -> String {
        switch item {
        case .session(let s): return s.name
        case .pane(let p, _): return p.title.isEmpty ? p.titleParts.name : p.title
        case .newSession(let q): return q.isEmpty ? "New session" : "New session “\(q)”"
        case .action(let a): return a.label
        }
    }

    private func context(_ item: PaletteItem) -> String? {
        switch item {
        case .session(let s):
            var c = "\(s.panes.count) pane\(s.panes.count == 1 ? "" : "s") · "
            if s.id == ui.sessionID { c += "this window" }
            else if s.clients > 0 { c += "attached" }
            else {
                c += "detached"
                if let d = Fmt.date(s.createdAt) { c += " " + Fmt.coarse(model.now.timeIntervalSince(d)) }
            }
            return c
        case .pane(let p, let s):
            var c = paneMode ? Fmt.tildePath(p.cwd) : s.name
            if let port = p.ports?.first { c += " · :\(port)" }
            if !p.isRunning { c += " · exited \(p.exitCode ?? 0)" }
            return c
        default: return nil
        }
    }

    private func trailing(_ item: PaletteItem, selected: Bool) -> String {
        switch item {
        case .session, .pane: return selected ? "Attach ↵" : ""
        case .newSession: return "⌘↵"
        case .action(let a): return a.shortcut
        }
    }
}
