import Foundation

/// Claude Code's SessionStart hook that lets texd resume a Claude session in its pane after a
/// restart (PROTOCOL.md "Saving and restoring"). The helper `tex integrations install|uninstall
/// claude` edits Claude's settings.json; the app only reads that file to show the state.
enum ClaudeHook {
    /// Same marker as `claudehook.Marker` in the daemon.
    static let marker = "__internal agent-report claude"

    static func settingsURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = env["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("settings.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/settings.json")
    }

    static func isInstalled(settings: URL = settingsURL()) -> Bool {
        guard let data = try? Data(contentsOf: settings) else { return false }
        return String(decoding: data, as: UTF8.self).contains(marker)
    }

    /// Runs `tex integrations install|uninstall claude` with the helper binary, off the main
    /// thread. The helper is resolved and checked exactly like the daemon spawn (never this
    /// app's own executable, never PATH), and it is a one-shot command, not a daemon.
    static func set(installed: Bool, completion: @escaping @MainActor (String?) -> Void) {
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
            p.arguments = ["integrations", installed ? "install" : "uninstall", "claude"]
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
            Task { @MainActor in completion(failure) }
        }
    }
}
