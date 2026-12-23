import XCTest
@testable import TexApp

/// Hand-written `.git` layouts, as `git worktree add` leaves them.
final class GitWorktreesTests: XCTestCase {
    private var tmp = ""
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let u = fm.temporaryDirectory.appendingPathComponent("tex-wt-\(UUID().uuidString)")
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        tmp = u.resolvingSymlinksInPath().path
    }

    override func tearDown() { try? fm.removeItem(atPath: tmp) }

    private func write(_ path: String, _ text: String) throws {
        let p = tmp + "/" + path
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: p, atomically: true, encoding: .utf8)
    }

    private func addWorktree(_ name: String, at path: String, used: TimeInterval, relative: Bool = false) throws {
        let admin = "repo/.git/worktrees/\(name)"
        try write("\(path)/.git", "gitdir: \(tmp)/\(admin)\n")
        try write("\(admin)/gitdir", relative ? "../../../../\(path)/.git\n" : "\(tmp)/\(path)/.git\n")
        try write("\(admin)/commondir", "../..\n")
        try write("\(admin)/index", "")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: used)], ofItemAtPath: "\(tmp)/\(admin)/index")
    }

    private func counterparts(_ path: String) -> [String] {
        GitWorktrees.counterparts(of: tmp + "/" + path, home: "/Users/u").map { String($0.dropFirst(tmp.count + 1)) }
    }

    func testListsOtherWorktreesMostRecentFirst() throws {
        try write("repo/.git/index", "")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 50)], ofItemAtPath: tmp + "/repo/.git/index")
        try addWorktree("old", at: "repo/.claude/worktrees/old", used: 100)
        try addWorktree("new", at: "elsewhere/new", used: 200, relative: true)
        XCTAssertEqual(counterparts("repo"), ["elsewhere/new", "repo/.claude/worktrees/old"])
        XCTAssertEqual(counterparts("elsewhere/new"), ["repo/.claude/worktrees/old", "repo"], "from a linked worktree")
    }

    func testKeepsTheSubfolderAndSkipsMissingOnes() throws {
        try write("repo/.git/HEAD", "")
        try write("repo/app/x", "")
        try addWorktree("a", at: "a", used: 1)
        try addWorktree("b", at: "b", used: 2)
        try write("a/app/y", "")
        XCTAssertEqual(counterparts("repo/app"), ["a/app"])
        try fm.removeItem(atPath: tmp + "/a")
        XCTAssertEqual(counterparts("repo"), ["b"], "a deleted worktree that git hasn't pruned")
    }

    func testNoRepositoryOrNoWorktrees() throws {
        try write("plain/x", "")
        try write("repo/.git/HEAD", "")
        XCTAssertEqual(counterparts("plain"), [])
        XCTAssertEqual(counterparts("repo"), [])
        XCTAssertEqual(GitWorktrees.counterparts(of: nil, home: "/Users/u"), [])
    }
}
