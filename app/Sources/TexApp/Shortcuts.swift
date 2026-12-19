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
        // Arrows, F-keys, Home/End…: the layout lookup below turns arrows into legacy
        // control characters (← is 0x1C), so take AppKit's function-key character instead.
        if let f = e.charactersIgnoringModifiers, f.unicodeScalars.count == 1,
           (0xF700...0xF8FF).contains(f.unicodeScalars.first!.value) { return f }
        // Unshifted character for this layout, so ⇧⌘[ is stored as "[" + shift.
        guard let c = e.characters(byApplyingModifiers: []), c.unicodeScalars.count == 1 else { return nil }
        let u = c.unicodeScalars.first!.value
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
    case window = "Window", sessions = "Sessions", panes = "Panes", find = "Find", scrolling = "Scrolling"
    case view = "View", app = "App"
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
        let up = KeyCombo.fn(NSUpArrowFunctionKey), down = KeyCombo.fn(NSDownArrowFunctionKey)
        let home = KeyCombo.fn(NSHomeFunctionKey), end = KeyCombo.fn(NSEndFunctionKey)
        let pgUp = KeyCombo.fn(NSPageUpFunctionKey), pgDn = KeyCombo.fn(NSPageDownFunctionKey)
        let cmdShift: NSEvent.ModifierFlags = [.command, .shift], cmdOpt: NSEvent.ModifierFlags = [.command, .option]
        // Defaults follow Rex 1.0.1's built-in keymap wherever tex has the same command.
        // Rex's client.tab.goto: ⌘1…⌘8 pick the Nth tab of the current session, ⌘9 the last.
        let tabSlots: [ShortcutAction] = (1...9).map { n in
            .init(id: "tab-\(n)", title: n == 9 ? "Last Tab" : "Tab \(n)", group: .panes,
                  defaultCombo: k("\(n)"), selector: #selector(wc.selectTabSlot(_:)))
        }
        var a: [ShortcutAction] = [
            .init(id: "new-window", title: "New Window", group: .window, defaultCombo: k("n", cmdShift), selector: #selector(ad.newWindow(_:))),
            .init(id: "detach-window", title: "Detach Window", group: .window, defaultCombo: k("w", cmdShift), selector: #selector(wc.detachWindow(_:))),
            .init(id: "full-screen", title: "Toggle Full Screen", group: .window, defaultCombo: k("f", [.command, .control]), selector: #selector(NSWindow.toggleFullScreen(_:))),
            .init(id: "minimize", title: "Minimize", group: .window, defaultCombo: k("m"), selector: #selector(NSWindow.performMiniaturize(_:))),

            .init(id: "new-session", title: "New Session", group: .sessions, defaultCombo: k("n"), selector: #selector(wc.newSession(_:))),
            .init(id: "open-folder", title: "Open Folder…", group: .sessions, defaultCombo: k("o"), selector: #selector(wc.openFolder(_:))),
            .init(id: "rename-session", title: "Rename Session…", group: .sessions, defaultCombo: nil, selector: #selector(wc.renameCurrentSession(_:))),
            .init(id: "switch-session", title: "Switch Session…", group: .sessions, defaultCombo: k("k"), selector: #selector(wc.showSessionSwitcher(_:))),
            .init(id: "next-session", title: "Next Session", group: .sessions, defaultCombo: k("]", cmdShift), selector: #selector(wc.nextSession(_:))),
            .init(id: "previous-session", title: "Previous Session", group: .sessions, defaultCombo: k("[", cmdShift), selector: #selector(wc.previousSession(_:))),
        ]
        a += [
            .init(id: "new-pane", title: "New Tab", group: .panes, defaultCombo: k("t"), selector: #selector(wc.newPane(_:))),
            .init(id: "split-right", title: "Split Right", group: .panes, defaultCombo: k("d"), selector: #selector(wc.splitRight(_:))),
            .init(id: "split-down", title: "Split Down", group: .panes, defaultCombo: k("d", cmdShift), selector: #selector(wc.splitDown(_:))),
            .init(id: "split-left", title: "Split Left", group: .panes, defaultCombo: k(left, cmdShift), selector: #selector(wc.splitLeft(_:))),
            .init(id: "split-up", title: "Split Up", group: .panes, defaultCombo: k(up, cmdShift), selector: #selector(wc.splitUp(_:))),
            .init(id: "split-auto", title: "Split Along Longer Side", group: .panes, defaultCombo: k("\r"), selector: #selector(wc.splitAuto(_:))),
            .init(id: "zoom-pane", title: "Zoom Pane", group: .panes, defaultCombo: k("\r", cmdShift), selector: #selector(wc.toggleZoomPane(_:))),
            .init(id: "previous-pane", title: "Previous Pane", group: .panes, defaultCombo: k("["), selector: #selector(wc.focusPreviousPane(_:))),
            .init(id: "next-pane", title: "Next Pane", group: .panes, defaultCombo: k("]"), selector: #selector(wc.focusNextPane(_:))),
            .init(id: "next-pane-all", title: "Next Tab in Any Session", group: .panes, defaultCombo: k("\t", .control), selector: #selector(wc.nextPaneAnySession(_:))),
            .init(id: "previous-pane-all", title: "Previous Tab in Any Session", group: .panes, defaultCombo: k("\t", [.control, .shift]), selector: #selector(wc.previousPaneAnySession(_:))),
            .init(id: "focus-left", title: "Focus Pane Left", group: .panes, defaultCombo: k(left, cmdOpt), selector: #selector(wc.focusPaneLeft(_:))),
            .init(id: "focus-right", title: "Focus Pane Right", group: .panes, defaultCombo: k(right, cmdOpt), selector: #selector(wc.focusPaneRight(_:))),
            .init(id: "focus-up", title: "Focus Pane Above", group: .panes, defaultCombo: k(up, cmdOpt), selector: #selector(wc.focusPaneUp(_:))),
            .init(id: "focus-down", title: "Focus Pane Below", group: .panes, defaultCombo: k(down, cmdOpt), selector: #selector(wc.focusPaneDown(_:))),
            // Rex's client.tab.move.backward / .forward (⌃⇧⇞ / ⌃⇧⇟).
            .init(id: "move-tab-up", title: "Move Tab Up", group: .panes, defaultCombo: k(pgUp, [.control, .shift]), selector: #selector(wc.moveTabBackward(_:))),
            .init(id: "move-tab-down", title: "Move Tab Down", group: .panes, defaultCombo: k(pgDn, [.control, .shift]), selector: #selector(wc.moveTabForward(_:))),
            // Rex's client.tab.move_to_previous_session / _next_session (unbound in Rex too).
            .init(id: "move-tab-previous-session", title: "Move Tab to Previous Session", group: .panes, defaultCombo: nil, selector: #selector(wc.moveTabToPreviousSession(_:))),
            .init(id: "move-tab-next-session", title: "Move Tab to Next Session", group: .panes, defaultCombo: nil, selector: #selector(wc.moveTabToNextSession(_:))),
            .init(id: "close-pane", title: "Close Pane", group: .panes, defaultCombo: k("w"), selector: #selector(wc.closePane(_:))),

            .init(id: "find", title: "Find…", group: .find, defaultCombo: k("f"), selector: #selector(wc.openFind(_:))),
            .init(id: "find-next", title: "Find Next", group: .find, defaultCombo: k("g"), selector: #selector(wc.findNext(_:))),
            .init(id: "find-previous", title: "Find Previous", group: .find, defaultCombo: k("g", cmdShift), selector: #selector(wc.findPrevious(_:))),
            .init(id: "find-all", title: "Find in All Sessions…", group: .find, defaultCombo: k("f", cmdShift), selector: #selector(wc.findInAllSessions(_:))),

            .init(id: "previous-prompt", title: "Previous Prompt", group: .scrolling, defaultCombo: k(up), selector: #selector(wc.scrollToPreviousPrompt(_:))),
            .init(id: "next-prompt", title: "Next Prompt", group: .scrolling, defaultCombo: k(down), selector: #selector(wc.scrollToNextPrompt(_:))),
            .init(id: "scroll-top", title: "Scroll to Top", group: .scrolling, defaultCombo: k(home), selector: #selector(wc.scrollToTop(_:))),
            .init(id: "scroll-bottom", title: "Scroll to Bottom", group: .scrolling, defaultCombo: k(end), selector: #selector(wc.scrollToBottom(_:))),
            .init(id: "page-up", title: "Page Up", group: .scrolling, defaultCombo: k(pgUp), selector: #selector(wc.scrollTerminalPageUp(_:))),
            .init(id: "page-down", title: "Page Down", group: .scrolling, defaultCombo: k(pgDn), selector: #selector(wc.scrollTerminalPageDown(_:))),

            .init(id: "command-palette", title: "Command Palette", group: .view, defaultCombo: k("p", cmdShift), selector: #selector(wc.showCommandPalette(_:))),
            .init(id: "toggle-sidebar", title: "Toggle Sidebar", group: .view, defaultCombo: k("/"), selector: #selector(wc.toggleTexSidebar(_:))),
            .init(id: "bigger", title: "Bigger", group: .view, defaultCombo: k("="), selector: #selector(wc.biggerFont(_:))),
            .init(id: "smaller", title: "Smaller", group: .view, defaultCombo: k("-"), selector: #selector(wc.smallerFont(_:))),
            .init(id: "actual-size", title: "Actual Size", group: .view, defaultCombo: k("0"), selector: #selector(wc.resetFont(_:))),

            // Rex commands added on top of tex's own (see each feature file).
            .init(id: "reopen-closed", title: "Reopen Closed Pane", group: .panes, defaultCombo: k("t", cmdShift), selector: #selector(wc.reopenClosed(_:))),
            .init(id: "float-pane", title: "Float Pane", group: .panes, defaultCombo: k("\r", cmdOpt), selector: #selector(wc.toggleFloatPane(_:))),
            .init(id: "minimize-floating", title: "Minimize Floating Pane", group: .panes, defaultCombo: k("m", cmdOpt), selector: #selector(wc.minimizeFloating(_:))),
            .init(id: "minimize-all-floating", title: "Minimize All Floating Panes", group: .panes, defaultCombo: k("\r", [.command, .option, .shift]), selector: #selector(wc.minimizeAllFloating(_:))),
            .init(id: "move-left", title: "Move Pane Left", group: .panes, defaultCombo: k(left, [.command, .option, .shift]), selector: #selector(wc.movePaneLeft(_:))),
            .init(id: "move-right", title: "Move Pane Right", group: .panes, defaultCombo: k(right, [.command, .option, .shift]), selector: #selector(wc.movePaneRight(_:))),
            .init(id: "move-up", title: "Move Pane Up", group: .panes, defaultCombo: k(up, [.command, .option, .shift]), selector: #selector(wc.movePaneUp(_:))),
            .init(id: "move-down", title: "Move Pane Down", group: .panes, defaultCombo: k(down, [.command, .option, .shift]), selector: #selector(wc.movePaneDown(_:))),
            .init(id: "split-right-alt", title: "Split Right (Alternate)", group: .panes, defaultCombo: k(right, cmdShift), selector: #selector(wc.splitRight(_:))),
            .init(id: "split-down-alt", title: "Split Down (Alternate)", group: .panes, defaultCombo: k(down, cmdShift), selector: #selector(wc.splitDown(_:))),
            .init(id: "go-to-pane", title: "Go to Pane…", group: .panes, defaultCombo: k("p"), selector: #selector(wc.goToPane(_:))),
            .init(id: "copy-mode", title: "Copy Mode", group: .scrolling, defaultCombo: k("c", cmdShift), selector: #selector(wc.enterCopyMode(_:))),
            .init(id: "quick-look", title: "Quick Look", group: .view, defaultCombo: k("y"), selector: #selector(wc.quickLook(_:))),
            .init(id: "insert-path", title: "Insert Path…", group: .panes, defaultCombo: k("i", [.command, .control]), selector: #selector(wc.insertPath(_:))),
            .init(id: "navigate-back", title: "Back", group: .view, defaultCombo: k("[", cmdOpt), selector: #selector(wc.navigateBack(_:))),
            .init(id: "navigate-forward", title: "Forward", group: .view, defaultCombo: k("]", cmdOpt), selector: #selector(wc.navigateForward(_:))),
            .init(id: "activity-sidebar", title: "Toggle Activity Sidebar", group: .view, defaultCombo: k("."), selector: #selector(wc.toggleActivitySidebar(_:))),
            .init(id: "sidebar-filter", title: "Filter Sessions", group: .view, defaultCombo: k("f", cmdOpt), selector: #selector(wc.focusSidebarFilter(_:))),
            .init(id: "refresh-sessions", title: "Refresh Sessions", group: .sessions, defaultCombo: k("r"), selector: #selector(wc.refreshSessions(_:))),
            .init(id: "close-session", title: "Close Session…", group: .sessions, defaultCombo: k("w", cmdOpt), selector: #selector(wc.closeSession(_:))),
            .init(id: "toggle-unread", title: "Mark as Unread/Read", group: .sessions, defaultCombo: k("u", cmdOpt), selector: #selector(wc.toggleUnread(_:))),
            .init(id: "diagnostics", title: "Diagnostics", group: .app, defaultCombo: k(",", cmdShift), selector: #selector(ad.openDiagnostics(_:))),
            .init(id: "check-updates", title: "Check for Updates…", group: .app, defaultCombo: k("u", cmdShift), selector: #selector(Updater.checkForUpdates(_:))),

            .init(id: "settings", title: "Settings…", group: .app, defaultCombo: k(","), selector: #selector(ad.openSettings(_:))),
            .init(id: "hide", title: "Hide Tex", group: .app, defaultCombo: k("h"), selector: #selector(NSApplication.hide(_:))),
            .init(id: "quit", title: "Quit Tex", group: .app, defaultCombo: k("q"), selector: #selector(NSApplication.terminate(_:))),

        ]
        a += tabSlots
        a += [
            // Same bytes as iTerm2's "Natural Text Editing" and Ghostty's macOS defaults.
            .init(id: "word-left", title: "Move Word Left", group: .textEditing, defaultCombo: k(left, .option), text: "\u{1b}b"),
            .init(id: "word-right", title: "Move Word Right", group: .textEditing, defaultCombo: k(right, .option), text: "\u{1b}f"),
            .init(id: "line-start", title: "Move to Line Start", group: .textEditing, defaultCombo: k(left, cmd), text: "\u{01}"),
            .init(id: "line-end", title: "Move to Line End", group: .textEditing, defaultCombo: k(right, cmd), text: "\u{05}"),
            .init(id: "delete-word", title: "Delete Word Backward", group: .textEditing, defaultCombo: k("\u{8}", .option), text: "\u{1b}\u{7f}"),
            .init(id: "delete-line", title: "Delete to Line Start", group: .textEditing, defaultCombo: k("\u{8}", cmd), text: "\u{15}"),
        ]
        actions = a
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
        i.identifier = NSUserInterfaceItemIdentifier(id)
        menuItems[id] = i
        apply(i, combo(id))
        return i
    }

    func applyToMenu() { for (id, i) in menuItems { apply(i, combo(id)) } }

    private func apply(_ i: NSMenuItem, _ c: KeyCombo?) {
        i.keyEquivalent = c?.key ?? ""
        i.keyEquivalentModifierMask = c?.flags ?? []
    }

    // MARK: keys menus can't match

    /// The menu action bound to `e`, for keys AppKit's menu matching misses: Tab (⇧⇥ arrives
    /// as backtab, and the window takes ⌃⇥ for its key-view loop). The app delegate's local
    /// key monitor sends these before anything else sees the event.
    func monitoredAction(for e: NSEvent) -> Selector? {
        guard let c = KeyCombo(event: e), c.key == "\t", c.isAcceptable else { return nil }
        return owner(of: c)?.selector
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
