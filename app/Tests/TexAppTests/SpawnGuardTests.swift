import XCTest
@testable import TexApp

final class SpawnGuardTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("texguard-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func makeExec(_ name: String, mode: Int = 0o755) throws -> String {
        let p = dir.appendingPathComponent(name).path
        FileManager.default.createFile(atPath: p, contents: Data("#!/bin/sh\nexit 0\n".utf8))
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: p)
        return p
    }

    // MARK: launch guard

    func testLaunchRefusedWhenSpawnedByTex() {
        XCTAssertNotNil(SpawnGuard.launchRefusal(env: ["TEX_SPAWNED_BY": "app"]))
        XCTAssertNil(SpawnGuard.launchRefusal(env: ["HOME": "/x"]))
    }

    // MARK: candidate lookup

    func testCandidateIsTexBinThenHelpersOnly() {
        let bundle = URL(fileURLWithPath: "/Applications/Tex.app")
        XCTAssertEqual(SpawnGuard.candidatePath(env: ["TEX_BIN": "/opt/tex"], bundleURL: bundle), "/opt/tex")
        XCTAssertEqual(SpawnGuard.candidatePath(env: [:], bundleURL: bundle), "/Applications/Tex.app/Contents/Helpers/tex")
        // Empty TEX_BIN and PATH are ignored: never a sibling or PATH lookup.
        XCTAssertEqual(SpawnGuard.candidatePath(env: ["TEX_BIN": "", "PATH": "/usr/local/bin"], bundleURL: bundle),
                       "/Applications/Tex.app/Contents/Helpers/tex")
    }

    func testUnbundledDevBuildNeverFindsItself() {
        // A dev binary at .build/debug/TexApp has bundleURL = .build/debug; the candidate must
        // be .build/debug/Contents/Helpers/tex, never .build/debug/tex.
        let bundle = URL(fileURLWithPath: "/repo/app/.build/debug")
        XCTAssertEqual(SpawnGuard.candidatePath(env: [:], bundleURL: bundle), "/repo/app/.build/debug/Contents/Helpers/tex")
    }

    // MARK: self-check

    func testAcceptsDistinctExecutable() throws {
        let me = try makeExec("TexApp")
        let tex = try makeExec("texcli")
        guard case .ok = SpawnGuard.validate(candidate: tex, selfExecutable: me) else { return XCTFail() }
    }

    func testRefusesSamePath() throws {
        let me = try makeExec("TexApp")
        XCTAssertRefused(SpawnGuard.validate(candidate: me, selfExecutable: me))
    }

    func testRefusesCaseVariantOfSelf() throws {
        // The original fork bomb: "tex" next to "Tex" on a case-insensitive volume.
        let me = try makeExec("Tex")
        let variant = dir.appendingPathComponent("tex").path
        XCTAssertRefused(SpawnGuard.validate(candidate: variant, selfExecutable: me))
    }

    func testRefusesSymlinkToSelf() throws {
        let me = try makeExec("TexApp")
        let link = dir.appendingPathComponent("tex-link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: me)
        XCTAssertRefused(SpawnGuard.validate(candidate: link, selfExecutable: me))
    }

    func testRefusesHardLinkToSelf() throws {
        let me = try makeExec("TexApp")
        let hard = dir.appendingPathComponent("other-name").path
        try FileManager.default.linkItem(atPath: me, toPath: hard)
        XCTAssertRefused(SpawnGuard.validate(candidate: hard, selfExecutable: me))
    }

    func testRefusesMissingDirectoryAndNonExecutable() throws {
        let me = try makeExec("TexApp")
        XCTAssertRefused(SpawnGuard.validate(candidate: dir.appendingPathComponent("nope").path, selfExecutable: me))
        XCTAssertRefused(SpawnGuard.validate(candidate: dir.path, selfExecutable: me))
        let plain = try makeExec("plain", mode: 0o644)
        XCTAssertRefused(SpawnGuard.validate(candidate: plain, selfExecutable: me))
    }

    func testRefusesWhenSelfUnknown() throws {
        let tex = try makeExec("texcli")
        XCTAssertRefused(SpawnGuard.validate(candidate: tex, selfExecutable: nil))
        XCTAssertRefused(SpawnGuard.validate(candidate: tex, selfExecutable: dir.appendingPathComponent("gone").path))
    }

    func testChildEnvironmentMarksSpawnAndIsolatesLog() {
        let e = SpawnGuard.childEnvironment(["TEX_SOCKET": "/tmp/t.sock"])
        XCTAssertEqual(e["TEX_SPAWNED_BY"], "app")
        XCTAssertEqual(e["TEX_LOG"], "/tmp/t.sock.log")
        XCTAssertEqual(SpawnGuard.childEnvironment(["TEX_SOCKET": "/s", "TEX_LOG": "/l"])["TEX_LOG"], "/l")
        XCTAssertNil(SpawnGuard.childEnvironment([:])["TEX_LOG"])
    }

    // MARK: budget

    func testBudgetOneSpawnPlusOneDelayedRetry() {
        let b = SpawnBudget()
        let t0 = Date()
        XCTAssertTrue(b.tryConsume(now: t0))
        XCTAssertFalse(b.tryConsume(now: t0.addingTimeInterval(1)))
        XCTAssertFalse(b.tryConsume(now: t0.addingTimeInterval(4.9)))
        XCTAssertTrue(b.tryConsume(now: t0.addingTimeInterval(5)))
        for s in [6.0, 60, 3600] { XCTAssertFalse(b.tryConsume(now: t0.addingTimeInterval(s))) }
        XCTAssertTrue(b.exhausted)
        XCTAssertEqual(b.attemptsUsed, 2)
    }

    func testDecideSpawnNeverConsumesBudgetForBadBinaryAndNeverLoops() throws {
        let me = try makeExec("Tex")
        let b = SpawnBudget()
        let bundle = dir!
        // Candidate = TEX_BIN pointing at a case variant of ourselves → refused, budget untouched.
        let env = ["TEX_BIN": dir.appendingPathComponent("tex").path]
        for _ in 0..<50 {
            let (o, path) = decideSpawn(env: env, bundleURL: bundle, selfExecutable: me, budget: b)
            guard case .refused = o else { return XCTFail("expected refusal, got \(o)") }
            XCTAssertNil(path)
        }
        XCTAssertEqual(b.attemptsUsed, 0)

        // A real CLI: simulate the reconnect loop polling 1000× over ~17 minutes.
        let cli = try makeExec("texcli")
        var started = 0
        let t0 = Date()
        for i in 0..<1000 {
            let (o, _) = decideSpawn(env: ["TEX_BIN": cli], bundleURL: bundle, selfExecutable: me,
                                     budget: b, now: t0.addingTimeInterval(Double(i)))
            if o == .started { started += 1 }
        }
        XCTAssertEqual(started, 2, "at most one spawn plus one retry per launch")
    }
}

func XCTAssertRefused(_ v: SpawnGuard.Verdict, file: StaticString = #filePath, line: UInt = #line) {
    if case .ok(let p) = v { XCTFail("expected refusal, got ok(\(p))", file: file, line: line) }
}
