import AppKit
import Quartz

// Quick Look (⌘Y, Rex `client.quick_look`): previews the links and file paths on screen.
// `LinkDetector` is pure; `QuickLookItems` feeds QLPreviewPanel (TerminalView controls it).

struct DetectedLink: Equatable {
    enum Kind: Equatable { case url, path }
    var text: String
    var kind: Kind
}

enum LinkDetector {
    private static let urlRegex = try! NSRegularExpression(pattern: #"(?:https?|file)://[^\s<>"'`]+"#, options: [.caseInsensitive])
    private static let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'`()[]{}<>|;,"))
    private static let lineSuffix = try! NSRegularExpression(pattern: #"(?::\d+)+:?$"#)
    private static let bareName = try! NSRegularExpression(pattern: #"^[A-Za-z0-9_.+@-]+$"#)

    /// Joins rows that were soft-wrapped (a row whose last cell is filled continues on the
    /// next row). `rows` are per-cell strings as `TerminalBuffer.cells` returns them.
    static func joinWrapped(_ rows: [[String]], cols: Int) -> [String] {
        var out: [String] = []
        var cur = ""
        var continuing = false
        for cells in rows {
            let text = cells.joined()
            cur = continuing ? cur + text : text
            let last = cells.count >= cols ? cells[cols - 1] : " "
            continuing = cells.count >= cols && !last.isEmpty && last != " "
            if !continuing { out.append(CopyModeState.trimRight(cur)); cur = "" }
        }
        if continuing { out.append(CopyModeState.trimRight(cur)) }
        return out
    }

    /// URLs and path-like tokens, in screen order, without duplicates.
    static func links(in lines: [String]) -> [DetectedLink] {
        var out: [DetectedLink] = []
        for line in lines {
            for (_, l) in matches(in: line) where !out.contains(l) { out.append(l) }
        }
        return out
    }

    /// URLs and path-like tokens of one line with their UTF-16 ranges, left to right. A
    /// path's range covers only the token itself (no `--opt=` prefix, `:line` or punctuation).
    static func matches(in line: String) -> [(range: NSRange, link: DetectedLink)] {
        let ns = line as NSString
        var found: [(range: NSRange, link: DetectedLink)] = []
        var urlRanges: [NSRange] = []
        for m in urlRegex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            let u = trimURL(ns.substring(with: m.range))
            if !u.isEmpty {
                found.append((NSRange(location: m.range.location, length: (u as NSString).length), DetectedLink(text: u, kind: .url)))
            }
            urlRanges.append(m.range)
        }
        // Path tokens outside the URLs (so a URL's path isn't found again as a file path).
        var start = 0
        for i in 0...ns.length {
            let isSep = i == ns.length || urlRanges.contains { NSLocationInRange(i, $0) }
                || separators.contains(UnicodeScalar(ns.character(at: i)) ?? " ")
            guard isSep else { continue }
            if i > start {
                let raw = ns.substring(with: NSRange(location: start, length: i - start))
                if let t = pathToken(raw) {
                    let off = (raw as NSString).range(of: t).location
                    found.append((NSRange(location: start + (off == NSNotFound ? 0 : off), length: (t as NSString).length),
                                  DetectedLink(text: t, kind: .path)))
                }
            }
            start = i + 1
        }
        return found.sorted { $0.range.location < $1.range.location }
    }

    /// Strips trailing punctuation and unbalanced closing brackets from a URL.
    static func trimURL(_ s: String) -> String {
        var u = s
        while let c = u.last {
            if ".,;:!?'\"".contains(c) { u.removeLast(); continue }
            if let open = [")": "(", "]": "[", "}": "{"][String(c)],
               u.filter({ String($0) == open }).count < u.filter({ $0 == c }).count { u.removeLast(); continue }
            break
        }
        return u
    }

    /// A token that looks like a path (`/a`, `~/a`, `./a`, `a/b`, `name.ext`, bare names), with
    /// `:line:col` and sentence punctuation removed; nil otherwise.
    static func pathToken(_ raw: String) -> String? {
        var t = raw
        if let eq = t.firstIndex(of: "="), t[t.index(after: eq)...].first.map({ "/~.".contains($0) }) == true {
            t = String(t[t.index(after: eq)...]) // --file=/tmp/x
        }
        let ns = t as NSString
        if let m = lineSuffix.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) {
            t = ns.substring(to: m.range.location)
        }
        while let c = t.last, ".:!?".contains(c), t != ".", t != ".." { t.removeLast() }
        guard !t.isEmpty, !t.hasPrefix("-"), t != "/", t != "~", t != ".", t != ".." else { return nil }
        guard t.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        if t.hasPrefix("/") || t.hasPrefix("~/") || t.hasPrefix("./") || t.hasPrefix("../") || t.contains("/") {
            return t.hasPrefix("//") ? nil : t
        }
        let r = NSRange(location: 0, length: (t as NSString).length)
        return bareName.firstMatch(in: t, range: r) != nil ? t : nil
    }

    /// The absolute path a token refers to; relative tokens need `cwd`.
    static func resolve(_ token: String, cwd: String?, home: String) -> String? {
        var p: String
        if token.hasPrefix("~/") { p = (home as NSString).appendingPathComponent(String(token.dropFirst(2))) }
        else if token.hasPrefix("/") { p = token }
        else {
            guard let cwd, cwd.hasPrefix("/") || cwd.hasPrefix("~") else { return nil }
            let base = cwd.hasPrefix("~") ? home + cwd.dropFirst() : cwd
            p = (base as NSString).appendingPathComponent(token)
        }
        p = (p as NSString).standardizingPath
        return p.isEmpty ? nil : p
    }

    /// The existing file or folder a path token refers to: in `cwd`, or else, for relative
    /// paths with a folder in them, in the first of `worktrees` (see `GitWorktrees`) that has
    /// it. Bare names (no `/`) count only as regular files in `cwd`, so ordinary words
    /// aren't picked up.
    static func locate(_ token: String, cwd: String?, worktrees: [String], home: String,
                       exists: (String) -> (exists: Bool, isDir: Bool)) -> (path: String, isDir: Bool)? {
        let hasFolder = token.contains("/")
        if let p = resolve(token, cwd: cwd, home: home) {
            let e = exists(p)
            if e.exists { return hasFolder || !e.isDir ? (p, e.isDir) : nil }
        }
        guard hasFolder, !["/", "~/", "../"].contains(where: { token.hasPrefix($0) }) else { return nil }
        for w in worktrees {
            guard let p = resolve(token, cwd: w, home: home) else { continue }
            let e = exists(p)
            if e.exists { return (p, e.isDir) }
        }
        return nil
    }

    /// File URLs to preview: existing paths and `file://` URLs (paths as in `locate`).
    /// Web URLs are left out: QLPreviewPanel only previews local files.
    static func previewURLs(lines: [String], cwd: String?, worktrees: [String] = [], home: String,
                            exists: (String) -> (exists: Bool, isDir: Bool)) -> [URL] {
        var out: [URL] = []
        for l in links(in: lines) {
            let hit: (path: String, isDir: Bool)
            switch l.kind {
            case .url:
                guard l.text.lowercased().hasPrefix("file://"), let u = URL(string: l.text), !u.path.isEmpty else { continue }
                let path = u.standardizedFileURL.path
                let e = exists(path)
                guard e.exists else { continue }
                hit = (path, e.isDir)
            case .path:
                guard let f = locate(l.text, cwd: cwd, worktrees: worktrees, home: home, exists: exists) else { continue }
                hit = f
            }
            let u = URL(fileURLWithPath: hit.path, isDirectory: hit.isDir)
            if !out.contains(u) { out.append(u) }
        }
        return out
    }

    static func fileExists(_ p: String) -> (exists: Bool, isDir: Bool) {
        var d: ObjCBool = false
        let e = FileManager.default.fileExists(atPath: p, isDirectory: &d)
        return (e, d.boolValue)
    }
}

/// Data source for QLPreviewPanel while a terminal controls it.
final class QuickLookItems: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let urls: [URL]
    init(_ urls: [URL]) { self.urls = urls }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }
}
