import AppKit

// ⌘-click links, as in Rex: hold ⌘ and every link on screen is underlined, hovering one
// shows its target in a card, and ⌘-click opens it. Links are OSC 8 hyperlinks from the
// program (`l` on screen runs) plus URLs and existing file paths found in the text.
// `LinkScanner` is pure; `LinkOpener` decides what may open; `TerminalView` draws it.

/// `w` cells from column `x` of viewport row `y`.
struct LinkSegment: Equatable {
    var y: Int
    var x: Int
    var w: Int
}

/// A clickable link on screen.
struct ScreenLink: Equatable {
    enum Target: Equatable {
        case url(URL)
        /// An absolute local path that existed when the screen was scanned.
        case file(String)
    }
    var target: Target
    var segments: [LinkSegment]

    func contains(x: Int, y: Int) -> Bool {
        segments.contains { $0.y == y && x >= $0.x && x < $0.x + $0.w }
    }

    /// What the hover card shows: the URL, or the path with `~` for the home folder.
    func label(home: String) -> String {
        switch target {
        case .url(let u): return u.absoluteString
        case .file(let p):
            if p == home { return "~" }
            return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
        }
    }
}

enum LinkScanner {
    /// Links on screen in reading order. `rows` are per-cell strings (`TerminalBuffer.cells`,
    /// "" marks a wide grapheme's second cell); `hyperlinks` the OSC 8 target of each cell.
    /// OSC 8 links win over text found under them. Paths count only if `exists` says so,
    /// and bare names (no `/`) only as regular files, so ordinary words aren't links.
    /// Relative paths missing from `cwd` are looked up in `worktrees` (`LinkDetector.locate`).
    static func scan(rows: [[String]], hyperlinks: [[String?]], cols: Int, cwd: String?, worktrees: [String] = [], home: String,
                     exists: (String) -> (exists: Bool, isDir: Bool)) -> [ScreenLink] {
        var out = hyperlinkSpans(hyperlinks, cols: cols)
        var taken = Set<Int>() // y * (cols + 1) + x of cells inside OSC 8 links
        for l in out { for s in l.segments { for x in s.x..<(s.x + s.w) { taken.insert(s.y * (cols + 1) + x) } } }

        let lines = logicalLines(rows, cols: cols)
        for (i, line) in lines.enumerated() {
            for (range, found) in LinkDetector.matches(in: line.text) {
                var segs = line.segments(for: range)
                guard !segs.isEmpty else { continue }
                if segs.contains(where: { s in (s.x..<(s.x + s.w)).contains { taken.contains(s.y * (cols + 1) + $0) } }) { continue }
                var link = found
                if found.kind == .url, NSMaxRange(range) == line.contentEnd,
                   let more = hardWrapContinuation(found.text, lines: lines, after: i, startX: segs[0].x, cols: cols) {
                    link.text = more.text
                    segs += more.segments
                    // The continuation rows are scanned next; keep their URL pieces from being found again.
                    for s in more.segments { for x in s.x..<(s.x + s.w) { taken.insert(s.y * (cols + 1) + x) } }
                }
                guard let target = resolve(link, cwd: cwd, worktrees: worktrees, home: home, exists: exists) else { continue }
                out.append(ScreenLink(target: target, segments: segs))
            }
        }
        return out.sorted { a, b in
            let p = a.segments[0], q = b.segments[0]
            return (p.y, p.x) < (q.y, q.x)
        }
    }

    static func resolve(_ l: DetectedLink, cwd: String?, worktrees: [String], home: String,
                        exists: (String) -> (exists: Bool, isDir: Bool)) -> ScreenLink.Target? {
        switch l.kind {
        case .url:
            guard let u = URL(string: l.text) else { return nil }
            if u.isFileURL {
                guard let p = localPath(u), exists(p).exists else { return nil }
                return .file(p)
            }
            return .url(u)
        case .path:
            return LinkDetector.locate(l.text, cwd: cwd, worktrees: worktrees, home: home, exists: exists).map { .file($0.path) }
        }
    }

    /// The target of an OSC 8 URI: a local file, or any URL with a scheme. Programs write
    /// these, so a remote `file://host/…` or a URI without a scheme isn't a link.
    static func hyperlinkTarget(_ uri: String) -> ScreenLink.Target? {
        guard let u = URL(string: uri), let scheme = u.scheme, !scheme.isEmpty else { return nil }
        if u.isFileURL { return localPath(u).map { .file($0) } }
        return .url(u)
    }

