import AppKit
import QuartzCore
import SwiftUI

// MARK: - onboarding step

/// The one-time "Let your shells reach every folder" window. See `FDAOnboarding` for when it shows.
final class FDAOnboardingWindowController: NSWindowController, NSWindowDelegate {
    private static var current: FDAOnboardingWindowController?

    static func present(reason: FDAOnboarding.Reason) {
        if let c = current { c.window?.makeKeyAndOrderFront(nil); return }
        let c = FDAOnboardingWindowController(reason: reason)
        current = c
        c.window?.center()
        c.showWindow(nil)
        c.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    convenience init(reason: FDAOnboarding.Reason) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
                         styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.backgroundColor = Theme.cardBG
        w.appearance = Appearance.shared.nsAppearance
        w.isReleasedWhenClosed = false
        self.init(window: w)
        w.delegate = self
        w.contentView = NSHostingView(rootView: FDAOnboardingView(
            reason: reason,
            openSettings: { [weak self] in
                self?.close()
                FDAGuide.shared.start()
            },
            notNow: { [weak self] in self?.close() }))
    }

    func windowWillClose(_ n: Notification) {
        FDAOnboarding.markSeen()
        DispatchQueue.main.async { Self.current = nil }
    }
}

struct FDAOnboardingView: View {
    let reason: FDAOnboarding.Reason
    let openSettings: () -> Void
    let notNow: () -> Void

    private var title: String {
        reason == .revoked ? "Full Disk Access was turned off" : "Let your shells reach every folder"
    }

    private var message: String {
        switch reason {
        case .firstRun:
            return "Commands you run in tex ask macOS for access as Tex. Without Full Disk Access you get a prompt for each protected folder, and some places, like Mail or other apps' data, just say “Operation not permitted”."
        case .revoked:
            return "Tex had Full Disk Access before and doesn't now. This can happen after Tex is reinstalled or re-signed. Commands in your shells will hit prompts and “Operation not permitted” again until you turn it back on."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: Logo.appIcon)
                .resizable().interpolation(.high)
                .frame(width: 64, height: 64)
                .padding(.bottom, 18)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.texBright)
                .padding(.bottom, 10)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(Color.texRow)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 10)
            Text("Tex never reads your files itself. Access only matters for the commands you run.")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.texMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 24)
            HStack(spacing: 8) {
                Button(action: notNow) {
                    Text("Not now").font(.system(size: 13))
                        .foregroundStyle(Color.texPrimary)
                        .padding(.horizontal, 14).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color(Theme.paletteBG)))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(Theme.rowSelected), lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                Button(action: openSettings) {
                    Text("Open System Settings").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(nsColor: NSColor(hex: "#1A0E05")!))
                        .padding(.horizontal, 16).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.texAccent))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 40)
        .padding(.bottom, 28)
        .frame(width: 460)
        .background(Color.texCard)
    }
}

// MARK: - guided flow

/// "Open System Settings": opens the Full Disk Access list, then floats a small panel next to
/// System Settings with a draggable Tex icon. The panel closes itself when access is granted,
/// when System Settings quits, after 5 minutes, or with its close button.
final class FDAGuide {
    static let shared = FDAGuide()

    private var panel: FDAHelperPanel?
    private var timer: Timer?
    private var ticks = 0
    private var sawSettings = false

    private static let pollInterval: TimeInterval = 1
    private static let maxTicks = 300

    /// Opens System Settings and shows the helper panel.
    func start() {
        FullDiskAccess.openSettings()
        showPanel()
    }

    /// Shows only the panel (also used by the demo hook, without opening System Settings).
    func showPanel() {
        if panel == nil {
            let p = FDAHelperPanel()
            p.onClose = { [weak self] in self?.stop() }
            panel = p
        }
        ticks = 0
        sawSettings = false
        panel?.showWaiting()
        reposition()
        panel?.orderFrontRegardless()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.tick() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        NotificationCenter.default.post(name: FullDiskAccess.changed, object: nil)
    }

    private func tick() {
        ticks += 1
        if FullDiskAccess.status == .granted {
            timer?.invalidate()
            timer = nil
            UserDefaults.standard.set(FullDiskAccess.Status.granted.rawValue, forKey: FDAOnboarding.lastStatusKey)
            NotificationCenter.default.post(name: FullDiskAccess.changed, object: nil)
            panel?.showGranted()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.stop() }
            return
        }
        let running = FullDiskAccess.systemSettingsRunning
        if running { sawSettings = true }
        if (sawSettings && !running) || ticks >= Self.maxTicks { stop(); return }
        reposition()
    }

    /// Beside System Settings (right side if there's room, else left), else bottom-right of the screen.
    private func reposition() {
        guard let panel else { return }
        let size = panel.frame.size
        let gap: CGFloat = 14
        if let s = FullDiskAccess.systemSettingsFrame(),
           let screen = NSScreen.screens.first(where: { $0.frame.intersects(s) }) ?? NSScreen.main {
            let vis = screen.visibleFrame
            let y = min(max(s.midY - size.height / 2, vis.minY + 8), vis.maxY - size.height - 8)
            if s.maxX + gap + size.width <= vis.maxX {
                panel.setFrameOrigin(NSPoint(x: s.maxX + gap, y: y)); panel.pointing = .left
            } else if s.minX - gap - size.width >= vis.minX {
                panel.setFrameOrigin(NSPoint(x: s.minX - gap - size.width, y: y)); panel.pointing = .right
            } else {
                // No room beside it: overlap its lower-right corner, below the list.
                panel.setFrameOrigin(NSPoint(x: s.maxX - size.width - 20, y: s.minY + 20)); panel.pointing = .up
            }
        } else if let vis = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: vis.maxX - size.width - 24, y: vis.minY + 24))
            panel.pointing = .left
        }
    }
}

