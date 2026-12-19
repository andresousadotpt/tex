import XCTest
@testable import TexApp

final class AgentHookTests: XCTestCase {
    func testSettingsURLHonoursClaudeConfigDir() {
        let claude = AgentHook(.claude)!, codex = AgentHook(.codex)!
        XCTAssertEqual(claude.fileURL(env: ["CLAUDE_CONFIG_DIR": "/tmp/cfg"]).path, "/tmp/cfg/settings.json")
        XCTAssertTrue(claude.fileURL(env: [:]).path.hasSuffix("/.claude/settings.json"))
        XCTAssertEqual(codex.fileURL(env: ["CODEX_HOME": "/tmp/cx"]).path, "/tmp/cx/hooks.json")
        XCTAssertTrue(codex.fileURL(env: [:]).path.hasSuffix("/.codex/hooks.json"))
        let oc = AgentHook(.opencode)!
        XCTAssertEqual(oc.fileURL(env: ["OPENCODE_CONFIG_DIR": "/tmp/oc"]).path, "/tmp/oc/plugins/tex/tui.ts")
        XCTAssertEqual(oc.fileURL(env: ["XDG_CONFIG_HOME": "/tmp/x"]).path, "/tmp/x/opencode/plugins/tex/tui.ts")
        XCTAssertTrue(oc.fileURL(env: [:]).path.hasSuffix("/.config/opencode/plugins/tex/tui.ts"))
        XCTAssertNil(AgentHook(.gemini))
    }

    func testIsInstalledLooksForTheMarker() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let claude = AgentHook(.claude)!, codex = AgentHook(.codex)!
        XCTAssertFalse(claude.isInstalled(file: file))
        try Data(#"{"hooks":{}}"#.utf8).write(to: file)
        XCTAssertFalse(claude.isInstalled(file: file))
        try Data(#"{"hooks":{"SessionStart":[{"hooks":[{"command":"x tex __internal agent-report claude"}]}]}}"#.utf8).write(to: file)
        XCTAssertTrue(claude.isInstalled(file: file))
        XCTAssertFalse(codex.isInstalled(file: file))
    }
}

final class AgentIntegrationsTests: XCTestCase {
    func testOnByDefault() {
        let d = UserDefaults(suiteName: "AgentIntegrationsTests-\(UUID().uuidString)")!
        XCTAssertTrue(AgentIntegrations.isEnabled(d))
        d.set(false, forKey: AgentIntegrations.enabledKey)
        XCTAssertFalse(AgentIntegrations.isEnabled(d))
    }

    func testNeverEditsAgentSettingsOutsideARealApp() {
        XCTAssertFalse(AgentIntegrations.mayEditAgentSettings(), "tests must never write ~/.claude")
        XCTAssertFalse(AgentIntegrations.mayEditAgentSettings(env: ["TEX_UI_DEMO": "split"]))
    }

    func testClaudeIsAvailableWhenItsConfigDirExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertFalse(AgentIntegrations.isAvailable(.claude, env: ["CLAUDE_CONFIG_DIR": dir.path]))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertTrue(AgentIntegrations.isAvailable(.claude, env: ["CLAUDE_CONFIG_DIR": dir.path]))
        XCTAssertFalse(AgentIntegrations.isAvailable(.gemini, env: [:]))
    }
}