    /// The path of a `file://` URL whose host is empty, `localhost` or this Mac.
    static func localPath(_ u: URL, hostName: String = LinkScanner.hostName) -> String? {
        if let h = u.host?.lowercased(), !h.isEmpty, h != "localhost" {
            let me = hostName.lowercased()
            let short = { (s: String) in s.hasSuffix(".local") ? String(s.dropLast(6)) : s }
            guard short(h) == short(me) else { return nil }
        }
        let p = u.standardizedFileURL.path
        return p.isEmpty ? nil : p
    }

    static let hostName: String = {
        var buf = [CChar](repeating: 0, count: 256)
        return gethostname(&buf, buf.count) == 0 ? String(cString: buf) : ""
    }()

    // MARK: OSC 8

    /// Groups consecutive cells with the same URI into links, continuing onto the next row
    /// when a link runs to the end of one row and on from the start of the next.
    static func hyperlinkSpans(_ cells: [[String?]], cols: Int) -> [ScreenLink] {
        var out: [ScreenLink] = []
        var cur: (uri: String, segs: [LinkSegment])?
        func flush() {
            if let c = cur, let t = hyperlinkTarget(c.uri) { out.append(ScreenLink(target: t, segments: c.segs)) }
            cur = nil
        }
        for (y, row) in cells.enumerated() {
            if cur != nil, row.first.flatMap({ $0 }) != cur?.uri || cur?.segs.last.map({ $0.y != y - 1 || $0.x + $0.w < cols }) == true {
                flush()
            }
            for x in 0..<row.count {
                guard let uri = row[x] else { flush(); continue }
                if var c = cur, c.uri == uri {
                    if var last = c.segs.last, last.y == y, last.x + last.w == x {
                        last.w += 1; c.segs[c.segs.count - 1] = last
                    } else {
                        c.segs.append(LinkSegment(y: y, x: x, w: 1))
                    }
                    cur = c
                } else {
                    flush()
                    cur = (uri, [LinkSegment(y: y, x: x, w: 1)])
                }
            }
            if row.count < cols { flush() }
        }
        flush()
        return out
    }

    // MARK: hard-wrapped URLs

    /// How close to the right edge a row's text must reach for a URL at its end to count
    /// as broken by the program (TUIs wrap a little short of the edge).
    static let hardWrapMargin = 8
    private static let urlChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'`")).inverted
    private static let urlPunctuation = CharacterSet(charactersIn: "/?&=%#.:+-_~")

    /// A URL the program itself broke across rows (a newline and an indent, as Codex and
    /// other TUIs print long links), which the terminal doesn't mark as wrapped. `url` ends
    /// line `i`'s text. It continues while the row's text reaches within `hardWrapMargin`
    /// cells of the edge and the next row starts, indented no further than the URL, with
    /// URL characters that look like part of one (or are all that row holds). Returns the
    /// whole URL and the extra cells, or nil when it doesn't continue.
    static func hardWrapContinuation(_ url: String, lines: [LogicalLine], after i: Int, startX: Int,
                                     cols: Int) -> (text: String, segments: [LinkSegment])? {
        var text = url
        var pieces: [(line: LogicalLine, range: NSRange)] = []
        var j = i
        while j + 1 < lines.count {
            let cur = lines[j], next = lines[j + 1]
            guard let e = cur.lastContent, cur.glyphs[e].x + cur.glyphs[e].w >= cols - hardWrapMargin,
                  let rowStart = next.glyphs.first, rowStart.y == cur.glyphs.last.map({ $0.y + 1 }),
                  let f = next.firstContent, next.glyphs[f].x <= startX
            else { break }
            let first = next.glyphs[f]
            let ns = next.text as NSString
            var stop = first.u16
            while stop < ns.length, let c = UnicodeScalar(ns.character(at: stop)), urlChars.contains(c) { stop += 1 }
            let piece = NSRange(location: first.u16, length: stop - first.u16)
            guard piece.length > 0 else { break }
            let token = ns.substring(with: piece)
            let wholeRow = stop == next.contentEnd
            guard wholeRow || token.unicodeScalars.contains(where: { urlPunctuation.contains($0) }) else { break }
            text += token
            pieces.append((next, piece))
            guard wholeRow else { break }
            j += 1
        }
        guard var last = pieces.popLast() else { return nil }
        // Sentence punctuation after the URL, as on one row.
        let trimmed = LinkDetector.trimURL(text)
        last.range.length -= (text as NSString).length - (trimmed as NSString).length
        if last.range.length > 0 { pieces.append(last) }
        guard !pieces.isEmpty else { return nil }
        return (trimmed, pieces.flatMap { $0.line.segments(for: $0.range) })
    }

