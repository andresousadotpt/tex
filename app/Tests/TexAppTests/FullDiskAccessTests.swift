import Darwin
import XCTest
@testable import TexApp

final class FullDiskAccessTests: XCTestCase {
    private typealias S = FullDiskAccess.Status

    private func decide(_ results: [String: FullDiskAccess.ProbeResult], order: [String] = ["a", "b", "c"]) -> (S, [String]) {
        var probed: [String] = []
        let s = FullDiskAccess.decide(order) { path in
            probed.append(path)
            return results[path] ?? .missing
        }
        return (s, probed)
    }

    func testOpenedMeansGranted() {
        XCTAssertEqual(decide(["a": .opened]).0, .granted)
    }

    func testDeniedMeansNotGranted() {
        XCTAssertEqual(decide(["a": .denied]).0, .notGranted)
    }

    func testMissingFallsThroughToNextCandidate() {
        let (s, probed) = decide(["a": .missing, "b": .otherError, "c": .denied])
        XCTAssertEqual(s, .notGranted)
        XCTAssertEqual(probed, ["a", "b", "c"])
    }

    func testFirstConclusiveAnswerWinsAndStopsProbing() {
        let (s, probed) = decide(["a": .missing, "b": .opened, "c": .denied])
        XCTAssertEqual(s, .granted)
        XCTAssertEqual(probed, ["a", "b"])
    }

    func testAllMissingIsUnknown() {
        XCTAssertEqual(decide([:]).0, .unknown)
        XCTAssertEqual(FullDiskAccess.decide([]) { _ in .opened }, .unknown)
    }

    func testErrnoClassification() {
        XCTAssertEqual(FullDiskAccess.classify(errno: EPERM), .denied)
        XCTAssertEqual(FullDiskAccess.classify(errno: EACCES), .denied)
        XCTAssertEqual(FullDiskAccess.classify(errno: ENOENT), .missing)
        XCTAssertEqual(FullDiskAccess.classify(errno: ENOTDIR), .missing)
        XCTAssertEqual(FullDiskAccess.classify(errno: EIO), .otherError)
    }

    func testCandidatesUseGivenHome() {
        let c = FullDiskAccess.candidates(home: "/h")
        XCTAssertTrue(c.contains("/h/Library/Safari/Bookmarks.plist"))
        XCTAssertTrue(c.allSatisfy { !$0.contains("~") })
    }

    func testSettingsURLsTargetFullDiskAccess() {
        XCTAssertEqual(FullDiskAccess.settingsURLs.first?.absoluteString,
                       "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
        XCTAssertTrue(FullDiskAccess.settingsURLs.allSatisfy { $0.query == "Privacy_AllFiles" })
    }

    // MARK: onboarding decision

    private let release = FDAOnboarding.Environment(isDebugBuild: false, isDemo: false, forced: false)

    private func reason(_ s: S, seen: Bool = false, last: S? = nil,
                        env: FDAOnboarding.Environment? = nil) -> FDAOnboarding.Reason? {
        FDAOnboarding.reason(status: s, seen: seen, lastStatus: last, environment: env ?? release)
    }

    func testFirstRunShowsWhenNotGranted() {
        XCTAssertEqual(reason(.notGranted), .firstRun)
    }

    func testNotShownAfterDismissal() {
        XCTAssertNil(reason(.notGranted, seen: true))
        XCTAssertNil(reason(.notGranted, seen: true, last: .notGranted))
    }

    func testNeverShownWhenGrantedOrUnknown() {
        XCTAssertNil(reason(.granted))
        XCTAssertNil(reason(.unknown))
        XCTAssertNil(reason(.unknown, last: .granted))
    }

    func testRevokedShowsEvenAfterDismissal() {
        XCTAssertEqual(reason(.notGranted, seen: true, last: .granted), .revoked)
    }

    func testDebugAndDemoSuppress() {
        let debug = FDAOnboarding.Environment(isDebugBuild: true, isDemo: false, forced: false)
        let forced = FDAOnboarding.Environment(isDebugBuild: true, isDemo: false, forced: true)
        let demo = FDAOnboarding.Environment(isDebugBuild: false, isDemo: true, forced: true)
        XCTAssertNil(reason(.notGranted, env: debug))
        XCTAssertEqual(reason(.notGranted, env: forced), .firstRun)
        XCTAssertNil(reason(.notGranted, env: demo))
    }

    func testRecordedStatusKeepsLastKnownOnUnknown() {
        XCTAssertEqual(FDAOnboarding.statusToRecord(current: .unknown, previous: .granted), .granted)
        XCTAssertNil(FDAOnboarding.statusToRecord(current: .unknown, previous: nil))
        XCTAssertEqual(FDAOnboarding.statusToRecord(current: .notGranted, previous: .granted), .notGranted)
        XCTAssertEqual(FDAOnboarding.statusToRecord(current: .granted, previous: nil), .granted)
    }

    /// Revoked shows once: after recording notGranted, the next launch stays quiet.
    func testRevokedShowsOnlyOnce() {
        var last: S? = .granted
        var seen = true
        var shown = 0
        for _ in 0..<3 {
            if reason(.notGranted, seen: seen, last: last) != nil { shown += 1; seen = true }
            last = FDAOnboarding.statusToRecord(current: .notGranted, previous: last)
        }
        XCTAssertEqual(shown, 1)
    }
}
