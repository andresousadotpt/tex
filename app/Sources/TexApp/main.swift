import AppKit

// Recursion guard (PROTOCOL.md): never run as the app if a tex spawn started this process.
if let refusal = SpawnGuard.launchRefusal(env: ProcessInfo.processInfo.environment) {
    FileHandle.standardError.write(Data((refusal + "\n").utf8))
    exit(64)
}


final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel.shared
    private var windows: [MainWindowController] = []
    /// Every open main window (a tab moved between sessions updates each one's layouts).
    var mainWindows: [MainWindowController] { windows }
    private(set) var statusController: StatusMenuController?

    func applicationDidFinishLaunching(_ n: Notification) {
        signal(SIGPIPE, SIG_IGN)
        GeneralPrefs.migrate()
        Appearance.shared.applyAppKitAppearance()
        if Bundle.main.bundleURL.pathExtension != "app" { NSApp.applicationIconImage = Logo.appIcon }
        NSApp.mainMenu = buildMenu()
        NotificationCenter.default.addObserver(forName: ShortcutStore.changed, object: nil, queue: .main) { [weak self] _ in
            self?.updateBiggerAlias()
        }
        // Tab shortcuts (⌃⇥ / ⌃⇧⇥ next/previous pane in any session): see ShortcutStore.monitoredAction.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard let sel = ShortcutStore.shared.monitoredAction(for: e) else { return e }
            return NSApp.sendAction(sel, to: nil, from: nil) ? nil : e
        }
        updateStatusItem()
        model.start()
        Updater.shared.start()
        AgentIntegrations.syncAtLaunch()
        let demo = ProcessInfo.processInfo.environment["TEX_UI_DEMO"]
        if demo == nil {
            ActivityNotifier.shared.reveal = { [weak self] id in self?.revealPane(id) }
            ActivityNotifier.shared.start()
        }
        if GeneralPrefs.showWindowAtLaunch() || demo != nil { newWindow(nil) }
        FDAOnboarding.showIfNeeded()
        updateActivationPolicy()
        if !windows.isEmpty { NSApp.activate() }
        if let demo { runDemo(demo) }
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
                case "settings": SettingsWindowController.shared.present(page: SettingsPage(rawValue: arg) ?? .general); return
                case "fda": FDAOnboardingWindowController.present(reason: arg == "revoked" ? .revoked : .firstRun); return
                case "fdapanel": FDAGuide.shared.showPanel(); return
                case "appearance": // "appearance:rex,glass,light"; never saved in demo runs
                    for part in arg.split(separator: ",").map(String.init) {
                        if let st = InterfaceStyle(rawValue: part) { Appearance.shared.style = st }
                        else if let sc = ColourScheme(rawValue: part) { Appearance.shared.scheme = sc }
                        else if TexTheme.all.contains(where: { $0.id == part }) { Appearance.shared.theme = TexTheme.named(part) }
                    }
                    return
                case "snapshot": Self.snapshotKeyWindow(named: arg); return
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
                case "find": wc.demoFind(arg)
                case "findnext": wc.findNext(nil)
                case "findall": wc.demoFindAll(arg)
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

    /// Demo step `snapshot:<name>`: the app draws its frontmost window into
    /// `$TEX_SNAPSHOT_DIR/<name>.png` itself, so no Screen Recording permission (or prompt) is
    /// needed. Rounded window corners are clipped transparent, like `screencapture -o`.
    private static func snapshotKeyWindow(named name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TEX_SNAPSHOT_DIR"], !name.isEmpty,
              let w = NSApp.keyWindow ?? NSApp.orderedWindows.first(where: { $0.isVisible }),
              let frame = w.contentView?.superview ?? w.contentView,
              let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            NSLog("snapshot \(name): no window or TEX_SNAPSHOT_DIR"); return
        }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        let size = frame.bounds.size
        let out = NSImage(size: size, flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).addClip()
            rep.draw(in: r)
            return true
        }
        guard let tiff = out.tiffRepresentation, let bmp = NSBitmapImageRep(data: tiff),
              let png = bmp.representation(using: .png, properties: [:]) else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        do { try png.write(to: url); NSLog("snapshot saved \(url.path)") }
        catch { NSLog("snapshot \(name) failed: \(error)") }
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

    /// Applies Settings › General › "Show app icon": the status item, then the Dock icon.
    func updateStatusItem() {
        if GeneralPrefs.appIcon().showsStatusItem {
            if statusController == nil { statusController = StatusMenuController() }
        } else {
            statusController?.remove()
            statusController = nil
        }
        updateActivationPolicy()
    }

    /// Dock icon always, except with "Menu bar only" while no Tex window is open.
    func updateActivationPolicy() {
        let hasWindows = !windows.isEmpty || NSApp.windows.contains {
            $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel)
        }
        let policy = GeneralPrefs.appIcon().activationPolicy(hasWindows: hasWindows)
        // Never leave Tex with neither a Dock icon nor a menu bar item.
        NSApp.setActivationPolicy(statusController == nil ? .regular : policy)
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

    /// Clicking a notification: bring Tex forward and focus the pane.
    func revealPane(_ id: String) {
        guard let p = model.pane(id) else { frontWindow(); return }
        let wc = windows.first { $0.ui.sessionID == p.sessionID } ?? frontWindow()
        wc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        wc.show(pane: id)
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

    private let biggerAlias = NSMenuItem(title: "Bigger", action: #selector(MainWindowController.biggerFont(_:)), keyEquivalent: "+")

    private func updateBiggerAlias() {
        let isDefault = !ShortcutStore.shared.isCustomized("bigger")
        let plusTaken = ShortcutStore.shared.owner(of: KeyCombo("+", .command)) != nil
        biggerAlias.keyEquivalent = isDefault && !plusTaken ? "+" : ""
        biggerAlias.keyEquivalentModifierMask = .command
    }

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

        let sc = ShortcutStore.shared
        func bound(_ id: String, _ title: String? = nil) -> NSMenuItem { sc.menuItem(id, title: title) }
        func hidden(_ i: NSMenuItem) -> NSMenuItem { i.isHidden = true; i.allowsKeyEquivalentWhenHidden = true; return i }
        func tabsSubmenu() -> NSMenuItem {
            let m = NSMenu(title: "Go to Tab")
            (1...9).forEach { m.addItem(bound("tab-\($0)")) }
            let top = NSMenuItem(title: "Go to Tab", action: nil, keyEquivalent: "")
            top.submenu = m
            return top
        }

        _ = submenu("Tex", [
            item("About Tex", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            Updater.menuItem(),
            .separator(),
            bound("settings"),
            bound("diagnostics"),
            .separator(),
            bound("hide"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            bound("quit"),
        ])

        _ = submenu("Shell", [
            bound("new-session"),
            bound("new-window"),
            bound("open-folder"),
            bound("new-pane"),
            .separator(),
            bound("split-right"),
            bound("split-down"),
            bound("split-left"),
            bound("split-up"),
            bound("split-auto"),
            hidden(bound("split-right-alt")),
            hidden(bound("split-down-alt")),
            bound("zoom-pane"),
            bound("float-pane"),
            bound("minimize-floating"),
            bound("minimize-all-floating"),
            bound("move-left"),
            bound("move-right"),
            bound("move-up"),
            bound("move-down"),
            .separator(),
            bound("go-to-pane"),
            bound("previous-pane"),
            bound("next-pane"),
            hidden(bound("previous-pane-all")),
            hidden(bound("next-pane-all")),
            bound("focus-left"),
            bound("focus-right"),
            bound("focus-up"),
            bound("focus-down"),
            .separator(),
            bound("switch-session"),
            bound("previous-session"),
            bound("next-session"),
            tabsSubmenu(),
            bound("move-tab-up"),
            bound("move-tab-down"),
            bound("move-tab-previous-session"),
            bound("move-tab-next-session"),
            .separator(),
            bound("rename-session"),
            bound("refresh-sessions"),
            bound("toggle-unread"),
            bound("insert-path"),
            .separator(),
            bound("close-pane"),
            bound("reopen-closed"),
            bound("close-session"),
            bound("detach-window"),
        ])

        _ = submenu("Edit", [
            item("Copy", #selector(TerminalView.copy(_:)), "c"),
            item("Paste", #selector(TerminalView.paste(_:)), "v"),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
            .separator(),
            bound("find"),
            bound("find-next"),
            bound("find-previous"),
            bound("find-all"),
            .separator(),
            bound("copy-mode"),
        ])

        // ⌘+ is a hidden alternate for Bigger, kept only while Bigger has its default ⌘=.
        biggerAlias.isHidden = true
        biggerAlias.allowsKeyEquivalentWhenHidden = true
        updateBiggerAlias()
        _ = submenu("View", [
            bound("toggle-sidebar", "Hide Sidebar"),
            bound("activity-sidebar"),
            bound("sidebar-filter"),
            bound("command-palette"),
            bound("quick-look"),
            bound("navigate-back"),
            bound("navigate-forward"),
            .separator(),
            bound("bigger"),
            biggerAlias,
            bound("smaller"),
            bound("actual-size"),
            .separator(),
            bound("previous-prompt"),
            bound("next-prompt"),
            bound("scroll-top"),
            bound("scroll-bottom"),
            bound("page-up"),
            bound("page-down"),
            .separator(),
            bound("full-screen", "Enter Full Screen"),
        ])

        let win = submenu("Window", [
            bound("minimize"),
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
