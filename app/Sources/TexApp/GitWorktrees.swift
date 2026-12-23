import Foundation

/// Finds the other git worktrees of a folder's repository by reading `.git` directly (no
/// `git` process). Agents often work in a worktree (`.claude/worktrees/…`) while their pane
/// stays in the main checkout, so the relative paths they print exist only over there.
enum GitWorktrees {
    /// `cwd`'s counterpart in each other worktree of its repository (the same subfolder),
    /// most recently used first. Empty when `cwd` isn't in a repository with worktrees.
    static func counterparts(of cwd: String?, home: String) -> [String] {
        guard var dir = cwd, dir.hasPrefix("/") || dir.hasPrefix("~") else { return [] }
        if dir.hasPrefix("~") { dir = home + dir.dropFirst() }
        dir = canonical(dir)
        guard let root = root(of: dir), let common = commonDir(root: root) else { return [] }
        let sub = String(dir.dropFirst(root.count).drop { $0 == "/" })

        let fm = FileManager.default
        var found: [(root: String, used: Date)] = []
        // The main checkout; a bare repository or a submodule has no `.git` folder of its own.
        if (common as NSString).lastPathComponent == ".git" {
            found.append(((common as NSString).deletingLastPathComponent, modified(common + "/index")))
        }
        let admin = common + "/worktrees"
        for name in (try? fm.contentsOfDirectory(atPath: admin)) ?? [] {
            let entry = admin + "/" + name
            // `gitdir` holds the path of the worktree's `.git` file.
            guard let dotGit = read(entry + "/gitdir") else { continue }
            let tree = (absolute(dotGit, in: entry) as NSString).deletingLastPathComponent
            found.append((tree, modified(entry + "/index")))
        }
        return found.sorted { $0.used > $1.used }
            .map { canonical($0.root) }
            .filter { $0 != root }
            .map { sub.isEmpty ? $0 : ($0 as NSString).appendingPathComponent(sub) }
            .filter { let e = LinkDetector.fileExists($0); return e.exists && e.isDir }
    }

    /// The closest folder at or above `dir` that has a `.git`.
    private static func root(of dir: String) -> String? {
        var d = dir
        while true {
            if FileManager.default.fileExists(atPath: (d as NSString).appendingPathComponent(".git")) { return d }
            let up = (d as NSString).deletingLastPathComponent
            if up == d || up.isEmpty { return nil }
            d = up
        }
    }

    /// The `.git` folder shared by all worktrees. In a linked worktree `.git` is a file
    /// (`gitdir: …`) naming its own folder, whose `commondir` leads to the shared one.
    private static func commonDir(root: String) -> String? {
        let dotGit = (root as NSString).appendingPathComponent(".git")
        if LinkDetector.fileExists(dotGit).isDir { return dotGit }
        guard let line = read(dotGit), line.hasPrefix("gitdir:") else { return nil }
        let gitDir = absolute(line.dropFirst(7).trimmingCharacters(in: .whitespaces), in: root)
        guard let common = read(gitDir + "/commondir") else { return gitDir }
        return absolute(common, in: gitDir)
    }

    private static func read(_ path: String) -> String? {
        guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func absolute(_ p: String, in base: String) -> String {
        canonical(p.hasPrefix("/") ? p : (base as NSString).appendingPathComponent(p))
    }

    private static func canonical(_ p: String) -> String {
        URL(fileURLWithPath: p).resolvingSymlinksInPath().path
    }

    private static func modified(_ p: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date) ?? .distantPast
    }
}
