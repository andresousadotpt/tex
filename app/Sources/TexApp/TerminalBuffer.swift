import AppKit

/// A run of graphemes that share a style and cell width, already split into graphemes.
struct CellRun {
    var graphemes: [String]
    var text: String
    var style: Int
    var width: Int
    var isASCII: Bool
    var isBlank: Bool
    /// OSC 8 hyperlink target.
    var link: String? = nil
    var cells: Int { graphemes.count * width }
}

struct ResolvedStyle {
    var fg: CGColor?
    var bg: CGColor?
    var bold = false
    var dim = false
    var italic = false
    var underline = 0
    var strike = false
    static let plain = ResolvedStyle()
}

/// Client-side copy of one pane's visible screen, built from `screen` events.
final class TerminalBuffer {
    var cols = 80
    var rows = 24
    var lines: [[CellRun]] = Array(repeating: [], count: 24)
    var fg: CGColor = ColorCache.cg("#C9CCD4")!
    var bg: CGColor = ColorCache.cg("#0D0E11")!
    var cursorColor: CGColor = ColorCache.cg("#FF7A1F")!
    var cursor = CursorInfo()
    var scrollOffset = 0
    var scrollTotal = 0
    var hasContent = false
    /// The pane's find state while find is active on it.
    var find: FindInfo?

    /// Applies an event; returns the set of rows that changed, or nil for "everything".
    func apply(_ ev: ScreenEvent, styles: [Int: ResolvedStyle]) -> IndexSet? {
        var all = ev.full || !hasContent
        if ev.cols > 0, ev.rows > 0, ev.cols != cols || ev.rows != rows {
            cols = ev.cols; rows = ev.rows
            all = true
            history.removeAll() // reflowed: absolute rows no longer line up
        }
        if let c = ev.colors {
            if let v = ColorCache.cg(c.fg), v != fg { fg = v; all = true }
            if let v = ColorCache.cg(c.bg), v != bg { bg = v; all = true }
            if let v = ColorCache.cg(c.cursor) { cursorColor = v }
        }
        if all { lines = Array(repeating: [], count: rows) }
        if lines.count != rows { lines = Array(repeating: [], count: rows); all = true }
        var dirty = IndexSet()
        for l in ev.lines where l.y >= 0 && l.y < rows {
            lines[l.y] = l.runs.map { r in
                let g = r.t.map(String.init)
                return CellRun(graphemes: g, text: r.t, style: r.s, width: r.w,
                               isASCII: r.t.utf8.allSatisfy { $0 < 0x80 },
                               isBlank: r.t.allSatisfy { $0 == " " } && styles[r.s]?.bg == nil
                                   && (styles[r.s]?.underline ?? 0) == 0 && !(styles[r.s]?.strike ?? false),
                               link: r.l)
            }
            dirty.insert(l.y)
        }
        if let c = ev.cursor {
            if c.y != cursor.y { dirty.insert(cursor.y) }
            dirty.insert(c.y)
            cursor = c
        }
        if let sb = ev.scrollback {
            scrollOffset = sb.offset ?? 0
            scrollTotal = sb.total ?? 0
        }
        if ev.find != find {
            for seg in (find?.matches ?? []) + (ev.find?.matches ?? []) { dirty.insert(seg.y) }
            find = ev.find
        }
        hasContent = true
        if recordsHistory { recordViewport() }
        return all ? nil : dirty
    }

    // MARK: row history (copy mode)

    /// Text of rows seen while recording, by absolute row (`topRow + y`), so a copy-mode
    /// selection can span more than the viewport. Only kept while `recordsHistory` is on.
    private(set) var history: [Int: [String]] = [:]
    static let historyLimit = 50_000
    var recordsHistory = false {
        didSet {
            guard recordsHistory != oldValue else { return }
            history.removeAll()
            if recordsHistory && hasContent { recordViewport() }
        }
    }

    /// Absolute index of viewport row 0 (0 = oldest scrollback line).
    var topRow: Int { max(0, scrollTotal - scrollOffset) }
    /// Scrollback plus screen rows.
    var rowCount: Int { scrollTotal + rows }

    /// One string per cell of viewport row `y`; "" marks the second cell of a wide grapheme.
    func cells(_ y: Int) -> [String] {
        guard y >= 0, y < lines.count else { return [] }
        var out: [String] = []
        for run in lines[y] {
            for g in run.graphemes {
                out.append(g)
                if run.width > 1 { out.append(contentsOf: repeatElement("", count: run.width - 1)) }
            }
        }
        return out
    }

    /// The OSC 8 hyperlink of each cell of viewport row `y`, lined up with `cells(y)`.
    func cellLinks(_ y: Int) -> [String?] {
        guard y >= 0, y < lines.count else { return [] }
        var out: [String?] = []
        for run in lines[y] { out.append(contentsOf: repeatElement(run.link, count: run.cells)) }
        return out
    }

    func recordViewport() {
        let top = topRow
        for y in 0..<min(rows, lines.count) { history[top + y] = cells(y) }
        if history.count > Self.historyLimit {
            // Drop the rows farthest from the viewport.
            let keep = Set(history.keys.sorted { abs($0 - top) < abs($1 - top) }.prefix(Self.historyLimit * 3 / 4))
            history = history.filter { keep.contains($0.key) }
        }
    }

    /// Plain text of one row, wide cells padded so columns line up.
    func rowText(_ y: Int, from c0: Int = 0, to c1: Int = .max) -> String {
        guard y >= 0, y < lines.count else { return "" }
        var out = ""
        var col = 0
        for run in lines[y] {
            for g in run.graphemes {
                if col >= c0 && col < c1 { out += g }
                col += run.width
            }
        }
        return out
    }

    /// The grapheme and style at a cell, if any.
    func cell(_ x: Int, _ y: Int) -> (String, Int, Int)? {
        guard y >= 0, y < lines.count else { return nil }
        var col = 0
        for run in lines[y] {
            for g in run.graphemes {
                if x >= col && x < col + run.width { return (g, run.style, run.width) }
                col += run.width
            }
        }
        return nil
    }
}


extension TerminalBuffer: CopyTextSource {
    var pageRows: Int { rows }
    func rowCells(_ row: Int) -> [String]? {
        let y = row - topRow
        if y >= 0, y < rows, hasContent { return cells(y) }
        return history[row]
    }
}
