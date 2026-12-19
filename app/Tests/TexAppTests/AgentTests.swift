import XCTest
@testable import TexApp

final class AgentTests: XCTestCase {
    func testDetectsFromTitle() {
        XCTAssertEqual(Agent.detect(title: "✳ Claude Code", command: ["/bin/zsh"]), .claude)
        XCTAssertEqual(Agent.detect(title: "✶ Fix the sidebar rows", command: ["/bin/zsh"]), .claude)
        XCTAssertEqual(Agent.detect(title: "◑ Fix the sidebar rows", command: ["/bin/zsh"]), .claude)
        XCTAssertEqual(Agent.detect(title: "claude ~/repos/x", command: ["/bin/zsh"]), .claude)
        XCTAssertEqual(Agent.detect(title: "OC | Refactor parser", command: ["/bin/zsh"]), .opencode)
        XCTAssertEqual(Agent.detect(title: "opencode", command: ["/bin/zsh"]), .opencode)
        XCTAssertEqual(Agent.detect(title: "◇  Ready (repo)", command: ["/bin/zsh"]), .gemini)
        XCTAssertEqual(Agent.detect(title: "codex ~/repos/x", command: ["/bin/zsh"]), .codex)
    }

    func testDetectsFromCommand() {
        XCTAssertEqual(Agent.detect(title: "", command: ["/opt/homebrew/bin/claude"]), .claude)
        XCTAssertEqual(Agent.detect(title: "", command: ["npx", "@openai/codex"]), .codex)
    }

    func testShellsAreNotAgents() {
        XCTAssertNil(Agent.detect(title: "zsh ~/repos/x", command: ["/bin/zsh"]))
        XCTAssertNil(Agent.detect(title: "user@host:~", command: ["/bin/zsh"]))
        XCTAssertNil(Agent.detect(title: "· building", command: ["/bin/zsh"]))
        XCTAssertNil(Agent.detect(title: "vim notes.md", command: ["/bin/zsh"]))
    }

    func testCleanTitleStripsSpinner() {
        XCTAssertEqual(Agent.cleanTitle("✳ Claude Code"), "Claude Code")
        XCTAssertEqual(Agent.cleanTitle("◇  Ready (repo)"), "Ready (repo)")
        XCTAssertEqual(Agent.cleanTitle("~/repos"), "~/repos")
    }
}
