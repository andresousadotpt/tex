import AppKit
import Darwin

/// Full Disk Access (TCC `kTCCServiceSystemPolicyAllFiles`).
///
/// macOS attributes file access by a process to its "responsible" app. Shells run under texd,
/// and texd is started by Tex.app, so protected-folder prompts name Tex and Tex's grant covers
/// them. If texd was started from another terminal (`tex daemon`), that terminal is responsible.
///
/// Apps can't grant themselves Full Disk Access; we can only check it and guide the user.
/// The check opens (and closes at once) a file that only a process with Full Disk Access can
/// open. Nothing is read.
enum FullDiskAccess {
    enum Status: String {
        case granted, notGranted, unknown
    }

    /// What happened when we tried to open one candidate file.
    enum ProbeResult: Equatable {
        case opened      // open(2) succeeded: we have access
        case denied      // EPERM / EACCES: TCC said no
        case missing     // ENOENT / ENOTDIR: try the next candidate
        case otherError  // anything else: inconclusive, try the next candidate
    }

    static let changed = Notification.Name("TexFullDiskAccessChanged")

    /// Files that TCC protects with Full Disk Access, in order. The system TCC.db exists on
    /// every Mac; the others cover setups where it can't be opened for unrelated reasons.
    static func candidates(home: String = NSHomeDirectory()) -> [String] {
        [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Safari/Bookmarks.plist",
            home + "/Library/Safari/CloudTabs.db",
        ]
    }

    /// The decision, separate from the file system so tests can drive it. Probes candidates
    /// lazily: the first conclusive answer wins; if none is conclusive the status is unknown.
    static func decide(_ candidates: [String], probe: (String) -> ProbeResult) -> Status {
        for path in candidates {
            switch probe(path) {
            case .opened: return .granted
            case .denied: return .notGranted
            case .missing, .otherError: continue
            }
        }
        return .unknown
    }

    static var status: Status { decide(candidates(), probe: probe) }

    /// Opens `path` read-only and closes it straight away. Never reads.
    static func probe(_ path: String) -> ProbeResult {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if fd >= 0 {
            close(fd)
            return .opened
        }
        return classify(errno: errno)
    }

    static func classify(errno e: Int32) -> ProbeResult {
        switch e {
        case EPERM, EACCES: return .denied
        case ENOENT, ENOTDIR: return .missing
        default: return .otherError
        }
    }

    // MARK: System Settings

    /// Privacy & Security → Full Disk Access. The modern extension id first (macOS 13+), then the
    /// legacy pane id, which System Settings still maps to the same extension. Both use the
    /// `Privacy_AllFiles` anchor from the extension's TCCServiceList.plist.
    static let settingsURLs: [URL] = [
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!,
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!,
    ]

    @discardableResult
    static func openSettings() -> Bool {
        settingsURLs.contains { NSWorkspace.shared.open($0) }
    }

    static let systemSettingsBundleID = "com.apple.systempreferences"

    static var systemSettingsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: systemSettingsBundleID).isEmpty
    }

    /// Frame (Cocoa coordinates) of System Settings' largest on-screen window, if any.
    /// Window bounds and owner PIDs need no Screen Recording permission (titles would).
    static func systemSettingsFrame() -> NSRect? {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: systemSettingsBundleID)
            .map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return nil }
        var best: CGRect?
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  (w[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict),
                  r.width > 200, r.height > 200
            else { continue }
            if best == nil || r.width * r.height > best!.width * best!.height { best = r }
        }
        guard let r = best, let primary = NSScreen.screens.first else { return nil }
        // CG window bounds have a top-left origin on the primary screen.
        return NSRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
    }
}

/// When to show the Full Disk Access onboarding step. Pure, so tests can cover it.
enum FDAOnboarding {
    enum Reason: Equatable {
        case firstRun  // never asked
        case revoked   // was granted at an earlier launch, isn't now
    }

    /// UserDefaults keys. `seenKey` is set once the user has answered (or closed) the step.
    static let seenKey = "onboarding.fda.v1"
    static let lastStatusKey = "onboarding.fda.lastStatus"

    struct Environment {
        var isDebugBuild: Bool
        var isDemo: Bool      // TEX_UI_DEMO is set
        var forced: Bool      // TEX_FDA_ONBOARDING=1: show even in debug builds
    }

    static var currentEnvironment: Environment {
        let env = ProcessInfo.processInfo.environment
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        return Environment(isDebugBuild: debug, isDemo: env["TEX_UI_DEMO"] != nil,
                           forced: env["TEX_FDA_ONBOARDING"] == "1")
    }

    /// Decides whether to show the step. `lastStatus` is the status recorded at the previous launch.
    static func reason(status: FullDiskAccess.Status, seen: Bool, lastStatus: FullDiskAccess.Status?,
                       environment: Environment) -> Reason? {
        if environment.isDemo { return nil }
        if environment.isDebugBuild && !environment.forced { return nil }
        guard status == .notGranted else { return nil }
        if lastStatus == .granted { return .revoked }
        return seen ? nil : .firstRun
    }

    /// Status to record for next launch. `unknown` keeps what we had, so one inconclusive check
    /// doesn't erase a known grant.
    static func statusToRecord(current: FullDiskAccess.Status, previous: FullDiskAccess.Status?) -> FullDiskAccess.Status? {
        current == .unknown ? previous : current
    }

    /// Call once at launch. Records the status and shows the step if needed.
    static func showIfNeeded(defaults: UserDefaults = .standard) {
        let status = FullDiskAccess.status
        let last = defaults.string(forKey: lastStatusKey).flatMap(FullDiskAccess.Status.init(rawValue:))
        let why = reason(status: status, seen: defaults.bool(forKey: seenKey), lastStatus: last,
                         environment: currentEnvironment)
        if let record = statusToRecord(current: status, previous: last) {
            defaults.set(record.rawValue, forKey: lastStatusKey)
        }
        if let why { FDAOnboardingWindowController.present(reason: why) }
    }

    static func markSeen(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: seenKey)
    }
}
