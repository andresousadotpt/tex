import AppKit
import Carbon.HIToolbox

// Copy mode (⇧⌘C), Quick Look (⌘Y) and Insert Path (⌃⌘I) on the focused pane.
// Logic: CopyMode.swift, QuickLook.swift, PathInsert.swift; view side: TerminalView.
extension MainWindowController {
    /// ⇧⌘C enters copy mode; pressed again while in it, leaves it.
    @objc func enterCopyMode(_ sender: Any?) {
        guard let t = focusedCard?.terminal else { NSSound.beep(); return }
        if t.isInCopyMode { t.exitCopyMode() } else { t.enterCopyMode() }
    }

    @objc func quickLook(_ sender: Any?) {
        guard let t = focusedCard?.terminal else { NSSound.beep(); return }
        t.quickLookLinks()
    }

    /// Open panel as a sheet (files and folders, several at once); the choice is pasted
    /// into the pane shell-quoted. Cancel does nothing.
    @objc func insertPath(_ sender: Any?) {
        guard let window, let t = focusedCard?.terminal, let pid = t.paneID, !t.isInCopyMode else { NSSound.beep(); return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.prompt = "Insert"
        panel.message = "Choose files or folders to insert their paths"
        if let cwd = model.pane(pid)?.cwd, cwd.hasPrefix("/") { panel.directoryURL = URL(fileURLWithPath: cwd, isDirectory: true) }
        panel.beginSheetModal(for: window) { [weak t, weak window] r in
            guard let t else { return }
            if r == .OK { t.insertPaths(panel.urls.map(\.path)) } else { window?.makeFirstResponder(t) }
        }
    }

    func validateTerminalTools(_ item: NSMenuItem) -> Bool? {
        let t = focusedCard?.terminal
        switch item.action {
        case #selector(enterCopyMode(_:)):
            item.state = t?.isInCopyMode == true ? .on : .off
            return t?.canEnterCopyMode ?? false
        case #selector(quickLook(_:)):
            return t?.canEnterCopyMode ?? false
        case #selector(insertPath(_:)):
            guard let t, let p = t.paneID, !t.isInCopyMode else { return false }
            return model.isConnected && (model.pane(p)?.isRunning ?? false)
        default: return nil
        }
    }
}

extension CopyKey {
    /// The copy-mode key for a key event; nil for keys copy mode ignores (⌘ combos…).
    init?(event e: NSEvent) {
        let f = e.modifierFlags
        if f.contains(.command) { return nil }
        switch Int(e.keyCode) {
        case kVK_Escape: self = .escape; return
        case kVK_Return, kVK_ANSI_KeypadEnter: self = .enter; return
        case kVK_Delete: self = .backspace; return
        case kVK_UpArrow: self = .up; return
        case kVK_DownArrow: self = .down; return
        case kVK_LeftArrow: self = .left; return
        case kVK_RightArrow: self = .right; return
        case kVK_PageUp: self = .pageUp; return
        case kVK_PageDown: self = .pageDown; return
        case kVK_Home: self = .home; return
        case kVK_End: self = .end; return
        default: break
        }
        if f.contains(.control) {
            guard let c = e.charactersIgnoringModifiers?.lowercased().first else { return nil }
            self = .ctrl(c); return
        }
        guard let s = e.characters, s.count == 1, let c = s.first,
              c.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f && !(0xF700...0xF8FF).contains($0.value) })
        else { return nil }
        self = .char(c)
    }
}

/// The small "COPY" pill in a pane's bottom-right corner while copy mode is on.
final class CopyBadgeView: NSView {
    var text = "" { didSet { if text != oldValue { needsDisplay = true } } }
    private var attrs: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: Theme.cardBG]
    }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var fittingSize: NSSize {
        let s = (text as NSString).size(withAttributes: attrs)
        return NSSize(width: ceil(s.width) + 14, height: ceil(s.height) + 4)
    }
    override func draw(_ dirtyRect: NSRect) {
        Theme.accent.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: NSPoint(x: 7, y: (bounds.height - s.height) / 2), withAttributes: attrs)
    }
}