    // MARK: text → cells

    /// Soft-wrapped rows joined into one string, with where each grapheme sits on screen.
    struct LogicalLine {
        var text = ""
        /// UTF-16 offset in `text`, row, column and width of each grapheme.
        var glyphs: [(u16: Int, y: Int, x: Int, w: Int)] = []

        /// The text of grapheme `i`.
        func text(at i: Int) -> String {
            let ns = text as NSString
            let end = i + 1 < glyphs.count ? glyphs[i + 1].u16 : ns.length
            return ns.substring(with: NSRange(location: glyphs[i].u16, length: end - glyphs[i].u16))
        }

        /// Index of the first / last grapheme that isn't a space.
        var firstContent: Int? { glyphs.indices.first { text(at: $0) != " " } }
        var lastContent: Int? { glyphs.indices.last { text(at: $0) != " " } }

        /// UTF-16 offset just past the last grapheme that isn't a space.
        var contentEnd: Int {
            guard let i = lastContent else { return 0 }
            return glyphs[i].u16 + (text(at: i) as NSString).length
        }

        func segments(for r: NSRange) -> [LinkSegment] {
            var segs: [LinkSegment] = []
            for g in glyphs where g.u16 >= r.location && g.u16 < r.location + r.length {
                if var last = segs.last, last.y == g.y {
                    last.w = g.x + g.w - last.x; segs[segs.count - 1] = last
                } else {
                    segs.append(LinkSegment(y: g.y, x: g.x, w: g.w))
                }
            }
            return segs
        }
    }

    /// Same wrapping rule as `LinkDetector.joinWrapped`.
    static func logicalLines(_ rows: [[String]], cols: Int) -> [LogicalLine] {
        var out: [LogicalLine] = []
        var cur = LogicalLine()
        var u16 = 0
        for (y, cells) in rows.enumerated() {
            for x in 0..<cells.count where !cells[x].isEmpty {
                let w = x + 1 < cells.count && cells[x + 1].isEmpty ? 2 : 1
                cur.glyphs.append((u16, y, x, w))
                cur.text += cells[x]
                u16 += cells[x].utf16.count
            }
            let last = cells.count >= cols ? cells[cols - 1] : " "
            let continuing = cells.count >= cols && !last.isEmpty && last != " "
            if !continuing { out.append(cur); cur = LogicalLine(); u16 = 0 }
        }
        if !cur.glyphs.isEmpty { out.append(cur) }
        return out
    }
}

/// Opens links, following Settings › Terminal › "Links that open apps" (Rex's setting):
/// web, mail and ordinary file links open directly; other schemes (`ssh://`, …) and
/// files that run something (apps, executables, scripts) launch another app, so they
/// ask first, always open, or never open.
enum LinkOpener {
    enum Policy: String, CaseIterable, Identifiable {
        case ask, always, never
        var id: String { rawValue }
        var label: String {
            switch self {
            case .ask: return "Ask"
            case .always: return "Always open"
            case .never: return "Never open"
            }
        }
    }

    static let policyKey = "terminal.links.openApps"
    /// Schemes (`ssh`, …) the user chose "Always Open" for in the confirmation. Not secret, but
    /// CodeQL assumes a function named "trusted…" returns one, so only the stored key says it.
    static let alwaysOpenSchemesKey = "terminal.links.trustedSchemes"

    static func policy(in d: UserDefaults = .standard) -> Policy {
        d.string(forKey: policyKey).flatMap(Policy.init(rawValue:)) ?? .ask
    }

    static func setPolicy(_ p: Policy, in d: UserDefaults = .standard) { d.set(p.rawValue, forKey: policyKey) }

    static func alwaysOpenSchemes(in d: UserDefaults = .standard) -> [String] {
        d.stringArray(forKey: alwaysOpenSchemesKey) ?? []
    }

    static func setAlwaysOpenSchemes(_ s: [String], in d: UserDefaults = .standard) {
        if s.isEmpty { d.removeObject(forKey: alwaysOpenSchemesKey) } else { d.set(s, forKey: alwaysOpenSchemesKey) }
    }

