import Foundation

// Copy mode (⇧⌘C, Rex `pane.copy_mode.enter`): vi-style keyboard selection.
// This file is the pure state machine; TerminalView feeds it keys and draws its state.
// Positions are absolute rows (0 = oldest scrollback line) and cell columns.

struct CopyPos: Equatable, Hashable, Comparable {
    var row: Int
    var col: Int
    init(_ row: Int, _ col: Int) { self.row = row; self.col = col }
    static func < (a: CopyPos, b: CopyPos) -> Bool { a.row != b.row ? a.row < b.row : a.col < b.col }
}

/// Text that copy mode moves over. Rows are absolute; `rowCells` holds one string per
/// cell, with "" for the second cell of a wide grapheme, and nil for rows never seen.
protocol CopyTextSource {
    /// Scrollback plus screen rows.
    var rowCount: Int { get }
    var cols: Int { get }
    /// Viewport height (for half-page motions).
    var pageRows: Int { get }
    func rowCells(_ row: Int) -> [String]?
}

/// A key as copy mode sees it.
enum CopyKey: Equatable {
    /// A printable character, shift already applied.
    case char(Character)
    /// ⌃ + a letter (lowercase).
    case ctrl(Character)
    case escape, enter, backspace, up, down, left, right, pageUp, pageDown, home, end
}

enum CopySelectionKind: Equatable { case char, line, block }

enum CopyEffect: Equatable {
    /// Handled; redraw.
    case none
    case beep
    /// Leave copy mode.
    case exit
    /// Put the text on the clipboard and leave copy mode.
    case yank(String)
    /// No match in the cached rows; the caller may ask the daemon (`find`).
    case search(String, forward: Bool)
}

struct CopyModeState {
    enum CharFind: Equatable { case f, F, t, T }
    struct Prompt: Equatable { var forward: Bool; var text: String }

    var cursor: CopyPos
    /// Selection anchor; nil = no selection.
    var anchor: CopyPos?
    var kind: CopySelectionKind = .char
    /// Pending count prefix (5j).
    var count: Int?
    /// Waiting for the character of f/F/t/T.
    var pendingFind: CharFind?
    /// The `/` or `?` prompt while it is open.
    var prompt: Prompt?
    var lastSearch: (query: String, forward: Bool)?
    var lastCharFind: (kind: CharFind, char: String)?
    /// Column that j/k try to keep.
    private var wantCol: Int?

    init(cursor: CopyPos) { self.cursor = cursor }

    var hasSelection: Bool { anchor != nil }

    /// Short status for the COPY badge.
    var status: String {
        if let p = prompt { return (p.forward ? "/" : "?") + p.text + "▏" }
        var s = "COPY"
        if anchor != nil {
            switch kind {
            case .char: s += " · VISUAL"
            case .line: s += " · LINE"
            case .block: s += " · BLOCK"
            }
        }
        if let c = count { s += " \(c)" }
        if let f = pendingFind { s += " \(f)…" }
        return s
    }

    // MARK: keys

    mutating func handle(_ key: CopyKey, in src: CopyTextSource) -> CopyEffect {
        if prompt != nil { return handlePrompt(key, in: src) }
        if let f = pendingFind {
            pendingFind = nil
            defer { count = nil }
            guard case .char(let ch) = key else { return key == .escape ? .none : .beep }
            lastCharFind = (f, String(ch))
            return findChar(f, String(ch), in: src)
        }
        if case .char(let ch) = key, let d = ch.wholeNumberValue, ch.isASCII, d > 0 || count != nil {
            count = min(9999, (count ?? 0) * 10 + d)
            return .none
        }
        let n = max(1, count ?? 1)
        let hadCount = count != nil
        count = nil
        var vertical = false
        defer { if !vertical { wantCol = nil } }

        switch key {
        case .escape:
            if hadCount { return .none }
            if anchor != nil { anchor = nil; return .none }
            return .exit
        case .ctrl("c"):
            return .exit
        case .enter:
            guard let t = selectedText(in: src) else { return .none }
            return .yank(t)
        case .up, .char("k"):
            vertical = true; moveVertical(-n, in: src)
        case .down, .char("j"):
            vertical = true; moveVertical(n, in: src)
        case .ctrl("u"):
            vertical = true; moveVertical(-n * max(1, src.pageRows / 2), in: src)
        case .ctrl("d"):
            vertical = true; moveVertical(n * max(1, src.pageRows / 2), in: src)
        case .ctrl("b"), .pageUp:
            vertical = true; moveVertical(-n * max(1, src.pageRows - 1), in: src)
        case .ctrl("f"), .pageDown:
            vertical = true; moveVertical(n * max(1, src.pageRows - 1), in: src)
        default:
            return handleOther(key, n: n, hadCount: hadCount, in: src)
        }
        return .none
    }

