import AppKit
import Carbon.HIToolbox

/// One key plus modifiers, stored the way `NSMenuItem` wants it: `key` is a lowercase
/// key equivalent ("d", "\r", an arrow's private-use character…), `mods` holds only
/// ⌃⌥⇧⌘ as `NSEvent.ModifierFlags` raw bits.
struct KeyCombo: Codable, Hashable {
    var key: String
    var mods: UInt

    static let relevant: NSEvent.ModifierFlags = [.command, .shift, .option, .control]

    init(_ key: String, _ mods: NSEvent.ModifierFlags) {
        self.key = key
        self.mods = mods.intersection(Self.relevant).rawValue
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mods) }

    /// The combo an event represents, or nil for keys we can't name.
    init?(event e: NSEvent) {
        guard let k = Self.baseKey(e) else { return nil }
        self.init(k, e.modifierFlags)
    }

    private static func baseKey(_ e: NSEvent) -> String? {
        switch Int(e.keyCode) {
        case kVK_Delete: return "\u{8}"
        case kVK_ForwardDelete: return "\u{7f}"
        case kVK_Return, kVK_ANSI_KeypadEnter: return "\r"
        case kVK_Tab: return "\t"
        case kVK_Escape: return "\u{1b}"
        case kVK_Space: return " "
        default: break
        }
        // Unshifted character for this layout, so ⇧⌘[ is stored as "[" + shift.
        guard let c = e.characters(byApplyingModifiers: []), c.unicodeScalars.count == 1 else { return nil }
        let u = c.unicodeScalars.first!.value
        if (0xF700...0xF8FF).contains(u) { return c } // arrows, F-keys, Home/End…
        if u < 0x20 || u == 0x7F { return nil }
        return c.lowercased()
    }

    /// "⇧⌘D", "⌥←".
    var display: String {
        var s = ""
        let f = flags
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        return s + Self.keyName(key)
    }

    static func keyName(_ k: String) -> String {
        switch k {
        case "\r": return "↵"
        case "\u{8}": return "⌫"
        case "\u{7f}": return "⌦"
        case "\t": return "⇥"
        case "\u{1b}": return "⎋"
        case " ": return "Space"
        default: break
        }
        guard let u = k.unicodeScalars.first?.value else { return k }
        switch Int(u) {
        case NSLeftArrowFunctionKey: return "←"
        case NSRightArrowFunctionKey: return "→"
        case NSUpArrowFunctionKey: return "↑"
        case NSDownArrowFunctionKey: return "↓"
        case NSHomeFunctionKey: return "↖"
        case NSEndFunctionKey: return "↘"
        case NSPageUpFunctionKey: return "⇞"
        case NSPageDownFunctionKey: return "⇟"
        case NSF1FunctionKey...NSF35FunctionKey: return "F\(Int(u) - NSF1FunctionKey + 1)"
        default: return k.uppercased()
        }
    }

    /// A shortcut needs a modifier other than ⇧, unless it is a function key.
    var isAcceptable: Bool {
        if !flags.intersection([.command, .control, .option]).isEmpty { return true }
        guard let u = key.unicodeScalars.first?.value else { return false }
        return (NSF1FunctionKey...NSF35FunctionKey).contains(Int(u))
    }

    static func fn(_ code: Int) -> String { String(UnicodeScalar(UInt32(code))!) }
}

enum ShortcutGroup: String, CaseIterable {
    case window = "Window", sessions = "Sessions", panes = "Panes", view = "View", app = "App"
    case textEditing = "Text editing"
}

/// Something a shortcut can trigger: a menu command, or bytes typed into the focused pane.
struct ShortcutAction: Identifiable {
    let id: String
    let title: String
    let group: ShortcutGroup
    let defaultCombo: KeyCombo?
    var selector: Selector? = nil
    /// For `.textEditing`: what the pane receives (shell/readline conventions).
    var text: String? = nil
}

/// The shortcut table, user overrides (UserDefaults `shortcuts.v1`) and the menu items they drive.
final class ShortcutStore {
    static let shared = ShortcutStore()
    static let changed = Notification.Name("TexShortcutsChanged")

