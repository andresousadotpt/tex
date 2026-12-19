import AppKit

/// A run of graphemes that share a style and cell width, already split into graphemes.
struct CellRun {
    var graphemes: [String]
    var text: String
    var style: Int
    var width: Int
    var isASCII: Bool
    var isBlank: Bool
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

    /// Applies an event; returns the set of rows that changed, or nil for "everything".
    func apply(_ ev: ScreenEvent, styles: [Int: ResolvedStyle]) -> IndexSet? {
        var all = ev.full || !hasContent
        if ev.cols > 0, ev.rows > 0, ev.cols != cols || ev.rows != rows {
            cols = ev.cols; rows = ev.rows
            all = true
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
                                   && (styles[r.s]?.underline ?? 0) == 0 && !(styles[r.s]?.strike ?? false))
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
        hasContent = true
        return all ? nil : dirty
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
