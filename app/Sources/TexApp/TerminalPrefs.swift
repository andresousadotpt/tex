import AppKit

/// Terminal behaviour settings (Settings › Terminal: keyboard, selection, new sessions), stored
/// in UserDefaults under Rex-style keys. Readers take a `UserDefaults` so tests use a suite.
enum TerminalPrefs {
    static let changed = Notification.Name("TexTerminalPrefsChanged")

    enum Key {
        static let optionKey = "terminalOptionKeyBehavior"
        /// Pre-Rex key ("characters" / "meta" / "leftMeta"); read once as a fallback.
        static let legacyOptionKey = "optionKey"
        static let copyOnSelection = "terminalCopyOnSelection"
        static let defaultDirectory = "terminalDefaultDirectory"
        static let shell = "terminalShell"
    }

    // MARK: option key

    /// What ⌥ does in a pane: compose macOS characters (å, ∫), or act as Alt (ESC prefix) on
    /// both keys or only on the left or right one, so the other still composes.
    enum OptionKey: String, CaseIterable, Identifiable {
        case composesText, actsAsAlt, leftActsAsAlt, rightActsAsAlt
        var id: String { rawValue }
        var label: String {
            switch self {
            case .composesText: return "Composes characters"
            case .actsAsAlt: return "Acts as Alt"
            case .leftActsAsAlt: return "Left acts as Alt"
            case .rightActsAsAlt: return "Right acts as Alt"
            }
        }

        /// Maps the pre-Rex stored values.
        init?(legacy: String) {
            switch legacy {
            case "characters": self = .composesText
            case "meta": self = .actsAsAlt
            case "leftMeta": self = .leftActsAsAlt
            default: return nil
            }
        }
    }

    /// Device-dependent modifier bits (IOKit `NX_DEVICELALTKEYMASK` / `NX_DEVICERALTKEYMASK`).
    static let leftAltMask: UInt = 0x20
    static let rightAltMask: UInt = 0x40

    static func optionKey(in d: UserDefaults) -> OptionKey {
        if let v = d.string(forKey: Key.optionKey).flatMap(OptionKey.init(rawValue:)) { return v }
        return d.string(forKey: Key.legacyOptionKey).flatMap(OptionKey.init(legacy:)) ?? .composesText
    }

    static func setOptionKey(_ v: OptionKey, in d: UserDefaults) {
        d.set(v.rawValue, forKey: Key.optionKey)
        d.removeObject(forKey: Key.legacyOptionKey)
    }

    static var optionKey: OptionKey {
        get { optionKey(in: .standard) }
        set { setOptionKey(newValue, in: .standard); post() }
    }

    /// Whether ⌥ in these flags acts as Alt under `behavior`. With neither side bit set
    /// (synthetic events), a pressed ⌥ counts as both keys.
    static func optionActsAsAlt(_ behavior: OptionKey, flags: NSEvent.ModifierFlags) -> Bool {
        guard flags.contains(.option) else { return false }
        let raw = flags.rawValue
        var left = raw & leftAltMask != 0, right = raw & rightAltMask != 0
        if !left && !right { left = true; right = true }
        switch behavior {
        case .composesText: return false
        case .actsAsAlt: return true
        case .leftActsAsAlt: return left
        case .rightActsAsAlt: return right
        }
    }

    /// Whether ⌥ acts as Alt (Meta) for this event.
    static func optionIsMeta(_ e: NSEvent) -> Bool { optionActsAsAlt(optionKey, flags: e.modifierFlags) }

    // MARK: selection

    /// Copy text to the clipboard as soon as a mouse selection ends. Default off.
    static var copyOnSelection: Bool {
        get { UserDefaults.standard.bool(forKey: Key.copyOnSelection) }
        set { UserDefaults.standard.set(newValue, forKey: Key.copyOnSelection); post() }
    }

    // MARK: new sessions

    /// Folder new sessions start in, as typed ("~" allowed). Empty means the daemon's default (`$HOME`).
    static var defaultDirectory: String {
        get { UserDefaults.standard.string(forKey: Key.defaultDirectory) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Key.defaultDirectory); post() }
    }

    /// Command new terminals run, as typed. Empty means the daemon's default (`$SHELL -l`).
    static var shell: String {
        get { UserDefaults.standard.string(forKey: Key.shell) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Key.shell); post() }
    }

    /// `cwd` for a new session: the configured folder if it exists, else nil (daemon default).
    static func sessionDirectory(in d: UserDefaults = .standard,
                                 isDirectory: (String) -> Bool = TerminalPrefs.isDirectory) -> String? {
        let raw = (d.string(forKey: Key.defaultDirectory) ?? "").trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        let path = (raw as NSString).expandingTildeInPath
        return isDirectory(path) ? path : nil
    }

    /// `command` (argv) for a new terminal, or nil for the daemon's default login shell.
    static func shellCommand(in d: UserDefaults = .standard) -> [String]? {
        let argv = splitCommand(d.string(forKey: Key.shell) ?? "")
        guard var argv, !argv.isEmpty else { return nil }
        argv[0] = (argv[0] as NSString).expandingTildeInPath
        return argv
    }

    /// Splits a command line into argv: whitespace separates, '…' and "…" group, \ escapes.
    /// Returns nil for an unterminated quote.
    static func splitCommand(_ s: String) -> [String]? {
        var out: [String] = [], cur = "", inArg = false
        var quote: Character? = nil, escape = false
        for ch in s {
            if escape { cur.append(ch); escape = false; inArg = true; continue }
            if let q = quote {
                if ch == q { quote = nil }
                else if ch == "\\" && q == "\"" { escape = true }
                else { cur.append(ch) }
                continue
            }
            switch ch {
            case "\\": escape = true; inArg = true
            case "'", "\"": quote = ch; inArg = true
            case " ", "\t", "\n":
                if inArg { out.append(cur); cur = ""; inArg = false }
            default: cur.append(ch); inArg = true
            }
        }
        if quote != nil || escape { return nil }
        if inArg { out.append(cur) }
        return out
    }

    static func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    private static func post() { NotificationCenter.default.post(name: changed, object: nil) }
}
