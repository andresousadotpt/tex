import Foundation
import Darwin

/// Everything that decides whether the app may start a daemon process. Pure functions plus
/// a process-wide budget, so it can be unit-tested without launching anything.
///
/// History: the app once looked for `tex` next to its own executable; on a case-insensitive
/// filesystem that resolved to the app binary itself, which then spawned itself recursively.
/// Every rule here exists to make that impossible (PROTOCOL.md "Starting the daemon").
enum SpawnGuard {
    static let spawnedByKey = "TEX_SPAWNED_BY"

    /// Launch-time recursion guard: a process started by a tex spawn must never become the app.
    static func launchRefusal(env: [String: String]) -> String? {
        guard let by = env[spawnedByKey] else { return nil }
        return "Tex.app: refusing to start because \(spawnedByKey)=\(by) is set "
            + "(this process was started by a tex daemon spawn, not by the user)."
    }

    /// The only two places the daemon binary may come from: `$TEX_BIN`, else
    /// `Tex.app/Contents/Helpers/tex`. No sibling lookup, no PATH.
    static func candidatePath(env: [String: String], bundleURL: URL) -> String {
        if let p = env["TEX_BIN"], !p.isEmpty { return p }
        return bundleURL.appendingPathComponent("Contents/Helpers/tex").path
    }

    struct FileIdentity: Equatable {
        var realPath: String
        var device: UInt64
        var inode: UInt64
        var isRegular: Bool
        var isExecutable: Bool
    }

    static func identity(of path: String) -> FileIdentity? {
        guard let rp = realpath(path, nil) else { return nil }
        defer { free(rp) }
        let real = String(cString: rp)
        var st = stat()
        guard stat(real, &st) == 0 else { return nil }
        return FileIdentity(realPath: real, device: UInt64(st.st_dev), inode: UInt64(st.st_ino),
                            isRegular: (st.st_mode & S_IFMT) == S_IFREG,
                            isExecutable: access(real, X_OK) == 0)
    }

    enum Verdict: Equatable {
        case ok(String)          // resolved real path to execute
        case refused(String)     // human-readable reason
    }

    /// Refuses unless `candidate` is an existing regular executable that is provably not
    /// this app's own executable (by real path, case-insensitively, and by device+inode).
    static func validate(candidate: String, selfExecutable: String?,
                         identify: (String) -> FileIdentity? = identity(of:)) -> Verdict {
        guard let me = selfExecutable.flatMap(identify) else {
            return .refused("can’t identify the app’s own executable, so spawning is unsafe")
        }
        guard let c = identify(candidate) else { return .refused("no daemon binary at \(candidate)") }
        guard c.isRegular else { return .refused("\(candidate) is not a regular file") }
        guard c.isExecutable else { return .refused("\(candidate) is not executable") }
        if c.realPath == me.realPath
            || c.realPath.lowercased() == me.realPath.lowercased()
            || (c.device == me.device && c.inode == me.inode) {
            return .refused("\(candidate) is the Tex app itself, not the tex CLI")
        }
        return .ok(c.realPath)
    }

    /// Environment for the spawned `tex daemon`.
    static func childEnvironment(_ env: [String: String]) -> [String: String] {
        var e = env
        e[spawnedByKey] = "app"
        // A throwaway socket gets a throwaway log, so tests never touch the real texd.log.
        if let sock = e["TEX_SOCKET"], !sock.isEmpty, (e["TEX_LOG"] ?? "").isEmpty {
            e["TEX_LOG"] = sock + ".log"
        }
        return e
    }
}

/// Process-wide spawn budget: one spawn per app launch, plus at most one retry at least
/// `retryDelay` seconds after the first. After that the app shows an error state.
final class SpawnBudget: @unchecked Sendable {
    static let shared = SpawnBudget()

    let maxAttempts: Int
    let retryDelay: TimeInterval
    private let lock = NSLock()
    private var attempts = 0
    private var last: Date?

    init(maxAttempts: Int = 2, retryDelay: TimeInterval = 5) {
        self.maxAttempts = maxAttempts
        self.retryDelay = retryDelay
    }

    var attemptsUsed: Int { lock.lock(); defer { lock.unlock() }; return attempts }
    var exhausted: Bool { lock.lock(); defer { lock.unlock() }; return attempts >= maxAttempts }

    /// Returns true (and records the attempt) if a spawn is allowed right now.
    func tryConsume(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if attempts >= maxAttempts { return false }
        if let last, now.timeIntervalSince(last) < retryDelay { return false }
        attempts += 1
        last = now
        return true
    }
}

enum SpawnOutcome: Equatable {
    case started
    case refused(String)
    case notNow            // budget says wait (retry window not reached)
    case exhausted         // budget used up for this launch
    case failed(String)
}

/// Full decision: validate first (never consumes budget on a bad binary), then budget.
func decideSpawn(env: [String: String], bundleURL: URL, selfExecutable: String?,
                 budget: SpawnBudget, now: Date = Date(),
                 identify: (String) -> SpawnGuard.FileIdentity? = SpawnGuard.identity(of:)) -> (SpawnOutcome, String?) {
    if budget.exhausted { return (.exhausted, nil) }
    let cand = SpawnGuard.candidatePath(env: env, bundleURL: bundleURL)
    switch SpawnGuard.validate(candidate: cand, selfExecutable: selfExecutable, identify: identify) {
    case .refused(let why):
        return (.refused(why), nil)
    case .ok(let path):
        return budget.tryConsume(now: now) ? (.started, path) : (budget.exhausted ? .exhausted : .notNow, nil)
    }
}
