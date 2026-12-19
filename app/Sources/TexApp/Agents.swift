import SwiftUI

/// Coding agents (Claude Code, Codex, opencode, …) recognised from a pane's title or command,
/// so the sidebar can show the agent's badge instead of the generic `>_` like Rex does.
///
/// There is no foreground-process field in the protocol, so this is a heuristic over what
/// the agent puts in the terminal title (OSC 0/2) and the argv the pane was started with.
enum Agent: CaseIterable, Equatable {
    case claude, codex, opencode, gemini, cursor, copilot, amp, aider, goose, crush, qwen, droid

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "opencode"
        case .gemini: return "Gemini"
        case .cursor: return "Cursor Agent"
        case .copilot: return "Copilot"
        case .amp: return "Amp"
        case .aider: return "Aider"
        case .goose: return "Goose"
        case .crush: return "Crush"
        case .qwen: return "Qwen Code"
        case .droid: return "Droid"
        }
    }

    /// Words that identify the agent in a title or as an executable name.
    fileprivate var keywords: [String] {
        switch self {
        case .claude: return ["claude", "claude-code"]
        case .codex: return ["codex"]
        case .opencode: return ["opencode"]
        case .gemini: return ["gemini"]
        case .cursor: return ["cursor-agent"]
        case .copilot: return ["copilot"]
        case .amp: return ["amp"]
        case .aider: return ["aider"]
        case .goose: return ["goose"]
        case .crush: return ["crush"]
        case .qwen: return ["qwen"]
        case .droid: return ["droid"]
        }
    }

    /// Badge glyph and colours. Original marks, not the vendors' logos.
    var glyph: String {
        switch self {
        case .claude: return "✳"
        case .codex: return "◎"
        case .opencode: return "oc"
        case .gemini: return "✦"
        case .cursor: return "◆"
        case .copilot: return "◉"
        case .amp: return "∿"
        case .aider: return "ai"
        case .goose: return "g"
        case .crush: return "♥"
        case .qwen: return "q"
        case .droid: return "d"
        }
    }

    var background: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(white: 0.92)
        case .opencode: return Color(white: 0.16)
        case .gemini: return Color(red: 0.30, green: 0.45, blue: 0.95)
        case .cursor: return Color(white: 0.10)
        case .copilot: return Color(red: 0.42, green: 0.30, blue: 0.85)
        case .amp: return Color(red: 0.93, green: 0.30, blue: 0.25)
        case .aider: return Color(red: 0.18, green: 0.62, blue: 0.38)
        case .goose: return Color(white: 0.85)
        case .crush: return Color(red: 0.85, green: 0.30, blue: 0.60)
        case .qwen: return Color(red: 0.38, green: 0.32, blue: 0.90)
        case .droid: return Color(red: 0.95, green: 0.55, blue: 0.15)
        }
    }

    var foreground: Color {
        switch self {
        case .codex, .goose: return Color(white: 0.08)
        default: return .white
        }
    }

    // MARK: detection

    /// Claude Code's title spinner frames ("✳ Claude Code", "✶ Fix the sidebar"). Newer
    /// versions spin a half-filled circle while working ("◑ Fix the sidebar").
    private static let claudeSpinner: Set<Character> = ["·", "✢", "✳", "✶", "✻", "✽", "*", "◐", "◓", "◑", "◒"]
    /// Gemini CLI's status prefixes ("◇  Ready (repo)", "✦  Working… (repo)").
    private static let geminiStatus: Set<Character> = ["◇", "✦", "✋"]

    /// Detects the agent from an OSC title and the pane's argv.
    static func detect(title: String, command: [String]) -> Agent? {
        let t = title.trimmingCharacters(in: .whitespaces)
        if let first = t.first, t.dropFirst().first == " " {
            if claudeSpinner.contains(first), first != "·" && first != "*" || t.lowercased().contains("claude") {
                return .claude
            }
            if geminiStatus.contains(first) { return .gemini }
        }
        let lower = t.lowercased()
        if lower.hasPrefix("oc | ") || lower == "oc" { return .opencode }
        if lower.hasPrefix("cursor agent") { return .cursor }
        // The title's first word, the shell's fallback "<process> <cwd>" included.
        let firstWord = cleanTitle(t).lowercased().split(whereSeparator: { $0 == " " || $0 == ":" }).first.map(String.init) ?? ""
        if let a = byName(firstWord) { return a }
        if lower.contains("claude code") { return .claude }
        if lower.contains("gemini cli") { return .gemini }
        // `tex new -- claude …`, or `npx @openai/codex`: look at the argv words.
        for arg in command.prefix(3) {
            let base = (arg as NSString).lastPathComponent.lowercased()
            if let a = byName(base) { return a }
            if let slash = base.lastIndex(of: "/"), let a = byName(String(base[base.index(after: slash)...])) { return a }
        }
        return nil
    }

    private static func byName(_ word: String) -> Agent? {
        guard !word.isEmpty else { return nil }
        return allCases.first { $0.keywords.contains(word) }
    }

    /// The title without the agent's leading spinner/status glyph: "✳ Claude Code" → "Claude Code".
    static func cleanTitle(_ title: String) -> String {
        var s = Substring(title)
        while let c = s.first, !c.isLetter, !c.isNumber, !"~/([".contains(c) {
            s = s.dropFirst()
        }
        let out = s.trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? title : out
    }
}

extension Pane {
    /// The coding agent this pane runs, if one is recognised.
    var agent: Agent? { isRunning ? Agent.detect(title: title, command: command) : nil }

    /// `label`, minus the agent's spinner glyph. A user-given name is shown as is.
    var agentLabel: String {
        if name != nil || agent == nil { return label }
        return Agent.cleanTitle(label)
    }
}

/// 16×16 badge for a pane row: the agent's mark, or nil for a plain shell.
struct AgentBadge: View {
    let agent: Agent

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(agent.background)
            Text(agent.glyph)
                .font(.system(size: agent.glyph.count > 1 ? 7.5 : 10,
                              weight: .bold,
                              design: agent.glyph.count > 1 ? .monospaced : .default))
                .foregroundStyle(agent.foreground)
        }
        .frame(width: 16, height: 16)
        .help(agent.displayName)
    }
}