    private mutating func handleOther(_ key: CopyKey, n: Int, hadCount: Bool, in src: CopyTextSource) -> CopyEffect {
        switch key {
        case .left, .char("h"), .backspace:
            cursor = clamp(CopyPos(cursor.row, cursor.col - n), in: src, preferLeft: true)
        case .right, .char("l"):
            var p = cursor
            for _ in 0..<n { p = nextInRow(p, in: src) ?? p }
            cursor = p
        case .char("w"): repeatMotion(n) { Self.wordForward($0, in: src) }
        case .char("b"): repeatMotion(n) { Self.wordBackward($0, in: src) }
        case .char("e"): repeatMotion(n) { Self.wordEnd($0, in: src) }
        case .char("0"), .home: cursor.col = 0
        case .char("^"): cursor.col = Self.firstNonBlank(cursor.row, in: src)
        case .char("$"), .end: cursor.col = Self.lastNonBlank(cursor.row, in: src)
        case .char("g"): cursor = CopyPos(0, 0)
        case .char("G"): cursor = CopyPos(max(0, src.rowCount - 1), 0)
        case .char("v"): toggleSelection(.char)
        case .char("V"): toggleSelection(.line)
        case .ctrl("v"): toggleSelection(.block)
        case .char("o"):
            guard let a = anchor else { return .beep }
            anchor = cursor; cursor = a
        case .char("y"):
            guard let t = selectedText(in: src) else { return .beep }
            return .yank(t)
        case .char("Y"):
            let cells = src.rowCells(cursor.row) ?? []
            let t = Self.trimRight(Self.join(cells, cursor.col, src.cols))
            return t.isEmpty ? .beep : .yank(t)
        case .char("q"): return .exit
        case .char("/"): prompt = Prompt(forward: true, text: "")
        case .char("?"): prompt = Prompt(forward: false, text: "")
        case .char("n"), .char("N"):
            guard let s = lastSearch else { return .beep }
            return search(s.query, forward: key == .char("n") ? s.forward : !s.forward, in: src)
        case .char("f"): pendingFind = .f; count = hadCount ? n : nil
        case .char("F"): pendingFind = .F; count = hadCount ? n : nil
        case .char("t"): pendingFind = .t; count = hadCount ? n : nil
        case .char("T"): pendingFind = .T; count = hadCount ? n : nil
        case .char(";"), .char(","):
            guard let lf = lastCharFind else { return .beep }
            count = hadCount ? n : nil
            defer { count = nil }
            let k = key == .char(";") ? lf.kind : Self.reversed(lf.kind)
            return findChar(k, lf.char, in: src, repeating: true)
        default:
            return .none // other keys are ignored, never typed into the shell
        }
        return .none
    }

    private mutating func handlePrompt(_ key: CopyKey, in src: CopyTextSource) -> CopyEffect {
        guard var p = prompt else { return .none }
        switch key {
        case .escape, .ctrl("c"):
            prompt = nil
        case .enter:
            prompt = nil
            guard !p.text.isEmpty else { return .none }
            lastSearch = (p.text, p.forward)
            return search(p.text, forward: p.forward, in: src)
        case .backspace:
            if p.text.isEmpty { prompt = nil } else { p.text.removeLast(); prompt = p }
        case .ctrl("u"):
            p.text = ""; prompt = p
        case .char(let c):
            p.text.append(c); prompt = p
        default: break
        }
        return .none
    }

    // MARK: motions

    private mutating func repeatMotion(_ n: Int, _ f: (CopyPos) -> CopyPos) {
        var p = cursor
        for _ in 0..<n { p = f(p) }
        cursor = p
    }

    private mutating func moveVertical(_ d: Int, in src: CopyTextSource) {
        let col = wantCol ?? cursor.col
        wantCol = col
        let row = min(max(0, cursor.row + d), max(0, src.rowCount - 1))
        cursor = clamp(CopyPos(row, col), in: src, preferLeft: true)
    }

    private mutating func toggleSelection(_ k: CopySelectionKind) {
        if anchor != nil, kind == k { anchor = nil; return }
        if anchor == nil { anchor = cursor }
        kind = k
    }

