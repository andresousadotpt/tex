import AppKit
import Sparkle

/// In-app updates through Sparkle 2. Settings come from Info.plist (written by bundle.sh):
/// SUFeedURL, SUPublicEDKey, SUEnableAutomaticChecks, SUScheduledCheckInterval.
///
/// Sparkle only runs in a real Tex.app bundle that has a feed URL, in a release build, and
/// never during dev runs (`TEX_UI_DEMO`, `TEX_NO_UPDATES`, which safe-run.sh sets).
/// Updating replaces Tex.app only: a running texd keeps its shells (see `AppModel.daemonOutdated`).
final class Updater: NSObject, NSMenuItemValidation, SPUUpdaterDelegate {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?

    static func isEnabled(env: [String: String] = ProcessInfo.processInfo.environment,
                          bundle: Bundle = .main) -> Bool {
        #if DEBUG
        return false
        #else
        if env["TEX_UI_DEMO"] != nil || env["TEX_NO_UPDATES"] != nil { return false }
        guard bundle.bundleURL.pathExtension == "app",
              let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String, !feed.isEmpty
        else { return false }
        return true
        #endif
    }

    func start() {
        guard controller == nil, Self.isEnabled() else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    var canCheckForUpdates: Bool { controller?.updater.canCheckForUpdates ?? false }

    /// True when Sparkle is running (release `.app` with a feed, not a dev run).
    var isAvailable: Bool { controller != nil }

    /// Sparkle's user default that overrides Info.plist `SUEnableAutomaticChecks`.
    static let automaticChecksKey = "SUEnableAutomaticChecks"

    /// Whether Sparkle checks the feed on its schedule. Sparkle persists this itself
    /// (UserDefaults `SUEnableAutomaticChecks`); without a running updater we write the same key.
    var automaticallyChecks: Bool {
        get {
            if let u = controller?.updater { return u.automaticallyChecksForUpdates }
            return UserDefaults.standard.object(forKey: Self.automaticChecksKey) as? Bool ?? true
        }
        set {
            if let u = controller?.updater { u.automaticallyChecksForUpdates = newValue }
            else { UserDefaults.standard.set(newValue, forKey: Self.automaticChecksKey) }
        }
    }

    var lastCheckDate: Date? {
        [controller?.updater.lastUpdateCheckDate, lastQuietCheckDate].compactMap { $0 }.max()
    }

    @objc func checkForUpdates(_ sender: Any?) { controller?.checkForUpdates(sender) }

    /// Outcome of a quiet check from Settings.
    enum CheckResult: Equatable {
        case upToDate
        case available(String)
        case failed
    }

    private var pendingCheck: ((CheckResult) -> Void)?
    private var probeResult: CheckResult?
    /// When the last quiet check finished. Sparkle's probe may not move `lastUpdateCheckDate`.
    private(set) var lastQuietCheckDate: Date?

    /// Checks the feed without Sparkle's "You're up to date" alert. When an update exists,
    /// Sparkle's normal update window opens so the user can install it.
    func checkQuietly(_ completion: @escaping (CheckResult) -> Void) {
        guard let updater = controller?.updater, updater.canCheckForUpdates, pendingCheck == nil else { return }
        pendingCheck = completion
        probeResult = nil
        updater.checkForUpdateInformation()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        probeResult = .available(item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        if probeResult == nil { probeResult = .upToDate }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard updateCheck == .updateInformation, let done = pendingCheck else { return }
        pendingCheck = nil
        let result = probeResult ?? (error == nil ? .upToDate : .failed)
        probeResult = nil
        lastQuietCheckDate = Date()
        done(result)
        if case .available = result {
            // Show Sparkle's window for the update once the probe session has ended.
            DispatchQueue.main.async { [weak self] in self?.controller?.checkForUpdates(nil) }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(checkForUpdates(_:)) ? canCheckForUpdates : true
    }

    /// A "Check for Updates…" item wired to the shared updater (disabled when Sparkle is off).
    static func menuItem() -> NSMenuItem {
        let i = ShortcutStore.shared.menuItem("check-updates") // ⇧⌘U, as in Rex
        i.target = shared
        i.isEnabled = shared.canCheckForUpdates
        return i
    }
}
