import AppKit
import Sparkle

/// In-app updates through Sparkle 2. Settings come from Info.plist (written by bundle.sh):
/// SUFeedURL, SUPublicEDKey, SUEnableAutomaticChecks, SUScheduledCheckInterval.
///
/// Sparkle only runs in a real Tex.app bundle that has a feed URL, in a release build, and
/// never during dev runs (`TEX_UI_DEMO`, `TEX_NO_UPDATES`, which safe-run.sh sets).
/// Updating replaces Tex.app only: a running texd keeps its shells (see `AppModel.daemonOutdated`).
final class Updater: NSObject, NSMenuItemValidation {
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
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var canCheckForUpdates: Bool { controller?.updater.canCheckForUpdates ?? false }

    @objc func checkForUpdates(_ sender: Any?) { controller?.checkForUpdates(sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(checkForUpdates(_:)) ? canCheckForUpdates : true
    }

    /// A "Check for Updates…" item wired to the shared updater (disabled when Sparkle is off).
    static func menuItem() -> NSMenuItem {
        let i = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates(_:)), keyEquivalent: "")
        i.target = shared
        i.isEnabled = shared.canCheckForUpdates
        return i
    }
}