    /// Moves the cursor to the nth occurrence of `ch` in the row (f/F/t/T).
    private mutating func findChar(_ k: CharFind, _ ch: String, in src: CopyTextSource, repeating: Bool = false) -> CopyEffect {
        let n = max(1, count ?? 1)
        let cells = src.rowCells(cursor.row) ?? []
        let forward = k == .f || k == .t
        var col = cursor.col
        // Repeating t/T must not stop at the character right next to the cursor.
        if repeating, k == .t || k == .T { col += forward ? 1 : -1 }
        var found = 0
        while found < n {
            col += forward ? 1 : -1
            guard col >= 0, col < min(cells.count, src.cols) else { return .beep }
            if cells[col] == ch { found += 1 }
        }
        switch k {
        case .f, .F: cursor.col = col
        case .t: cursor.col = col - 1
        case .T: cursor.col = col + 1
        }
        return .none
    }

    private static func reversed(_ k: CharFind) -> CharFind {
        switch k { case .f: return .F; case .F: return .f; case .t: return .T; case .T: return .t }
    }

    private mutating func search(_ q: String, forward: Bool, in src: CopyTextSource) -> CopyEffect {
        if let p = Self.find(q, forward: forward, from: cursor, in: src) { cursor = p; return .none }
        return .search(q, forward: forward)
    }

    /// The next cell to the right in the same row, skipping wide-cell continuations.
    private func nextInRow(_ p: CopyPos, in src: CopyTextSource) -> CopyPos? {
        let cells = src.rowCells(p.row) ?? []
        var c = p.col + 1
        while c < cells.count, cells[c].isEmpty { c += 1 }
        return c < src.cols ? CopyPos(p.row, c) : nil
    }

    /// Keeps a position inside the grid and off the second half of wide cells.
    func clamp(_ p: CopyPos, in src: CopyTextSource, preferLeft: Bool) -> CopyPos {
        var q = CopyPos(min(max(0, p.row), max(0, src.rowCount - 1)), min(max(0, p.col), max(0, src.cols - 1)))
        let cells = src.rowCells(q.row) ?? []
        while q.col > 0, q.col < cells.count, cells[q.col].isEmpty { q.col -= 1 }
        return q
    }

    // MARK: word motions (vim's small words: letters/digits/_ , punctuation, blanks)

    static func charClass(_ s: String) -> Int {
        guard let c = s.first, !s.allSatisfy({ $0 == " " || $0 == "\t" }) else { return 0 }
        return c.isLetter || c.isNumber || c == "_" ? 1 : 2
    }

    private static func cellAt(_ p: CopyPos, in src: CopyTextSource) -> String {
        guard let cells = src.rowCells(p.row), p.col < cells.count else { return " " }
        return cells[p.col]
    }

    private static func cls(_ p: CopyPos, _ src: CopyTextSource) -> Int { charClass(cellAt(p, in: src)) }

    /// Next position in reading order, crossing rows; nil at the end of the buffer.
    static func step(_ p: CopyPos, forward: Bool, in src: CopyTextSource) -> CopyPos? {
        var q = p
        repeat {
            if forward {
                q.col += 1
                if q.col >= src.cols { q.col = 0; q.row += 1 }
                if q.row >= src.rowCount { return nil }
            } else {
                q.col -= 1
                if q.col < 0 { q.col = src.cols - 1; q.row -= 1 }
                if q.row < 0 { return nil }
            }
        } while cellAt(q, in: src).isEmpty
        return q
    }

    static func wordForward(_ from: CopyPos, in src: CopyTextSource) -> CopyPos {
        var p = from
        let c = cls(p, src)
        if c != 0 {
            while let n = step(p, forward: true, in: src), cls(n, src) == c { p = n }
            guard let n = step(p, forward: true, in: src) else { return p }
            p = n
        }
        while cls(p, src) == 0, let n = step(p, forward: true, in: src) { p = n }
        return p
    }

    static func wordEnd(_ from: CopyPos, in src: CopyTextSource) -> CopyPos {
        guard var p = step(from, forward: true, in: src) else { return from }
        while cls(p, src) == 0, let n = step(p, forward: true, in: src) { p = n }
        let c = cls(p, src)
        while let n = step(p, forward: true, in: src), cls(n, src) == c, c != 0 { p = n }
        return p
    }

    static func wordBackward(_ from: CopyPos, in src: CopyTextSource) -> CopyPos {
        guard var p = step(from, forward: false, in: src) else { return from }
        while cls(p, src) == 0, let n = step(p, forward: false, in: src) { p = n }
        let c = cls(p, src)
        while let n = step(p, forward: false, in: src), cls(n, src) == c, c != 0 { p = n }
        return p
    }

