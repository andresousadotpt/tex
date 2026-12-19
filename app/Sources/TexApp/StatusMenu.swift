import AppKit

/// Menu bar extra: tex mark (template), texd header with status + submenu, versions,
/// sessions, New Session, Check for Updates (disabled), Settings, Quit.
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let model = AppModel.shared
    private let item: NSStatusItem
    private let menu = NSMenu()
    private let header = HeaderItemView()
    private let headerItem = NSMenuItem()
    private var menuOpen = false

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        item.button?.image = Self.templateMark
        item.button?.toolTip = "tex"
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        headerItem.view = header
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
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="328 211 368 582" width="368" height="582">
          <path d="\(Logo.markPath)" fill="#000000"/>
        </svg>
        """
        let img = NSImage(data: Data(svg.utf8)) ?? NSImage(size: NSSize(width: 10, height: 16))
        img.size = NSSize(width: 16 * 368 / 582, height: 16)
        img.isTemplate = true
        return img
    }()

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
        menu.removeAllItems()
        header.update(model: model)
        headerItem.submenu = daemonSubmenu()
        menu.addItem(headerItem)
        menu.addItem(.separator())

        let versions = NSMenuItem()
        let v = VersionsItemView(lines: versionLines)
        v.onCopy = { [weak self] in self?.menu.cancelTracking() }
        versions.view = v
        menu.addItem(versions)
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

        let upd = NSMenuItem(title: "Check for Updates…", action: nil, keyEquivalent: "")
        upd.isEnabled = false
        menu.addItem(upd)
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(AppDelegate.openSettings(_:)), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit tex", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private var versionLines: [String] {
        let app = (Bundle.main.infoDictionary?["TexVersion"] ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"]) as? String ?? "0.1.0-dev"
        let d = model.hello?.daemonVersion ?? model.status?.version
        return ["Tex \(app)", "texd \(d ?? "—")"]
    }

    private func daemonSubmenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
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
        return m
    }

    static var logPath: String {
        if let p = ProcessInfo.processInfo.environment["TEX_LOG"], !p.isEmpty { return p }
        return NSHomeDirectory() + "/Library/Logs/tex/texd.log"
    }

    @objc private func copySocket(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("unix://" + texSocketPath(), forType: .string)
    }

    @objc private func openLog(_ sender: Any?) {
        let p = Self.logPath
        let url = URL(fileURLWithPath: p)
        if FileManager.default.fileExists(atPath: p) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    @objc private func startDaemon(_ sender: Any?) { model.startDaemon() }

    @objc private func stopDaemon(_ sender: Any?) {
        NSApp.activate()
        let a = NSAlert()
        a.icon = Logo.appIcon
        a.messageText = "Stop texd?"
        let n = model.totalPanes
        a.informativeText = "All \(n) pane\(n == 1 ? "" : "s") will be stopped. Tex will not restart texd until you start it again."
        a.addButton(withTitle: "Stop texd").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { model.shutdownDaemon {} }
    }

    static func dot(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            c.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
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
