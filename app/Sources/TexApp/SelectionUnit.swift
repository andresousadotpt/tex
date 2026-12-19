/// Mouse selection by character, word (double-click) or line (triple-click).
/// Dragging after a double- or triple-click extends the selection a whole word or line
/// at a time, as text editors do. Positions are cells; a span's end is exclusive.
enum SelectionUnit {
    case char, word, line

    typealias Pos = (x: Int, y: Int)
    typealias Span = (start: Pos, end: Pos)

    /// The span of this unit under cell `x` of `row` (the row's characters, one per cell).
    /// A word is a run of non-blank cells. A blank cell, or the column past the end,
    /// is its own one-cell span.
    func span(at x: Int, y: Int, row: [String]) -> Span {
        let cols = row.count
        switch self {
        case .line:
            return ((0, y), (cols, y))
        case .char, .word:
            guard x < cols else { return ((cols, y), (cols, y)) }
            guard self == .word, !Self.isBlank(row[x]) else { return ((x, y), (x + 1, y)) }
            var s = x, e = x
            while s > 0 && !Self.isBlank(row[s - 1]) { s -= 1 }
            while e + 1 < cols && !Self.isBlank(row[e + 1]) { e += 1 }
            return ((s, y), (e + 1, y))
        }
    }

    /// Anchor and head after dragging from the span first clicked (`origin`) to `span`:
    /// the selection always covers both whole.
    static func extend(_ origin: Span, to span: Span) -> (anchor: Pos, head: Pos) {
        if before(span.start, origin.start) { return (origin.end, span.start) }
        return (origin.start, before(origin.end, span.end) ? span.end : origin.end)
    }

    static func before(_ a: Pos, _ b: Pos) -> Bool { a.y < b.y || (a.y == b.y && a.x < b.x) }

    static func isBlank(_ s: String) -> Bool { s == " " || s.isEmpty }
}
