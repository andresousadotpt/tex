import XCTest
@testable import TexApp

final class ScreenLinksTests: XCTestCase {
    private func row(_ s: String, cols: Int) -> [String] { s.map(String.init) }
    private let home = "/Users/u"
    private func fs(_ files: [String: Bool]) -> (String) -> (exists: Bool, isDir: Bool) {
        { p in files[p].map { (true, $0) } ?? (false, false) }
    }

    func testFindsURLsAndExistingPathsWithCells() {
        let rows = [row("$ open build/Tex.app and https://example.com/a.", cols: 60), row("cat nope/x notes.md", cols: 60)]
        let links = LinkScanner.scan(rows: rows, hyperlinks: rows.map { $0.map { _ in nil } }, cols: 60,
                                     cwd: "/w", home: home,
                                     exists: fs(["/w/build/Tex.app": true, "/w/notes.md": false]))
        XCTAssertEqual(links.map(\.target), [.file("/w/build/Tex.app"), .url(URL(string: "https://example.com/a")!), .file("/w/notes.md")])
        XCTAssertEqual(links[0].segments, [LinkSegment(y: 0, x: 7, w: 13)])
        XCTAssertEqual(links[1].segments, [LinkSegment(y: 0, x: 25, w: 21)], "trailing period left out")
        XCTAssertEqual(links[2].segments, [LinkSegment(y: 1, x: 11, w: 8)])
    }

    func testBareFolderNamesAreNotLinks() {
        let rows = [row("on main", cols: 20)]
        let links = LinkScanner.scan(rows: rows, hyperlinks: [[nil]], cols: 20, cwd: "/w", home: home,
                                     exists: fs(["/w/main": true, "/w/on": true]))
        XCTAssertTrue(links.isEmpty)
    }

    func testWrappedURLSpansRows() {
        let rows = [row("go https:", cols: 9), row("//a.b/c", cols: 9)]
        let links = LinkScanner.scan(rows: rows, hyperlinks: [[], []], cols: 9, cwd: nil, home: home, exists: fs([:]))
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links[0].target, .url(URL(string: "https://a.b/c")!))
        XCTAssertEqual(links[0].segments, [LinkSegment(y: 0, x: 3, w: 6), LinkSegment(y: 1, x: 0, w: 7)])
    }

    func testWideCharactersMapToCells() {
        let rows = [["世", "", " ", "/", "t", "m", "p"]]
        let links = LinkScanner.scan(rows: rows, hyperlinks: [[]], cols: 20, cwd: nil, home: home, exists: fs(["/tmp": true]))
        XCTAssertEqual(links.first?.segments, [LinkSegment(y: 0, x: 3, w: 4)])
    }

    func testHyperlinksWinOverText() {
        let text = "see app/x.swift:4 ok"
        let rows = [row(text, cols: 30)]
        var hyper: [String?] = Array(repeating: nil, count: text.count)
        for i in 4..<17 { hyper[i] = "https://example.com/x" }
        let links = LinkScanner.scan(rows: rows, hyperlinks: [hyper], cols: 30, cwd: "/w", home: home,
                                     exists: fs(["/w/app/x.swift": false]))
        XCTAssertEqual(links, [ScreenLink(target: .url(URL(string: "https://example.com/x")!), segments: [LinkSegment(y: 0, x: 4, w: 13)])])
    }

    func testHyperlinkContinuesOntoNextRowOnlyWhenWrapped() {
        let u = "https://a.b"
        let spans = LinkScanner.hyperlinkSpans([[nil, u, u], [u, nil], [u]], cols: 3)
        XCTAssertEqual(spans.map(\.segments), [[LinkSegment(y: 0, x: 1, w: 2), LinkSegment(y: 1, x: 0, w: 1)],
                                               [LinkSegment(y: 2, x: 0, w: 1)]])
    }

    func testHyperlinkTargets() {
        XCTAssertEqual(LinkScanner.hyperlinkTarget("file:///tmp/a%20b"), .file("/tmp/a b"))
        XCTAssertEqual(LinkScanner.hyperlinkTarget("ssh://h"), .url(URL(string: "ssh://h")!))
        XCTAssertNil(LinkScanner.hyperlinkTarget("/tmp/x"), "no scheme")
        XCTAssertEqual(LinkScanner.localPath(URL(string: "file://mac.local/tmp/x")!, hostName: "mac"), "/tmp/x")
        XCTAssertNil(LinkScanner.localPath(URL(string: "file://server/tmp/x")!, hostName: "mac"), "remote file")
    }

    func testLabels() {
        XCTAssertEqual(ScreenLink(target: .file("/Users/u/a/b"), segments: []).label(home: home), "~/a/b")
        XCTAssertEqual(ScreenLink(target: .file("/Users/uv"), segments: []).label(home: home), "/Users/uv")
    }

    func testOpenerDecisions() {
        let noExec: (String) -> Bool = { _ in false }
        func d(_ t: ScreenLink.Target, _ p: LinkOpener.Policy, trusted: [String] = [], exec: Bool = false) -> LinkOpener.Decision {
            LinkOpener.decision(for: t, policy: p, trusted: trusted, isExecutableFile: { _ in exec })
        }
        XCTAssertEqual(d(.url(URL(string: "https://x")!), .never), .open)
        XCTAssertEqual(d(.url(URL(string: "mailto:a@b")!), .never), .open)
        XCTAssertEqual(d(.file("/tmp/a.txt"), .never), .open)
        XCTAssertEqual(d(.url(URL(string: "ssh://h")!), .ask), .ask)
        XCTAssertEqual(d(.url(URL(string: "ssh://h")!), .ask, trusted: ["ssh"]), .open)
        XCTAssertEqual(d(.url(URL(string: "ssh://h")!), .always), .open)
        XCTAssertEqual(d(.url(URL(string: "ssh://h")!), .never), .refuse)
        XCTAssertEqual(d(.file("/w/build/Tex.app"), .ask), .ask)
        XCTAssertEqual(d(.file("/w/run.command"), .ask), .ask)
        XCTAssertEqual(d(.file("/w/run"), .ask, exec: true), .ask)
        XCTAssertFalse(LinkOpener.launchesApp(.file("/w/a.md"), isExecutableFile: noExec))
    }

    func testBufferKeepsHyperlinksPerCell() throws {
        let json = #"{"type":"screen","pane_id":"p","full":true,"cols":10,"rows":1,"lines":[{"y":0,"runs":[{"t":"a","s":0,"w":1},{"t":"世","s":0,"w":2,"l":"https://x"}]}]}"#
        let ev = try JSONDecoder().decode(ScreenEvent.self, from: Data(json.utf8))
        let buf = TerminalBuffer()
        _ = buf.apply(ev, styles: [:])
        XCTAssertEqual(buf.cellLinks(0), [nil, "https://x", "https://x"])
        XCTAssertEqual(buf.cells(0), ["a", "世", ""])
    }
}
