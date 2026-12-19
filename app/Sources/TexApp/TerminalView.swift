import AppKit
import CoreText

protocol TerminalViewDelegate: AnyObject {
    func terminalDidFocus(_ view: TerminalView)
}

/// Draws one pane's cell grid (from `screen` events) and turns keyboard/mouse input into
/// `key` / `paste` / `scroll` / `resize` messages. No VT parsing happens here.
final class TerminalView: NSView, NSTextInputClient, ScreenConsumer, NSMenuItemValidation {
    weak var delegate: TerminalViewDelegate?
    private let model = AppModel.shared

    var paneID: String? {
        didSet {
            guard paneID != oldValue else { return }
            if let old = oldValue { model.unregister(self, pane: old) }
            rowCache.removeAll()
            clearSelection()
            bindIfPossible()
            needsDisplay = true
        }
    }

    /// Dims the content of unfocused panes in a split.
    var dimmed = false { didSet { if dimmed != oldValue { alphaValue = dimmed ? 0.5 : 1 } } }
    var isFocusedPane = false { didSet { if isFocusedPane != oldValue { resetBlink(); needsDisplay = true } } }

    let inset = NSEdgeInsets(top: 4, left: 16, bottom: 8, right: 12)

    private var fonts: TerminalFonts { .shared }
    private var buffer: TerminalBuffer? { paneID.map { model.buffer(for: $0) } }

    // Per-row render cache, rebuilt only for dirty rows.
    private struct TextItem { var line: CTLine; var x: CGFloat }
    private struct DecoItem { var x: CGFloat; var w: CGFloat; var color: CGColor; var underline: Int; var strike: Bool }
    private struct RowRender { var bgs: [(CGFloat, CGFloat, CGColor)]; var texts: [TextItem]; var decos: [DecoItem] }
    private var rowCache: [Int: RowRender] = [:]

    // Input method state.
    private var markedText = NSMutableAttributedString()
    private var keyTextAccumulator: [String]?
    private var markedChangedInKey = false

    // Selection in viewport cell coordinates.
    private var selAnchor: (x: Int, y: Int)?
    private var selHead: (x: Int, y: Int)?

