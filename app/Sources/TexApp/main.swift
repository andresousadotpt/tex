import AppKit

// Recursion guard (PROTOCOL.md): never run as the app if a tex spawn started this process.
if let refusal = SpawnGuard.launchRefusal(env: ProcessInfo.processInfo.environment) {
    FileHandle.standardError.write(Data((refusal + "\n").utf8))
    exit(64)
}


final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel.shared
    private var windows: [MainWindowController] = []
    private(set) var statusController: StatusMenuController?

    static var showMenuBar: Bool { UserDefaults.standard.object(forKey: "showMenuBar") as? Bool ?? true }

    func applicationDidFinishLaunching(_ n: Notification) {
        signal(SIGPIPE, SIG_IGN)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if Bundle.main.bundleURL.pathExtension != "app" { NSApp.applicationIconImage = Logo.appIcon }
        NSApp.mainMenu = buildMenu()
        updateStatusItem()
        model.start()
        newWindow(nil)
        NSApp.activate()
        if let demo = ProcessInfo.processInfo.environment["TEX_UI_DEMO"] { runDemo(demo) }
    }

    /// Development aid for screenshots/smoke tests: `TEX_UI_DEMO="split;type:ls\n;palette:web"`.
    private func runDemo(_ script: String) {
        var delay = 1.5
        for step in script.split(separator: ";").map(String.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                let (cmd, arg) = step.firstIndex(of: ":").map { (String(step[..<$0]), String(step[step.index(after: $0)...])) } ?? (step, "")
                switch cmd {
                case "statusmenu": self.statusController?.open(); return
                case "settings": self.openSettings(nil); return
                case "closeall": for wc in self.windows { wc.window?.close() }; return
                case "quit": NSApp.terminate(nil); return
                default: break
                }
                guard let wc = self.windows.first, let w = wc.window else { return }
                switch cmd {
                case "new": wc.newSession(nil)
                case "split": wc.splitPane(vertical: false)
                case "splitdown": wc.splitPane(vertical: true)
                case "focusnext": wc.focusNextPane(nil)
                case "sidebar": wc.toggleTexSidebar(nil)
                case "palette":
                    wc.showCommandPalette(nil)
                    wc.paletteQuery(arg)
                case "closepalette": wc.hidePalette()
                case "select": if let p = self.model.allPanes.first(where: { $0.title.contains(arg) }) { wc.show(pane: p.id) }
                case "type":
                    let text = arg.replacingOccurrences(of: "\\n", with: "\r")
                    for ch in text {
                        let isEnter = ch == "\r"
                        for type in [NSEvent.EventType.keyDown, .keyUp] {
                            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                        windowNumber: w.windowNumber, context: nil,
                                                        characters: String(ch), charactersIgnoringModifiers: String(ch),
                                                        isARepeat: false, keyCode: isEnter ? 36 : Self.keyCode(ch)) {
                                w.sendEvent(e)
                            }
                        }
                    }
                default: NSLog("unknown demo step \(step)")
                }
            }
            delay += 1.0
        }
    }

    private static func keyCode(_ ch: Character) -> UInt16 {
        let map: [Character: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
            "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, " ": 49, "-": 27, ".": 47, "/": 44]
        return map[ch] ?? 0xFFFF
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow(nil) }
        return true
    }

    /// Status item lives as long as the app when "Show in menu bar" is on.
    func updateStatusItem() {
        if Self.showMenuBar {
            if statusController == nil { statusController = StatusMenuController() }
        } else {
            statusController?.remove()
            statusController = nil
            NSApp.setActivationPolicy(.regular)
        }
    }

    /// Dock icon only while a window is open (when the menu bar extra is shown).
    private func updateActivationPolicy() {
        let hasWindows = !windows.isEmpty
        NSApp.setActivationPolicy(hasWindows || !Self.showMenuBar ? .regular : .accessory)
    }

    @discardableResult
    private func frontWindow() -> MainWindowController {
        if let wc = windows.first(where: { $0.window?.isKeyWindow == true }) ?? windows.first {
            wc.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            return wc
        }
        newWindow(nil)
        return windows.last!
    }

    @objc func showSessionFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let wc = windows.first { $0.ui.sessionID == id } ?? frontWindow()
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        wc.show(session: id)
    }

    @objc func newSessionFromMenu(_ sender: Any?) { frontWindow().newSession(nil) }

    @objc func openSettings(_ sender: Any?) { SettingsWindowController.shared.present() }

    @objc func newWindow(_ sender: Any?) {
        NSApp.setActivationPolicy(.regular)
        let wc = MainWindowController()
        windows.append(wc)
        if windows.count > 1, let prev = windows.dropLast().last?.window, let w = wc.window {
            w.setFrameTopLeftPoint(NSPoint(x: prev.frame.minX + 24, y: prev.frame.maxY - 24))
        }
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowClosed(_ wc: MainWindowController) {
        DispatchQueue.main.async {
            self.windows.removeAll { $0 === wc }
            self.updateActivationPolicy()
        }
    }

    // MARK: menus

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = m
            main.addItem(top)
            return m
        }

        _ = submenu("Tex", [
            item("About Tex", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(openSettings(_:)), ","),
            .separator(),
            item("Hide Tex", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Tex", #selector(NSApplication.terminate(_:)), "q"),
        ])

        let wc = MainWindowController.self
        _ = submenu("Shell", [
            item("New Session", #selector(wc.newSession(_:)), "n"),
            item("New Window", #selector(newWindow(_:)), "n", [.command, .shift]),
            item("Open Folder…", #selector(wc.openFolder(_:)), "o"),
            item("New Pane", #selector(wc.newPane(_:)), "t"),
            .separator(),
            item("Split Right", #selector(wc.splitRight(_:)), "d"),
            item("Split Down", #selector(wc.splitDown(_:)), "d", [.command, .shift]),
            item("Zoom Pane", #selector(wc.toggleZoomPane(_:)), "\r", [.command, .shift]),
            item("Previous Pane", #selector(wc.focusPreviousPane(_:)), "["),
            item("Next Pane", #selector(wc.focusNextPane(_:)), "]"),
            .separator(),
            item("Rename Session…", #selector(wc.renameCurrentSession(_:))),
            item("Close Pane", #selector(wc.closePane(_:)), "w"),
            item("Detach Window", #selector(wc.detachWindow(_:)), "w", [.command, .shift]),
        ])

        _ = submenu("Edit", [
            item("Copy", #selector(TerminalView.copy(_:)), "c"),
            item("Paste", #selector(TerminalView.paste(_:)), "v"),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
        ])

        _ = submenu("View", [
            item("Hide Sidebar", #selector(wc.toggleTexSidebar(_:)), "s", [.command, .control]),
            item("Command Palette", #selector(wc.showCommandPalette(_:)), "k"),
            .separator(),
            item("Bigger", #selector(wc.biggerFont(_:)), "+"),
            item("Bigger", #selector(wc.biggerFont(_:)), "="),
            item("Smaller", #selector(wc.smallerFont(_:)), "-"),
            item("Actual Size", #selector(wc.resetFont(_:)), "0"),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        // The duplicate "Bigger" (⌘=) is a hidden alternate so ⌘+ works without shift.
        if let v = main.item(withTitle: "View")?.submenu, v.items.count > 3 { v.items[3].isHidden = true; v.items[3].allowsKeyEquivalentWhenHidden = true }

        let win = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = win
        return main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
