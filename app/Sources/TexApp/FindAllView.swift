import SwiftUI
import Observation

/// One selectable result line of Find in All Sessions.
struct FindAllHit: Identifiable, Hashable {
    var paneID: String
    var sessionID: String
    var line: FindResults.Line
    var id: String { "\(paneID)#\(line.index)" }
}

/// State of the ⇧⌘F panel. Queries are debounced and answered by the daemon (`find_all`).
@Observable
final class FindAllModel {
    var query = ""
    var selection = 0
    var results: [FindResults.PaneMatch] = []
    var searching = false
    private var pendingWork: DispatchWorkItem?
    private var generation = 0

    var hits: [FindAllHit] {
        results.flatMap { r in r.lines.map { FindAllHit(paneID: r.paneID, sessionID: r.sessionID, line: $0) } }
    }

    func search(model: AppModel) {
        pendingWork?.cancel()
        generation += 1
        let gen = generation, q = query
        guard !q.isEmpty else { results = []; searching = false; return }
        searching = true
        let w = DispatchWorkItem { [weak self] in
            model.findAll(q) { r in
                guard let self, gen == self.generation else { return }
                self.results = r?.results ?? []
                self.selection = min(self.selection, max(0, self.hits.count - 1))
                self.searching = false
            }
        }
        pendingWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: w)
    }
}

struct FindAllView: View {
    let model: AppModel
    @Bindable var fm: FindAllModel
    let open: (FindAllHit) -> Void
    let dismiss: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let hits = fm.hits
        ZStack(alignment: .top) {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "text.magnifyingglass").font(.system(size: 12)).foregroundStyle(Color.texMuted)
                    TextField("", text: $fm.query, prompt: Text("Find in all sessions").foregroundStyle(Color.texFaint))
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.texBright)
                        .focused($fieldFocused)
                        .onChange(of: fm.query) { fm.selection = 0; fm.search(model: model) }
                    if fm.searching { ProgressView().controlSize(.small) }
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
                Rectangle().fill(Color.texBorder).frame(height: 1)
                if !fm.query.isEmpty && !fm.searching && hits.isEmpty {
                    Text("No matches in any session")
                        .font(.system(size: 13)).foregroundStyle(Color.texMuted)
                        .frame(maxWidth: .infinity).padding(.vertical, 22)
                } else if !hits.isEmpty {
                    resultsList(hits)
                }
                Rectangle().fill(Color.texBorder).frame(height: 1)
                HStack(spacing: 16) {
                    hint("↑↓", "navigate"); hint("↵", "open"); hint("⎋", "close")
                    Spacer()
                    Text(verbatim: summary)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Color.texMuted)
                .padding(.horizontal, 18)
                .frame(height: 38)
            }
            .frame(width: 640)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.texPalette))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.07), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 12)
            .padding(.top, 110)
        }
        .onAppear { DispatchQueue.main.async { fieldFocused = true } }
    }

    private var summary: String {
        let total = fm.results.reduce(0) { $0 + $1.total }
        guard total > 0 else { return "" }
        let panes = fm.results.count
        return "\(total) match\(total == 1 ? "" : "es") in \(panes) pane\(panes == 1 ? "" : "s")"
    }

    private func resultsList(_ hits: [FindAllHit]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(fm.results, id: \.paneID) { r in
                        header(r)
                        ForEach(r.lines, id: \.index) { line in
                            let hit = FindAllHit(paneID: r.paneID, sessionID: r.sessionID, line: line)
                            let idx = hits.firstIndex(of: hit) ?? -1
                            row(line, selected: idx == fm.selection)
                                .id(idx)
                                .contentShape(Rectangle())
                                .onTapGesture { open(hit) }
                        }
                        if r.total > r.lines.count {
                            Text(verbatim: "\(r.total - r.lines.count) more in this pane")
                                .font(.system(size: 11)).foregroundStyle(Color.texFaint)
                                .padding(.leading, 40).padding(.vertical, 3)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: fm.selection) { proxy.scrollTo(fm.selection) }
        }
    }

    private func header(_ r: FindResults.PaneMatch) -> some View {
        let s = model.session(r.sessionID), p = model.pane(r.paneID)
        let title = p.map { $0.title.isEmpty ? $0.titleParts.name : $0.title } ?? r.paneID
        return HStack(spacing: 6) {
            Text(s?.name ?? "").foregroundStyle(Color.texRow)
            Text("›").foregroundStyle(Color.texFaint)
            Text(title).foregroundStyle(Color.texMuted).lineLimit(1)
            Spacer()
            Text(verbatim: "\(r.total)").foregroundStyle(Color.texFaint)
        }
        .font(.system(size: 11.5, weight: .semibold))
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 4)
    }

    private func row(_ line: FindResults.Line, selected: Bool) -> some View {
        HStack(spacing: 0) {
            highlighted(line)
                .font(.system(size: 12.5, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if selected { Text("Open ↵").font(.system(size: 11.5)).foregroundStyle(Color.texRow) }
        }
        .padding(.leading, 28).padding(.trailing, 12)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.texPaletteSelected : .clear))
        .padding(.horizontal, 6)
    }

    /// The line with the match in yellow. `x`/`w` are cells; for the text we treat one
    /// character as one cell, which holds for the usual ASCII output.
    private func highlighted(_ line: FindResults.Line) -> Text {
        let chars = Array(line.text)
        let x = min(max(0, line.x), chars.count), e = min(chars.count, x + max(0, line.w))
        // Start a little before the match so it stays visible on long lines.
        let lead = max(0, x - 40)
        let before = (lead > 0 ? "…" : "") + String(chars[lead..<x]).trimmingLeadingSpaces
        return Text(before).foregroundColor(Color.texMuted)
            + Text(String(chars[x..<e])).foregroundColor(Color.texFindSelected).bold()
            + Text(String(chars[e...])).foregroundColor(Color.texMuted)
    }

    private func hint(_ k: String, _ label: String) -> some View {
        HStack(spacing: 4) { Text(k); Text(label) }
    }
}

private extension String {
    var trimmingLeadingSpaces: String { String(drop(while: { $0 == " " })) }
}