// MARK: - helper panel

/// Small, floating, non-activating panel with the Tex icon as a drag source.
final class FDAHelperPanel: NSPanel {
    enum Pointing { case left, right, up }

    var onClose: (() -> Void)?
    var pointing: Pointing = .left { didSet { if pointing != oldValue { arrow.pointing = pointing } } }

    private let icon = AppIconDragView()
    private let arrow = PulseArrowView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 128),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        appearance = Appearance.shared.nsAppearance
        build()
    }

    private func build() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.paletteBG.cgColor
        root.layer?.cornerRadius = 12
        root.layer?.borderWidth = 1
        root.layer?.borderColor = Theme.findBorder.cgColor
        contentView = root

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = Theme.textBright
        hintLabel.font = .systemFont(ofSize: 11.5)
        hintLabel.textColor = Theme.textRow
        hintLabel.maximumNumberOfLines = 3
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.preferredMaxLayoutWidth = 160

        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!,
                             target: self, action: #selector(closeTapped))
        close.isBordered = false
        close.contentTintColor = Theme.textMuted
        close.setButtonType(.momentaryChange)

        for v in [arrow, icon, titleLabel, hintLabel, close] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            arrow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            arrow.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            arrow.widthAnchor.constraint(equalToConstant: 28),
            arrow.heightAnchor.constraint(equalToConstant: 28),
            icon.leadingAnchor.constraint(equalTo: arrow.trailingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 72),
            icon.heightAnchor.constraint(equalToConstant: 72),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -4),
            hintLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            hintLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
            hintLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            close.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            close.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            close.widthAnchor.constraint(equalToConstant: 14),
            close.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    func showWaiting() {
        titleLabel.stringValue = "Drag Tex into the list"
        hintLabel.stringValue = "Then turn it on. If Tex is already listed, just turn it on."
        icon.isHidden = false
        arrow.isHidden = false
        arrow.pointing = pointing
        arrow.start()
    }

    func showGranted() {
        titleLabel.stringValue = "Full Disk Access is on"
        hintLabel.stringValue = "You can close System Settings."
        arrow.stop()
        arrow.isHidden = true
    }

    @objc private func closeTapped() { onClose?() }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The Tex icon. Dragging it drags Tex.app's bundle URL (a file URL), which System Settings'
/// Full Disk Access list accepts.
final class AppIconDragView: NSView, NSDraggingSource {
    private var downEvent: NSEvent?

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Drag into the Full Disk Access list"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        Logo.appIcon.draw(in: bounds.insetBy(dx: 2, dy: 2))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The panel is movable by its background. Without this, a drag that starts on the icon
    /// moves the whole panel instead of starting the file drag.
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { downEvent = event }

    override func mouseDragged(with event: NSEvent) {
        guard let down = downEvent else { return }
        downEvent = nil
        let url = Bundle.main.bundleURL as NSURL
        let item = NSDraggingItem(pasteboardWriter: url)
        item.setDraggingFrame(bounds, contents: Logo.appIcon)
        beginDraggingSession(with: [item], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }
}

/// A chevron that nudges toward the list. Static when Reduce Motion is on.
final class PulseArrowView: NSView {
    var pointing: FDAHelperPanel.Pointing = .left { didSet { updatePath() } }
    private let shape = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.fillColor = nil
        shape.strokeColor = Theme.accent.cgColor
        shape.lineWidth = 2.5
        shape.lineCap = .round
        shape.lineJoin = .round
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        shape.frame = bounds
        updatePath()
    }

    private func updatePath() {
        let b = bounds.insetBy(dx: 7, dy: 7)
        guard b.width > 0 else { return }
        let p = CGMutablePath()
        switch pointing {
        case .left:
            p.move(to: CGPoint(x: b.maxX - 3, y: b.maxY)); p.addLine(to: CGPoint(x: b.minX + 3, y: b.midY))
            p.addLine(to: CGPoint(x: b.maxX - 3, y: b.minY))
        case .right:
            p.move(to: CGPoint(x: b.minX + 3, y: b.maxY)); p.addLine(to: CGPoint(x: b.maxX - 3, y: b.midY))
            p.addLine(to: CGPoint(x: b.minX + 3, y: b.minY))
        case .up:
            p.move(to: CGPoint(x: b.minX, y: b.midY - 3)); p.addLine(to: CGPoint(x: b.midX, y: b.maxY - 2))
            p.addLine(to: CGPoint(x: b.maxX, y: b.midY - 3))
        }
        shape.path = p
        if shape.animation(forKey: "nudge") != nil { start() }
    }

    func start() {
        shape.removeAllAnimations()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { shape.opacity = 1; return }
        let dx: CGFloat = pointing == .left ? -5 : pointing == .right ? 5 : 0
        let dy: CGFloat = pointing == .up ? 5 : 0
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = CATransform3DIdentity
        move.toValue = CATransform3DMakeTranslation(dx, dy, 0)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0.45
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = 0.7
        group.autoreverses = true
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shape.add(group, forKey: "nudge")
    }

    func stop() { shape.removeAllAnimations() }
}