    static func firstNonBlank(_ row: Int, in src: CopyTextSource) -> Int {
        let cells = src.rowCells(row) ?? []
        return cells.firstIndex { charClass($0) != 0 } ?? 0
    }

    static func lastNonBlank(_ row: Int, in src: CopyTextSource) -> Int {
        let cells = src.rowCells(row) ?? []
        guard var i = cells.lastIndex(where: { charClass($0) != 0 }) else { return 0 }
        while i > 0, cells[i].isEmpty { i -= 1 }
        return min(i, max(0, src.cols - 1))
    }

    // MARK: search in cached rows

    /// The nearest match of `q` after (forward) or before `from`, ASCII case-insensitive,
    /// within one row, over rows the source knows.
    static func find(_ q: String, forward: Bool, from: CopyPos, in src: CopyTextSource) -> CopyPos? {
        let needle = q.map { String($0).lowercased() }
        guard !needle.isEmpty else { return nil }
        func matches(_ row: Int) -> [Int] {
            guard let cells = src.rowCells(row) else { return [] }
            let g = cells.indices.filter { !cells[$0].isEmpty }.map { ($0, cells[$0].lowercased()) }
            guard g.count >= needle.count else { return [] }
            var out: [Int] = []
            for i in 0...(g.count - needle.count) where (0..<needle.count).allSatisfy({ g[i + $0].1 == needle[$0] }) {
                out.append(g[i].0)
            }
            return out
        }
        if forward {
            if let c = matches(from.row).first(where: { $0 > from.col }) { return CopyPos(from.row, c) }
            var r = from.row + 1
            while r < src.rowCount { if let c = matches(r).first { return CopyPos(r, c) }; r += 1 }
        } else {
            if let c = matches(from.row).last(where: { $0 < from.col }) { return CopyPos(from.row, c) }
            var r = from.row - 1
            while r >= 0 { if let c = matches(r).last { return CopyPos(r, c) }; r -= 1 }
        }
        return nil
    }

    // MARK: viewport

    /// The viewport top that brings `row` on screen (scrolling as little as possible),
    /// or nil when it is already visible. `maxTop` is the top of the live screen.
    static func viewportTop(forCursorRow row: Int, top: Int, rows: Int, maxTop: Int) -> Int? {
        let nt: Int
        if row < top { nt = row } else if row >= top + rows { nt = row - rows + 1 } else { return nil }
        let clamped = min(max(0, nt), max(0, maxTop))
        return clamped == top ? nil : clamped
    }

    // MARK: selection

    /// The selected columns of `row` (end exclusive), for drawing.
    func selectionColumns(row: Int, cols: Int) -> Range<Int>? {
        guard let a = anchor else { return nil }
        let (s, e) = a < cursor ? (a, cursor) : (cursor, a)
        guard row >= s.row, row <= e.row else { return nil }
        switch kind {
        case .line: return 0..<cols
        case .block:
            let c0 = min(a.col, cursor.col), c1 = max(a.col, cursor.col)
            return c0..<min(cols, c1 + 1)
        case .char:
            let c0 = row == s.row ? s.col : 0
            let c1 = row == e.row ? e.col + 1 : cols
            return c0 < c1 ? c0..<min(cols, c1) : nil
        }
    }

    /// The selection as text: trailing blanks trimmed per row, rows joined with "\n".
    /// Rows never seen yield empty lines.
    func selectedText(in src: CopyTextSource) -> String? {
        guard let a = anchor else { return nil }
        let (s, e) = a < cursor ? (a, cursor) : (cursor, a)
        var lines: [String] = []
        for row in s.row...e.row {
            guard let r = selectionColumns(row: row, cols: src.cols) else { lines.append(""); continue }
            var c1 = r.upperBound
            let cells = src.rowCells(row) ?? []
            while c1 < cells.count, cells[c1].isEmpty { c1 += 1 } // whole wide grapheme
            lines.append(Self.trimRight(Self.join(cells, r.lowerBound, c1)))
        }
        return lines.joined(separator: "\n")
    }

    static func join(_ cells: [String], _ c0: Int, _ c1: Int) -> String {
        let lo = max(0, c0), hi = min(cells.count, c1)
        return lo < hi ? cells[lo..<hi].joined() : ""
    }

    static func trimRight(_ s: String) -> String {
        var t = s
        while let l = t.last, l == " " || l == "\t" { t.removeLast() }
        return t
    }
}