    /// "macOS text editing" (Settings → Terminal) turns the whole text-editing group on or off.
    static var textEditingEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "macTextEditing") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "macTextEditing"); NotificationCenter.default.post(name: changed, object: nil) }
    }

    let actions: [ShortcutAction]
    private var overrides: [String: KeyCombo?] = [:] // nil value = cleared by the user
    private var menuItems: [String: NSMenuItem] = [:]
    private var textTable: [KeyCombo: String] = [:]
    private let defaultsKey = "shortcuts.v1"

    private init() {
        let wc = MainWindowController.self
        let ad = AppDelegate.self
        let cmd: NSEvent.ModifierFlags = .command
        func k(_ key: String, _ m: NSEvent.ModifierFlags = .command) -> KeyCombo { KeyCombo(key, m) }
        let left = KeyCombo.fn(NSLeftArrowFunctionKey), right = KeyCombo.fn(NSRightArrowFunctionKey)
        actions = [
            .init(id: "new-window", title: "New Window", group: .window, defaultCombo: k("n", [.command, .shift]), selector: #selector(ad.newWindow(_:))),
            .init(id: "detach-window", title: "Detach Window", group: .window, defaultCombo: k("w", [.command, .shift]), selector: #selector(wc.detachWindow(_:))),
            .init(id: "full-screen", title: "Toggle Full Screen", group: .window, defaultCombo: k("f", [.command, .control]), selector: #selector(NSWindow.toggleFullScreen(_:))),
            .init(id: "minimize", title: "Minimize", group: .window, defaultCombo: k("m"), selector: #selector(NSWindow.performMiniaturize(_:))),

            .init(id: "new-session", title: "New Session", group: .sessions, defaultCombo: k("n"), selector: #selector(wc.newSession(_:))),
            .init(id: "open-folder", title: "Open Folder…", group: .sessions, defaultCombo: k("o"), selector: #selector(wc.openFolder(_:))),
            .init(id: "rename-session", title: "Rename Session…", group: .sessions, defaultCombo: nil, selector: #selector(wc.renameCurrentSession(_:))),

            .init(id: "new-pane", title: "New Pane", group: .panes, defaultCombo: k("t"), selector: #selector(wc.newPane(_:))),
            .init(id: "split-right", title: "Split Right", group: .panes, defaultCombo: k("d"), selector: #selector(wc.splitRight(_:))),
            .init(id: "split-down", title: "Split Down", group: .panes, defaultCombo: k("d", [.command, .shift]), selector: #selector(wc.splitDown(_:))),
            .init(id: "zoom-pane", title: "Zoom Pane", group: .panes, defaultCombo: k("\r", [.command, .shift]), selector: #selector(wc.toggleZoomPane(_:))),
            .init(id: "previous-pane", title: "Previous Pane", group: .panes, defaultCombo: k("["), selector: #selector(wc.focusPreviousPane(_:))),
            .init(id: "next-pane", title: "Next Pane", group: .panes, defaultCombo: k("]"), selector: #selector(wc.focusNextPane(_:))),
            .init(id: "close-pane", title: "Close Pane", group: .panes, defaultCombo: k("w"), selector: #selector(wc.closePane(_:))),

            .init(id: "command-palette", title: "Command Palette", group: .view, defaultCombo: k("k"), selector: #selector(wc.showCommandPalette(_:))),
            .init(id: "toggle-sidebar", title: "Toggle Sidebar", group: .view, defaultCombo: k("s", [.command, .control]), selector: #selector(wc.toggleTexSidebar(_:))),
            .init(id: "bigger", title: "Bigger", group: .view, defaultCombo: k("="), selector: #selector(wc.biggerFont(_:))),
            .init(id: "smaller", title: "Smaller", group: .view, defaultCombo: k("-"), selector: #selector(wc.smallerFont(_:))),
            .init(id: "actual-size", title: "Actual Size", group: .view, defaultCombo: k("0"), selector: #selector(wc.resetFont(_:))),

            .init(id: "settings", title: "Settings…", group: .app, defaultCombo: k(","), selector: #selector(ad.openSettings(_:))),
            .init(id: "hide", title: "Hide Tex", group: .app, defaultCombo: k("h"), selector: #selector(NSApplication.hide(_:))),
            .init(id: "quit", title: "Quit Tex", group: .app, defaultCombo: k("q"), selector: #selector(NSApplication.terminate(_:))),

            // Same bytes as iTerm2's "Natural Text Editing" and Ghostty's macOS defaults.
            .init(id: "word-left", title: "Move Word Left", group: .textEditing, defaultCombo: k(left, .option), text: "\u{1b}b"),
            .init(id: "word-right", title: "Move Word Right", group: .textEditing, defaultCombo: k(right, .option), text: "\u{1b}f"),
            .init(id: "line-start", title: "Move to Line Start", group: .textEditing, defaultCombo: k(left, cmd), text: "\u{01}"),
            .init(id: "line-end", title: "Move to Line End", group: .textEditing, defaultCombo: k(right, cmd), text: "\u{05}"),
            .init(id: "delete-word", title: "Delete Word Backward", group: .textEditing, defaultCombo: k("\u{8}", .option), text: "\u{1b}\u{7f}"),
            .init(id: "delete-line", title: "Delete to Line Start", group: .textEditing, defaultCombo: k("\u{8}", cmd), text: "\u{15}"),
        ]
        load()
    }

    func action(_ id: String) -> ShortcutAction? { actions.first { $0.id == id } }

    func combo(_ id: String) -> KeyCombo? {
        if let o = overrides[id] { return o }
        return action(id)?.defaultCombo
    }

    func isCustomized(_ id: String) -> Bool {
        guard let o = overrides[id] else { return false }
        return o != action(id)?.defaultCombo
    }

    /// The action already using `combo`, if any.
    func owner(of combo: KeyCombo, except id: String? = nil) -> ShortcutAction? {
        actions.first { $0.id != id && self.combo($0.id) == combo }
    }

    /// Binds `combo` to `id`. Another action using the same combo loses it.
    func set(_ id: String, _ combo: KeyCombo?) {
        if let combo, let other = owner(of: combo, except: id) { store(other.id, nil) }
        store(id, combo)
        save()
    }

    func reset(_ id: String) { overrides[id] = nil; dedupe(keeping: id); save() }

    func resetAll() { overrides = [:]; save() }

    var hasCustomizations: Bool { actions.contains { isCustomized($0.id) } }

    private func store(_ id: String, _ combo: KeyCombo?) {
        if combo == action(id)?.defaultCombo { overrides[id] = nil } else { overrides[id] = .some(combo) }
    }

    /// After restoring a default, clear any other action that took that combo meanwhile.
    private func dedupe(keeping id: String) {
        guard let c = combo(id) else { return }
        for a in actions where a.id != id && combo(a.id) == c { store(a.id, nil) }
    }

    // MARK: persistence

    private struct Saved: Codable { var set: [String: KeyCombo]; var cleared: [String] }

    private func load() {
        guard let d = UserDefaults.standard.data(forKey: defaultsKey),
              let s = try? JSONDecoder().decode(Saved.self, from: d) else { rebuildText(); return }
        for (k, v) in s.set where action(k) != nil { overrides[k] = .some(v) }
        for k in s.cleared where action(k) != nil { overrides[k] = .some(nil) }
        rebuildText()
    }

    private func save() {
        var s = Saved(set: [:], cleared: [])
        for (k, v) in overrides { if let v { s.set[k] = v } else { s.cleared.append(k) } }
        if s.set.isEmpty && s.cleared.isEmpty {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        } else if let d = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(d, forKey: defaultsKey)
        }
        rebuildText()
        applyToMenu()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    // MARK: menus

    /// A menu item for `id` whose key equivalent follows the user's binding.
    func menuItem(_ id: String, title: String? = nil) -> NSMenuItem {
        guard let a = action(id) else { fatalError("unknown shortcut action \(id)") }
        let i = NSMenuItem(title: title ?? a.title, action: a.selector, keyEquivalent: "")
        menuItems[id] = i
        apply(i, combo(id))
        return i
    }

    func applyToMenu() { for (id, i) in menuItems { apply(i, combo(id)) } }

    private func apply(_ i: NSMenuItem, _ c: KeyCombo?) {
        i.keyEquivalent = c?.key ?? ""
        i.keyEquivalentModifierMask = c?.flags ?? []
    }

    // MARK: terminal text editing

    private func rebuildText() {
        textTable = [:]
        for a in actions where a.group == .textEditing {
            if let c = combo(a.id), let t = a.text { textTable[c] = t }
        }
    }

    /// Bytes to send for a text-editing shortcut, or nil if the event isn't one.
    func terminalText(for e: NSEvent) -> String? {
        guard Self.textEditingEnabled, !textTable.isEmpty, let c = KeyCombo(event: e) else { return nil }
        return textTable[c]
    }
}
