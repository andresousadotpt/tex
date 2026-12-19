import Foundation

/// Settings › Integrations › "Integrate with available agents" (Rex's Integrations page).
/// On by default: tex installs its session hook for every supported agent found on this Mac,
/// so texd can resume the agent's conversation in its tab after a restart (PROTOCOL.md
/// "Saving and restoring"). Turning it off removes the hooks and stops installing them.
enum AgentIntegrations {
    static let enabledKey = "integrations.agents"

    /// Agents tex has an integration for. Shown as glyphs on the Integrations page.
    static let supported: [Agent] = [.claude, .codex, .opencode]

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Whether the agent is set up on this Mac (its config directory exists).
    static func isAvailable(_ agent: Agent, env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let hook = AgentHook(agent) else { return false }
        var isDir: ObjCBool = false
        let dir = hook.configDir(env: env).path
        return FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) && isDir.boolValue
    }

    static func isInstalled(_ agent: Agent) -> Bool {
        AgentHook(agent)?.isInstalled() ?? false
    }

    /// Hooks are only written by a real Tex.app, never by dev runs, demos or tests, which
    /// share the user's HOME.
    static func mayEditAgentSettings(bundle: Bundle = .main,
                                     env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        LoginItem.isSupported(bundle: bundle) && env["TEX_UI_DEMO"] == nil
            && env["XCTestConfigurationFilePath"] == nil && env["TEX_NO_INTEGRATIONS"] == nil
    }

    /// At launch: install missing hooks for available agents while the setting is on.
    static func syncAtLaunch() {
        guard mayEditAgentSettings(), isEnabled() else { return }
        for agent in supported where isAvailable(agent) && !isInstalled(agent) {
            install(agent, true) { failure in
                if let failure { NSLog("tex: \(agent.displayName) integration: \(failure)") }
            }
        }
    }

    /// The toggle: remember the choice and install or remove the hooks of available agents.
    static func setEnabled(_ on: Bool, completion: @escaping @MainActor (String?) -> Void) {
        UserDefaults.standard.set(on, forKey: enabledKey)
        guard mayEditAgentSettings() else {
            Task { @MainActor in completion(on ? "Integrations are only installed by Tex.app, not by development builds." : nil) }
            return
        }
        let agents = supported.filter { on ? isAvailable($0) : isInstalled($0) }
        guard !agents.isEmpty else { Task { @MainActor in completion(nil) }; return }
        var failures: [String] = []
        var left = agents.count
        for agent in agents {
            install(agent, on) { failure in
                if let failure { failures.append("\(agent.displayName): \(failure)") }
                left -= 1
                if left == 0 { completion(failures.isEmpty ? nil : failures.joined(separator: "; ")) }
            }
        }
    }

    private static func install(_ agent: Agent, _ on: Bool, completion: @escaping @MainActor (String?) -> Void) {
        guard let hook = AgentHook(agent) else { Task { @MainActor in completion(nil) }; return }
        hook.set(installed: on, completion: completion)
    }
}

/// An agent's hook file (same table as `agenthook.Targets` in the daemon): Claude Code's
/// settings.json, Codex's hooks.json, opencode's TUI plugin. The helper
/// `tex integrations install|uninstall <agent>` writes it; the app only reads it.
struct AgentHook {
    /// The agent name in `agent_report` and the CLI ("claude", "codex", "opencode").
    let name: String
    /// The agent's config directory: `env[envDir]` if set, else `defaultDir` under HOME
    /// (opencode: under `$XDG_CONFIG_HOME` when that is set). `file` is relative to it.
    let envDir: String, defaultDir: String, file: String

    init?(_ agent: Agent) {
        switch agent {
        case .claude: (name, envDir, defaultDir, file) = ("claude", "CLAUDE_CONFIG_DIR", ".claude", "settings.json")
        case .codex: (name, envDir, defaultDir, file) = ("codex", "CODEX_HOME", ".codex", "hooks.json")
        case .opencode: (name, envDir, defaultDir, file) = ("opencode", "OPENCODE_CONFIG_DIR", ".config/opencode", "plugins/tex/tui.ts")
        default: return nil
        }
    }

    /// Same marker as `agenthook.Marker` in the daemon.
    var marker: String { "__internal agent-report \(name)" }

    func configDir(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = env[envDir], !dir.isEmpty { return URL(fileURLWithPath: dir) }
        if name == "opencode", let xdg = env["XDG_CONFIG_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg).appendingPathComponent("opencode")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(defaultDir)
    }

    func fileURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        configDir(env: env).appendingPathComponent(file)
    }

    func isInstalled(file url: URL? = nil) -> Bool {
        guard let data = try? Data(contentsOf: url ?? fileURL()) else { return false }
        return String(decoding: data, as: UTF8.self).contains(marker)
    }

    /// Runs `tex integrations install|uninstall claude` with the helper binary, off the main
    /// thread. The helper is resolved and checked exactly like the daemon spawn (never this
    /// app's own executable, never PATH), and it is a one-shot command, not a daemon.
    func set(installed: Bool, completion: @escaping @MainActor (String?) -> Void) {
        let env = ProcessInfo.processInfo.environment
        let candidate = SpawnGuard.candidatePath(env: env, bundleURL: Bundle.main.bundleURL)
        let verdict = SpawnGuard.validate(candidate: candidate, selfExecutable: Bundle.main.executableURL?.path)
        guard case .ok(let path) = verdict else {
            if case .refused(let why) = verdict { Task { @MainActor in completion(why) } }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = ["integrations", installed ? "install" : "uninstall", name]
            p.environment = SpawnGuard.childEnvironment(env)
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            let errPipe = Pipe()
            p.standardError = errPipe
            var failure: String?
            do {
                try p.run()
                let err = errPipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if p.terminationStatus != 0 {
                    let msg = String(decoding: err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    failure = msg.isEmpty ? "tex exited with status \(p.terminationStatus)" : msg
                }
            } catch {
                failure = error.localizedDescription
            }
            let result = failure
            Task { @MainActor in completion(result) }
        }
    }
}
