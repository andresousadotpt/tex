import AppKit

/// Menu bar extra: tex mark (template), texd header with status + submenu, versions,
/// sessions, New Session, Check for Updates, Settings, Quit.
/// When texd runs an older/newer version than this app (after an in-app update), the versions
/// block notes it and offers "Restart texd…".
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model = AppModel.shared
    private let item: NSStatusItem
    private let menu = NSMenu()
    private let header = HeaderItemView()
    private let headerItem = NSMenuItem()
    private var menuOpen = false
    /// What the menu last showed; an open menu is only touched when this changes.
    private var shown: String?

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.button?.image = Self.templateMark
        item.button?.toolTip = "tex"
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        headerItem.view = header
        headerItem.submenu = NSMenu()
        headerItem.submenu?.autoenablesItems = false
        rebuild()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(modelChanged), name: AppModel.sessionsChanged, object: nil)
        nc.addObserver(self, selector: #selector(modelChanged), name: AppModel.connectionChanged, object: nil)
        nc.addObserver(self, selector: #selector(modelChanged), name: AppModel.statusChanged, object: nil)
    }

    func remove() { NSStatusBar.system.removeStatusItem(item) }

    /// Opens the menu (used by the demo/screenshot hook).
    func open() { item.button?.performClick(nil) }

    /// Monochrome tex mark, ~16 pt tall, adapts to light/dark menu bars.
    static let templateMark: NSImage = {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(Logo.markViewBox)" width="416" height="644">
          <path d="\(Logo.markPath)" fill="#000000"/>
        </svg>
        """
        let img = NSImage(data: Data(svg.utf8)) ?? NSImage(size: NSSize(width: 10, height: 16))
        img.size = NSSize(width: 16 * Logo.markAspect, height: 16)
        img.isTemplate = true
        return img
    }()

    /// Model updates arrive often (every session snapshot). While the menu is open, the
    /// header row and its submenu stay the same objects, and the rows below it are only rebuilt
    /// when what they show changed; removing the hovered row makes its highlight blink.
    @objc private func modelChanged() {
        header.update(model: model)
        if menuOpen { rebuild() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        header.highlighted = false
    }
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        header.highlighted = item === headerItem
    }

    private func rebuild() {
        header.update(model: model)
        let now = signature
        if now == shown, menu.items.first === headerItem { return }
        shown = now
        if let sub = headerItem.submenu { fillDaemonSubmenu(sub) }
        if menu.items.first !== headerItem {
            menu.removeAllItems()
            menu.addItem(headerItem)
        } else {
            while menu.items.count > 1 { menu.removeItem(at: menu.items.count - 1) }
        }
        menu.addItem(.separator())

        let versions = NSMenuItem()
        let v = VersionsItemView(lines: versionLines)
        v.onCopy = { [weak self] in self?.menu.cancelTracking() }
        versions.view = v
        menu.addItem(versions)
        if let (daemon, app) = model.daemonVersionMismatch {
            let note = NSMenuItem(title: "texd \(daemon) · restart to update to \(app)", action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            let restart = NSMenuItem(title: "Restart texd…", action: #selector(restartDaemon(_:)), keyEquivalent: "")
            restart.target = self
            menu.addItem(restart)
        }
        menu.addItem(.separator())

        menu.addItem(NSMenuItem.sectionHeader(title: "Sessions"))
        if model.sessions.isEmpty {
            let none = NSMenuItem(title: model.isConnected ? "No sessions" : "Not connected", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for s in model.sessions {
            let n = s.panes.count
            let i = NSMenuItem(title: "\(s.name) — \(n) pane\(n == 1 ? "" : "s")",
                               action: #selector(AppDelegate.showSessionFromMenu(_:)), keyEquivalent: "")
            i.representedObject = s.id
            i.image = Self.dot(s.panes.contains(where: \.isRunning) ? Theme.green : NSColor.tertiaryLabelColor)
            menu.addItem(i)
        }
        let new = NSMenuItem(title: "New Session", action: #selector(AppDelegate.newSessionFromMenu(_:)), keyEquivalent: "n")
        new.isEnabled = model.isConnected
        menu.addItem(new)
        menu.addItem(.separator())

        menu.addItem(Updater.menuItem())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(AppDelegate.openSettings(_:)), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit tex", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// Everything the menu rows (other than the header's own drawing) depend on.
    private var signature: String {
        var parts = versionLines
        parts.append("c=\(model.isConnected) u=\(model.userStopped) s=\(texSocketPath())")
        if let (d, a) = model.daemonVersionMismatch { parts.append("m=\(d)/\(a)") }
        for s in model.sessions {
            parts.append("\(s.id)|\(s.name)|\(s.panes.count)|\(s.panes.contains(where: \.isRunning))")
        }
        return parts.joined(separator: "\n")
    }

    private var versionLines: [String] {
        let app = AppModel.bundledVersion ?? "0.1.0-dev"
        let d = model.daemonVersion
        return ["Tex \(app)", "texd \(d ?? "—")"]
    }

    private func fillDaemonSubmenu(_ m: NSMenu) {
        m.removeAllItems()
        let url = "unix://" + texSocketPath()
        let sock = NSMenuItem(title: url, action: #selector(copySocket(_:)), keyEquivalent: "")
        sock.target = self
        sock.toolTip = "Click to copy"
        m.addItem(sock)
        let log = NSMenuItem(title: "Open Log", action: #selector(openLog(_:)), keyEquivalent: "")
        log.target = self
        m.addItem(log)
        m.addItem(.separator())
        if model.isConnected {
            let stop = NSMenuItem(title: "Stop texd…", action: #selector(stopDaemon(_:)), keyEquivalent: "")
            stop.target = self
            m.addItem(stop)
        } else {
            let start = NSMenuItem(title: "Start texd", action: #selector(startDaemon(_:)), keyEquivalent: "")
            start.target = self
            start.isEnabled = model.userStopped
            m.addItem(start)
        }
    }

    static var logPath: String {
        if let p = ProcessInfo.processInfo.environment["TEX_LOG"], !p.isEmpty { return p }
        return NSHomeDirectory() + "/Library/Logs/tex/texd.log"
    }

    @objc private func copySocket(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("unix://" + texSocketPath(), forType: .string)
    }

    @objc private func openLog(_ sender: Any?) { DaemonActions.openLog() }

    @objc private func startDaemon(_ sender: Any?) { model.startDaemon() }

    @objc private func stopDaemon(_ sender: Any?) { DaemonActions.confirmStop() }

    /// After an app update the running texd is still the old version (by design, shells survive
    /// updates). Restarting swaps in the texd bundled with this app; every pane keeps running.
    @objc private func restartDaemon(_ sender: Any?) { DaemonActions.confirmRestart() }

    static func dot(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
    }
}

extension AppModel {
    /// The full app version from Info.plist `TexVersion` (nil outside a bundle, e.g. `swift build`).
    static var bundledVersion: String? {
        (Bundle.main.infoDictionary?["TexVersion"] ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"]) as? String
    }

    var daemonVersion: String? { hello?.daemonVersion ?? status?.version }

    /// (daemon, app) when the connected texd differs from the texd bundled with this app,
    /// which happens after an in-app update: the old daemon keeps running with its shells.
    var daemonVersionMismatch: (daemon: String, app: String)? {
        guard isConnected, let d = daemonVersion, !d.isEmpty,
              let a = Bundle.main.infoDictionary?["TexVersion"] as? String, d != a else { return nil }
        return (d, a)
    }
}

/// Header row: icon tile, bold "texd", coloured status line, chevron.
final class HeaderItemView: NSView {
    var highlighted = false { didSet { if highlighted != oldValue { needsDisplay = true } } }
    private var status = ""
    private var statusColor = NSColor.secondaryLabelColor

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 46))
        autoresizingMask = [.width]
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(model: AppModel) {
        switch model.health {
        case .running:
            let n = model.totalPanes
            status = "Running · \(n) pane\(n == 1 ? "" : "s")"
            statusColor = Theme.green
        case .notRunning:
            status = "Not running"
            statusColor = .tertiaryLabelColor
        case .reconnecting:
            status = "Reconnecting…"
            statusColor = NSColor(hex: "#F2C14A")!
        }
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if highlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        let tile = NSRect(x: 14, y: (bounds.height - 28) / 2, width: 28, height: 28)
        Logo.appIcon.draw(in: tile, from: .zero, operation: .sourceOver, fraction: 1,
                          respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        let primary: NSColor = highlighted ? .white : .labelColor
        let secondary: NSColor = highlighted ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor
        NSAttributedString(string: "texd", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: primary,
        ]).draw(at: NSPoint(x: 50, y: 6))
        let dotColor = highlighted ? NSColor.white : statusColor
        dotColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 51, y: 29, width: 6, height: 6)).fill()
        NSAttributedString(string: status, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: secondary,
        ]).draw(at: NSPoint(x: 61, y: 24))
        if let chev = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)) {
            let tinted = NSImage(size: chev.size, flipped: false) { r in
                chev.draw(in: r)
                (self.highlighted ? NSColor.white : NSColor.secondaryLabelColor).set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: bounds.width - 24, y: (bounds.height - chev.size.height) / 2,
                                   width: chev.size.width, height: chev.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}

/// "Tex 0.1.0 / texd 0.1.0" with a copy button.
final class VersionsItemView: NSView {
    var onCopy: (() -> Void)?
    private let lines: [String]

    init(lines: [String]) {
        self.lines = lines
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        autoresizingMask = [.width]
        let b = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy versions")!,
                         target: self, action: #selector(copyVersions))
        b.isBordered = false
        b.contentTintColor = .secondaryLabelColor
        b.toolTip = "Copy versions"
        b.frame = NSRect(x: 300 - 38, y: 10, width: 22, height: 20)
        b.autoresizingMask = [.minXMargin]
        addSubview(b)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    @objc private func copyVersions() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        onCopy?()
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, l) in lines.enumerated() {
            NSAttributedString(string: l, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
            ]).draw(at: NSPoint(x: 18, y: 4 + CGFloat(i) * 16))
        }
    }
}
