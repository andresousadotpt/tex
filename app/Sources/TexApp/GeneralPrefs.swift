import AppKit
import ServiceManagement

/// Where Tex shows its icon: Settings › General › "Show app icon".
/// There is no option without both, so Tex always keeps a Dock icon or a menu bar item.
enum AppIconVisibility: String, CaseIterable, Identifiable {
    case dockAndMenuBar, dockOnly, menuBarOnly
    var id: String { rawValue }

    var title: String {
        switch self {
        case .dockAndMenuBar: return "Dock and menu bar"
        case .dockOnly: return "Dock only"
        case .menuBarOnly: return "Menu bar only"
        }
    }

    var showsStatusItem: Bool { self != .dockOnly }

    /// With "Menu bar only" the Dock icon is hidden only while every Tex window is closed.
    func activationPolicy(hasWindows: Bool) -> NSApplication.ActivationPolicy {
        self == .menuBarOnly && !hasWindows ? .accessory : .regular
    }
}

/// Persistent General settings (UserDefaults) and their migration.
enum GeneralPrefs {
    static let appIconKey = "general.appIcon"
    static let showWindowAtLaunchKey = "general.showWindowAtLaunch"
    /// Pre-picker "Show in menu bar" toggle; `false` migrates to "Dock only".
    static let legacyShowMenuBarKey = "showMenuBar"

    static func appIcon(_ d: UserDefaults = .standard) -> AppIconVisibility {
        d.string(forKey: appIconKey).flatMap(AppIconVisibility.init(rawValue:)) ?? .dockAndMenuBar
    }

    static func showWindowAtLaunch(_ d: UserDefaults = .standard) -> Bool {
        d.object(forKey: showWindowAtLaunchKey) as? Bool ?? true
    }

    /// Moves the old `showMenuBar` toggle to `general.appIcon` once.
    static func migrate(_ d: UserDefaults = .standard) {
        guard let old = d.object(forKey: legacyShowMenuBarKey) as? Bool else { return }
        if d.string(forKey: appIconKey) == nil, !old {
            d.set(AppIconVisibility.dockOnly.rawValue, forKey: appIconKey)
        }
        d.removeObject(forKey: legacyShowMenuBarKey)
    }
}

/// "Open Tex at login" through `SMAppService.mainApp`. Only offered when running from a
/// real `.app` bundle, so dev runs and tests never register a login item.
enum LoginItem {
    enum State: Equatable { case enabled, disabled, requiresApproval, unavailable }

    static func isSupported(bundle: Bundle = .main) -> Bool {
        bundle.bundleURL.pathExtension == "app" && bundle.bundleIdentifier != nil
    }

    static func state(for status: SMAppService.Status) -> State {
        switch status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .disabled
        }
    }

    static var state: State {
        isSupported() ? state(for: SMAppService.mainApp.status) : .unavailable
    }

    static func setEnabled(_ on: Bool) throws {
        guard isSupported() else { return }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