    private static let directSchemes: Set<String> = ["http", "https", "mailto"]
    private static let runnableExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "scpt", "applescript", "scptd",
        "pkg", "mpkg", "jar", "action", "shortcut", "prefpane", "saver", "webloc", "inetloc", "fileloc",
    ]

    /// Whether opening `target` launches another app or runs something, rather than showing it.
    static func launchesApp(_ target: ScreenLink.Target, isExecutableFile: (String) -> Bool = defaultIsExecutable) -> Bool {
        switch target {
        case .url(let u): return !directSchemes.contains(u.scheme?.lowercased() ?? "")
        case .file(let p):
            if runnableExtensions.contains((p as NSString).pathExtension.lowercased()) { return true }
            return isExecutableFile(p)
        }
    }

    /// A regular file with an execute bit (folders are "executable" too, but just open in Finder).
    static func defaultIsExecutable(_ p: String) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: p, isDirectory: &isDir) && !isDir.boolValue && fm.isExecutableFile(atPath: p)
    }

    enum Decision: Equatable { case open, ask, refuse }

    static func decision(for target: ScreenLink.Target, policy: Policy, trusted: [String],
                         isExecutableFile: (String) -> Bool = defaultIsExecutable) -> Decision {
        guard launchesApp(target, isExecutableFile: isExecutableFile) else { return .open }
        switch policy {
        case .always: return .open
        case .never: return .refuse
        case .ask:
            if case .url(let u) = target, let s = u.scheme?.lowercased(), trusted.contains(s) { return .open }
            return .ask
        }
    }

    static func url(for target: ScreenLink.Target) -> URL {
        switch target {
        case .url(let u): return u
        case .file(let p):
            var d: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: p, isDirectory: &d)
            return URL(fileURLWithPath: p, isDirectory: d.boolValue)
        }
    }

    /// Opens `link` (or asks first, as a sheet on `window`).
    static func open(_ link: ScreenLink, from window: NSWindow?, home: String = NSHomeDirectory()) {
        let target = link.target
        switch decision(for: target, policy: policy(), trusted: alwaysOpenSchemes()) {
        case .open:
            if !NSWorkspace.shared.open(url(for: target)) { NSSound.beep() }
        case .refuse:
            NSSound.beep()
        case .ask:
            let alert = NSAlert()
            let label = link.label(home: home)
            if case .url(let u) = target {
                let app = NSWorkspace.shared.urlForApplication(toOpen: u)
                    .map { FileManager.default.displayName(atPath: $0.path) }
                alert.messageText = app.map { "Open this link in \($0)?" } ?? "Open this link?"
                alert.informativeText = "\(label)\n\nA program in the terminal printed this link, and it opens another app."
                alert.addButton(withTitle: "Open")
                alert.addButton(withTitle: "Cancel")
                if let s = u.scheme?.lowercased() { alert.addButton(withTitle: "Always Open \(s): Links") }
            } else {
                alert.messageText = "Open this file?"
                alert.informativeText = "\(label)\n\nOpening it may run a program."
                alert.addButton(withTitle: "Open")
                alert.addButton(withTitle: "Cancel")
            }
            let done: (NSApplication.ModalResponse) -> Void = { r in
                switch r {
                case .alertFirstButtonReturn:
                    if !NSWorkspace.shared.open(url(for: target)) { NSSound.beep() }
                case .alertThirdButtonReturn:
                    if case .url(let u) = target, let s = u.scheme?.lowercased() {
                        setAlwaysOpenSchemes(alwaysOpenSchemes() + [s])
                    }
                    if !NSWorkspace.shared.open(url(for: target)) { NSSound.beep() }
                default: break
                }
            }
            if let window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
        }
    }
}

/// The white card that shows a hovered link's target, as in Rex.
final class LinkHoverCard: NSView {
    private let label = NSTextField(labelWithString: "")
    private static let pad = NSSize(width: 4, height: 1)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.cgColor
        layer?.cornerRadius = 2
        label.textColor = .black
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows `text` with its top-left at `origin`, kept inside `bounds` of the superview.
    func show(_ text: String, font: NSFont, at origin: NSPoint, height: CGFloat, within area: NSRect) {
        label.stringValue = text
        label.font = font
        let natural = label.intrinsicContentSize.width + Self.pad.width * 2
        let w = min(natural, max(40, area.width))
        let x = min(max(area.minX, origin.x), area.maxX - w)
        frame = NSRect(x: x, y: origin.y, width: w, height: height)
        label.frame = NSRect(x: Self.pad.width, y: (height - label.intrinsicContentSize.height) / 2,
                             width: w - Self.pad.width * 2, height: label.intrinsicContentSize.height)
        isHidden = false
    }
}
