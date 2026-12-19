import AppKit

/// Rex-style find pill at the top right of a pane: field, "n/m" count, ↑ ↓ and ✕.
/// It only sends `find` requests; the daemon owns the search and reports the state back
/// in `screen.find`, which `update(_:)` shows.
final class FindBar: NSView, NSTextFieldDelegate, ThemeRefreshing {
    let field = NSTextField()
    private let count = NSTextField(labelWithString: "")
    private let divider = NSView()
    private var buttons: [NSButton] = []

    /// Called with the query on every edit, and with a step for ↑ ↓ ↵ ⇧↵.
    var onQuery: ((String) -> Void)?
    var onStep: ((String) -> Void)?
    var onClose: (() -> Void)?

    static let size = NSSize(width: 300, height: 36)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Self.size.height / 2
        layer?.backgroundColor = Theme.findBG.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = Theme.findBorder.cgColor
        shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.45)
            s.shadowBlurRadius = 14
            s.shadowOffset = NSSize(width: 0, height: -4)
            return s
        }()

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = Theme.textBright
        field.placeholderAttributedString = NSAttributedString(string: "Find", attributes: [
            .foregroundColor: Theme.textMuted, .font: NSFont.systemFont(ofSize: 13),
        ])
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        addSubview(field)

        count.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        count.textColor = Theme.textMuted
        count.alignment = .right
        addSubview(count)

        divider.wantsLayer = true
        divider.layer?.backgroundColor = Theme.findBorder.cgColor
        addSubview(divider)

        let specs: [(String, String, Selector)] = [
            ("chevron.up", "Older match (↵)", #selector(up)),
            ("chevron.down", "Newer match (⇧↵)", #selector(down)),
            ("xmark", "Close (⎋)", #selector(close)),
        ]
        for (sym, tip, sel) in specs {
            let b = NSButton(image: NSImage(systemSymbolName: sym, accessibilityDescription: tip)!
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))!, target: self, action: sel)
            b.isBordered = false
            b.contentTintColor = Theme.textMuted
            b.toolTip = tip
            buttons.append(b)
            addSubview(b)
        }
    }
    func refreshTheme() {
        layer?.backgroundColor = Theme.findBG.cgColor
        layer?.borderColor = Theme.findBorder.cgColor
        field.textColor = Theme.textBright
        field.placeholderAttributedString = NSAttributedString(string: "Find", attributes: [
            .foregroundColor: Theme.textMuted, .font: NSFont.systemFont(ofSize: 13),
        ])
        count.textColor = Theme.textMuted
        divider.layer?.backgroundColor = Theme.findBorder.cgColor
        for b in buttons { b.contentTintColor = Theme.textMuted }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = bounds.height
        var x = bounds.width - 12
        for b in buttons.reversed() {
            b.frame = NSRect(x: x - 20, y: (h - 20) / 2, width: 20, height: 20)
            x -= 24
        }
        divider.frame = NSRect(x: x - 2, y: 9, width: 1, height: h - 18)
        x -= 10
        count.sizeToFit()
        let cw = max(count.frame.width, 20)
        count.frame = NSRect(x: x - cw, y: (h - count.frame.height) / 2, width: cw, height: count.frame.height)
        x -= cw + 8
        let fh = field.intrinsicContentSize.height
        field.frame = NSRect(x: 14, y: (h - fh) / 2, width: max(40, x - 14), height: fh)
    }

    /// Shows the daemon's find state: "selected/total", "0/0", or nothing before typing.
    func update(_ f: FindInfo?) {
        let q = field.stringValue
        if q.isEmpty { count.stringValue = "" }
        else if let f, f.query.caseInsensitiveCompare(q) == .orderedSame {
            count.stringValue = "\(f.selected)/\(f.total)"
            count.textColor = f.total == 0 ? Theme.findNoMatch : Theme.textMuted
        }
        needsLayout = true
    }

    func focus(selectAll: Bool = true) {
        window?.makeFirstResponder(field)
        if selectAll { field.currentEditor()?.selectAll(nil) }
    }

    var isEditing: Bool { field.currentEditor() != nil && window?.firstResponder === field.currentEditor() }

    @objc private func up() { onStep?("next") }      // older matches are higher on screen
    @objc private func down() { onStep?("previous") }
    @objc private func close() { onClose?() }

    func controlTextDidChange(_ obj: Notification) {
        onQuery?(field.stringValue)
        update(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            onStep?(shift ? "previous" : "next")
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }
}
