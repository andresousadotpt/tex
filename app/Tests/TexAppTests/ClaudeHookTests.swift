import XCTest
@testable import TexApp

final class ClaudeHookTests: XCTestCase {
    func testSettingsURLHonoursClaudeConfigDir() {
        XCTAssertEqual(ClaudeHook.settingsURL(env: ["CLAUDE_CONFIG_DIR": "/tmp/cfg"]).path, "/tmp/cfg/settings.json")
        XCTAssertTrue(ClaudeHook.settingsURL(env: [:]).path.hasSuffix("/.claude/settings.json"))
    }

    func testIsInstalledLooksForTheMarker() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        XCTAssertFalse(ClaudeHook.isInstalled(settings: file))
        try Data(#"{"hooks":{}}"#.utf8).write(to: file)
        XCTAssertFalse(ClaudeHook.isInstalled(settings: file))
        try Data(#"{"hooks":{"SessionStart":[{"hooks":[{"command":"x tex __internal agent-report claude"}]}]}}"#.utf8).write(to: file)
        XCTAssertTrue(ClaudeHook.isInstalled(settings: file))
    }
}