    private var scrollAccum: CGFloat = 0
    private var blinkOn = true
    /// Key whose release isn't reported because its press was sent as raw input.
    private var swallowKeyUp: UInt16?
    private var blinkTimer: Timer?
    private var resizeWork: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        NotificationCenter.default.addObserver(self, selector: #selector(fontChanged),
                                               name: TerminalFonts.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(connectionChanged),
                                               name: AppModel.connectionChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(prefsChanged),
                                               name: TerminalPrefs.changed, object: nil)
    }

    @objc private func prefsChanged() { resetBlink(); needsDisplay = true }
    required init?(coder: NSCoder) { fatalError() }

    deinit { blinkTimer?.invalidate() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    // MARK: binding

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let p = paneID { model.unregister(self, pane: p) }
            blinkTimer?.invalidate(); blinkTimer = nil
        } else {
            bindIfPossible()
            resetBlink()
        }
    }

    private func bindIfPossible() {
        guard window != nil, let p = paneID else { return }
        model.register(self, pane: p)
    }

    @objc private func connectionChanged() { if window != nil { bindIfPossible() } }

    @objc private func fontChanged() {
        rowCache.removeAll()
        needsDisplay = true
        scheduleResize(immediate: true)
    }

    var attachSize: (cols: Int, rows: Int) {
        let w = bounds.width - inset.left - inset.right
        let h = bounds.height - inset.top - inset.bottom
        return (max(2, Int(w / fonts.cellWidth)), max(1, Int(h / fonts.cellHeight)))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { scheduleResize(immediate: false) }
    }

    private func scheduleResize(immediate: Bool) {
        resizeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.window != nil, let p = self.paneID else { return }
            self.model.sizeChanged(self, pane: p)
        }
        resizeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (immediate ? 0 : 0.06), execute: w)
    }

    func screenUpdated(dirty: IndexSet?) {
        guard let dirty else {
            rowCache.removeAll()
            clearSelection()
            needsDisplay = true
            return
        }
        for y in dirty {
            rowCache[y] = nil
            setNeedsDisplay(rowRect(y).insetBy(dx: 0, dy: -1))
        }
    }

    // MARK: geometry

    private func rowRect(_ y: Int) -> NSRect {
        NSRect(x: 0, y: inset.top + CGFloat(y) * fonts.cellHeight, width: bounds.width, height: fonts.cellHeight)
    }

    private func cellAt(_ p: NSPoint) -> (x: Int, y: Int) {
        let b = buffer
        let x = Int(((p.x - inset.left) / fonts.cellWidth).rounded(.down))
        let y = Int(((p.y - inset.top) / fonts.cellHeight).rounded(.down))
        return (min(max(0, x), (b?.cols ?? 80)), min(max(0, y), (b?.rows ?? 24) - 1))
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let bgColor = buffer?.bg ?? Theme.cardBG.cgColor
        ctx.setFillColor(bgColor)
        ctx.fill(dirtyRect)
        guard let buf = buffer, buf.hasContent else { return }

        let ch = fonts.cellHeight, cw = fonts.cellWidth
        let first = max(0, Int((dirtyRect.minY - inset.top) / ch))
        let last = min(buf.rows - 1, Int((dirtyRect.maxY - inset.top) / ch))
        guard first <= last else { return }

        let sel = normalizedSelection()
        for y in first...last {
            let top = inset.top + CGFloat(y) * ch
            let r = render(row: y, buf: buf)
            for (x, w, c) in r.bgs {
                ctx.setFillColor(c)
                ctx.fill(CGRect(x: inset.left + x, y: top, width: w, height: ch))
            }
            if let sel, y >= sel.0.y, y <= sel.1.y {
                let c0 = y == sel.0.y ? sel.0.x : 0
                let c1 = y == sel.1.y ? sel.1.x : buf.cols
                if c1 > c0 {
                    ctx.setFillColor(Theme.accent.withAlphaComponent(0.28).cgColor)
                    ctx.fill(CGRect(x: inset.left + CGFloat(c0) * cw, y: top, width: CGFloat(c1 - c0) * cw, height: ch))
                }
            }
            let baseline = top + fonts.ascent
            for t in r.texts { drawLine(t.line, ctx: ctx, x: inset.left + t.x, baseline: baseline) }
            for d in r.decos {
                ctx.setFillColor(d.color)
                if d.underline > 0 {
                    ctx.fill(CGRect(x: inset.left + d.x, y: baseline + 2, width: d.w, height: 1))
                    if d.underline == 2 { ctx.fill(CGRect(x: inset.left + d.x, y: baseline + 4, width: d.w, height: 1)) }
                }
                if d.strike {
                    ctx.fill(CGRect(x: inset.left + d.x, y: top + ch / 2, width: d.w, height: 1))
                }
            }
        }
        drawCursor(ctx: ctx, buf: buf)
    }

    private func drawLine(_ line: CTLine, ctx: CGContext, x: CGFloat, baseline: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: baseline)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private func drawCursor(ctx: CGContext, buf: TerminalBuffer) {
        let c = buf.cursor
        let showMarked = markedText.length > 0
        guard (c.visible || showMarked), buf.scrollOffset == 0, c.y >= 0, c.y < buf.rows else { return }
        let cw = fonts.cellWidth, ch = fonts.cellHeight
        let x = inset.left + CGFloat(c.x) * cw
        let top = inset.top + CGFloat(c.y) * ch
        if showMarked {
            let attr = NSMutableAttributedString(attributedString: markedText)
            attr.addAttributes([.font: fonts.regular, .foregroundColor: NSColor(cgColor: buf.fg) ?? .white,
                                .underlineStyle: NSUnderlineStyle.single.rawValue],
                               range: NSRange(location: 0, length: attr.length))
            let line = CTLineCreateWithAttributedString(attr)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.setFillColor(buf.bg)
            ctx.fill(CGRect(x: x, y: top, width: CGFloat(w) + 2, height: ch))
            drawLine(line, ctx: ctx, x: x, baseline: top + fonts.ascent)
            return
        }
        if c.blink && TerminalPrefs.cursorBlink && isFocusedPane && !blinkOn { return }
        ctx.setFillColor(buf.cursorColor)
        let cellW = CGFloat(buf.cell(c.x, c.y)?.2 ?? 1) * cw
        switch c.style {
        case "bar":
            ctx.fill(CGRect(x: x, y: top + 1, width: 2, height: ch - 2))
        case "underline":
            ctx.fill(CGRect(x: x, y: top + ch - 2, width: cellW, height: 2))
        default:
            let rect = CGRect(x: x, y: top, width: cellW, height: ch)
            if isFocusedPane && window?.isKeyWindow == true {
                ctx.fill(rect)
                if let (g, s, _) = buf.cell(c.x, c.y), g != " " {
                    let st = model.style(s)
                    let line = makeLine(g, style: st, color: buf.bg, kern: 0)
                    drawLine(line, ctx: ctx, x: x, baseline: top + fonts.ascent)
                }
            } else {
                ctx.setStrokeColor(buf.cursorColor)
                ctx.setLineWidth(1)
                ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
            }
        }
    }

    private func makeLine(_ s: String, style st: ResolvedStyle, color: CGColor, kern: CGFloat) -> CTLine {
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): fonts.font(bold: st.bold, italic: st.italic),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        if kern != 0 { attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = kern }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    private func render(row y: Int, buf: TerminalBuffer) -> RowRender {
        if let r = rowCache[y] { return r }
        let cw = fonts.cellWidth
        let kern = cw - fonts.advance
        var r = RowRender(bgs: [], texts: [], decos: [])
        var col = 0
        for run in buf.lines[y] {
            let st = model.style(run.style)
            let x0 = CGFloat(col) * cw
            let w = CGFloat(run.cells) * cw
            if let bg = st.bg, bg != buf.bg { r.bgs.append((x0, w, bg)) }
            var fg = st.fg ?? buf.fg
            if st.dim { fg = fg.copy(alpha: 0.5) ?? fg }
            if !run.isBlank {
                if run.isASCII && run.width == 1 {
                    let trimmed = run.text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                    if !trimmed.isEmpty { r.texts.append(TextItem(line: makeLine(trimmed, style: st, color: fg, kern: kern), x: x0)) }
                } else {
                    for (i, g) in run.graphemes.enumerated() where g != " " {
                        r.texts.append(TextItem(line: makeLine(g, style: st, color: fg, kern: 0),
                                                x: x0 + CGFloat(i * run.width) * cw))
                    }
                }
                if st.underline > 0 || st.strike {
                    r.decos.append(DecoItem(x: x0, w: w, color: fg, underline: st.underline, strike: st.strike))
                }
            }
            col += run.cells
        }
        rowCache[y] = r
        return r
    }

    // MARK: cursor blink

    private func resetBlink() {
        blinkOn = true
        blinkTimer?.invalidate()
        blinkTimer = nil
        guard isFocusedPane, window != nil, TerminalPrefs.cursorBlink else { return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self, let b = self.buffer, b.cursor.blink, b.cursor.visible else { return }
            self.blinkOn.toggle()
            self.setNeedsDisplay(self.rowRect(b.cursor.y))
        }
    }

    // MARK: focus

    override func becomeFirstResponder() -> Bool {
        delegate?.terminalDidFocus(self)
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    // MARK: keyboard

    private func sendKey(_ event: NSEvent, action: String, text: String?) {
        guard let p = paneID else { return }
        guard let code = KeyMap.code(for: event) else {
            // Keys outside the v1 name table: write their text raw.
            if action != "release", let t = text ?? KeyMap.cleanText(event.characters) {
                model.send(Req.input(p, t))
            }
            return
        }
        model.send(Req.key(p, key: code, mods: KeyMap.mods(event.modifierFlags), text: text, action: action))
    }

    private func jumpToBottomIfScrolled() {
        if let p = paneID, let b = buffer, b.scrollOffset > 0 {
            model.send(Req.scroll(p, lines: 0))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let pane = paneID else { return }
        let flags = event.modifierFlags

        // macOS text-editing shortcuts (⌥← word left, ⌘← line start…): Settings → Shortcuts.
        if markedText.length == 0, let text = ShortcutStore.shared.terminalText(for: event) {
            resetBlink()
            if !event.isARepeat { jumpToBottomIfScrolled(); clearSelection() }
            swallowKeyUp = event.keyCode
            model.send(Req.input(pane, text))
            return
        }

        if flags.contains(.command) { return } // menus already had their chance
        resetBlink()
        let action = event.isARepeat ? "repeat" : "press"
        if action == "press" { jumpToBottomIfScrolled(); clearSelection() }

        // Ctrl combos bypass the input method so ^C etc. are encoded by the daemon.
        if flags.contains(.control) && markedText.length == 0 {
            sendKey(event, action: action, text: nil)
            return
        }

        // ⌥ as Meta: ESC + the character the key types without ⌥ (⌥B → ESC b).
        if markedText.length == 0, TerminalPrefs.optionIsMeta(event),
           let base = KeyMap.cleanText(event.characters(byApplyingModifiers: flags.intersection(.shift))) {
            swallowKeyUp = event.keyCode
            model.send(Req.input(pane, "\u{1b}" + base))
            return
        }

        let hadMarked = markedText.length > 0
        keyTextAccumulator = []
        markedChangedInKey = false
        interpretKeyEvents([event])
        let texts = keyTextAccumulator ?? []
        keyTextAccumulator = nil

        if !texts.isEmpty {
            sendKey(event, action: action, text: texts.joined())
        } else if markedText.length > 0 || hadMarked || markedChangedInKey {
            // Composing (dead key / IME) — nothing to send yet.
        } else {
            sendKey(event, action: action, text: KeyMap.cleanText(nil))
        }
    }

    override func keyUp(with event: NSEvent) {
        if swallowKeyUp == event.keyCode { swallowKeyUp = nil; return }
        guard paneID != nil, !event.modifierFlags.contains(.command), markedText.length == 0,
              KeyMap.code(for: event) != nil else { return }
        sendKey(event, action: "release", text: nil)
    }

    override func doCommand(by selector: Selector) {
        // Enter, Tab, arrows, Backspace… are sent as plain key events by keyDown.
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        markedText = NSMutableAttributedString()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(s)
        } else if let p = paneID, !s.isEmpty {
            // Text inserted outside a key event (character viewer, dictation…).
            model.send(Req.input(p, s))
        }
        needsDisplayCursorRow()
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let a = string as? NSAttributedString { markedText = NSMutableAttributedString(attributedString: a) }
        else { markedText = NSMutableAttributedString(string: (string as? String) ?? "") }
        markedChangedInKey = true
        needsDisplayCursorRow()
    }

    func unmarkText() {
        markedText = NSMutableAttributedString()
        markedChangedInKey = true
        needsDisplayCursorRow()
    }

    private func needsDisplayCursorRow() {
        if let b = buffer { setNeedsDisplay(rowRect(b.cursor.y)) }
    }

    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }
    func hasMarkedText() -> Bool { markedText.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let c = buffer?.cursor ?? CursorInfo()
        let r = NSRect(x: inset.left + CGFloat(c.x) * fonts.cellWidth,
                       y: inset.top + CGFloat(c.y) * fonts.cellHeight,
                       width: fonts.cellWidth, height: fonts.cellHeight)
        guard let window else { return r }
        return window.convertToScreen(convert(r, to: nil))
    }

    // MARK: mouse & selection

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let c = cellAt(p)
        if event.clickCount == 2 { selectWord(at: c); return }
        if event.clickCount >= 3 {
            selAnchor = (0, c.y); selHead = (buffer?.cols ?? 0, c.y); needsDisplay = true; return
        }
        clearSelection()
        selAnchor = c
        selHead = c
    }

    override func mouseDragged(with event: NSEvent) {
        guard selAnchor != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        var c = cellAt(p)
        // Include the cell under the pointer when dragging right/down.
        if let a = selAnchor, (c.y > a.y || (c.y == a.y && c.x >= a.x)) { c.x = min(c.x + 1, buffer?.cols ?? c.x + 1) }
        selHead = c
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let a = selAnchor, let h = selHead, a == h { clearSelection() }
    }

    private func selectWord(at c: (x: Int, y: Int)) {
        guard let buf = buffer else { return }
        let chars = (0..<buf.cols).map { buf.cell($0, c.y)?.0 ?? " " }
        guard c.x < chars.count, chars[c.x] != " " else { return }
        var s = c.x, e = c.x
        while s > 0 && chars[s - 1] != " " { s -= 1 }
        while e + 1 < chars.count && chars[e + 1] != " " { e += 1 }
        selAnchor = (s, c.y); selHead = (e + 1, c.y)
        needsDisplay = true
    }

    private func clearSelection() {
        if selAnchor != nil { needsDisplay = true }
        selAnchor = nil; selHead = nil
    }

    private func normalizedSelection() -> ((x: Int, y: Int), (x: Int, y: Int))? {
        guard let a = selAnchor, let h = selHead, !(a == h) else { return nil }
        return (a.y < h.y || (a.y == h.y && a.x <= h.x)) ? (a, h) : (h, a)
    }

    var selectedText: String? {
        guard let (s, e) = normalizedSelection(), let buf = buffer else { return nil }
        var lines: [String] = []
        for y in s.y...e.y {
            let c0 = y == s.y ? s.x : 0
            let c1 = y == e.y ? e.x : buf.cols
            var t = buf.rowText(y, from: c0, to: c1)
            while t.hasSuffix(" ") { t.removeLast() }
            lines.append(t)
        }
        return lines.joined(separator: "\n")
    }

    @objc func copy(_ sender: Any?) {
        guard let t = selectedText, !t.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard let p = paneID, let t = NSPasteboard.general.string(forType: .string), !t.isEmpty else { return }
        jumpToBottomIfScrolled()
        model.send(Req.paste(p, t))
    }

    override func selectAll(_ sender: Any?) {
        guard let buf = buffer else { return }
        selAnchor = (0, 0); selHead = (buf.cols, buf.rows - 1)
        needsDisplay = true
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copy(_:)) { return normalizedSelection() != nil }
        if item.action == #selector(paste(_:)) { return paneID != nil }
        return true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let p = paneID else { return }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / fonts.cellHeight : event.scrollingDeltaY * 3
        scrollAccum += dy
        let lines = Int(scrollAccum.rounded(.towardZero))
        guard lines != 0 else { return }
        scrollAccum -= CGFloat(lines)
        // Wheel up (positive delta) → negative lines = into scrollback.
        model.send(Req.scroll(p, lines: -lines))
    }
}
