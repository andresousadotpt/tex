import AppKit
import CoreText
import Quartz

protocol TerminalViewDelegate: AnyObject {
    func terminalDidFocus(_ view: TerminalView)
}

/// Draws one pane's cell grid (from `screen` events) and turns keyboard/mouse input into
/// `key` / `paste` / `scroll` / `resize` messages. No VT parsing happens here.
final class TerminalView: NSView, NSTextInputClient, ScreenConsumer, NSMenuItemValidation {
    weak var delegate: TerminalViewDelegate?
    /// Called when the daemon's find state for this pane changes.
    var onFindChanged: ((FindInfo?) -> Void)?
    private var lastFind: FindInfo?
    private let model = AppModel.shared

    var paneID: String? {
        didSet {
            guard paneID != oldValue else { return }
            if copyMode != nil { exitCopyMode(restore: false, buffer: oldValue.map { model.buffer(for: $0) }) }
            quickLookItems = nil
            if let old = oldValue { model.unregister(self, pane: old) }
            rowCache.removeAll()
            clearSelection()
            bindIfPossible()
            needsDisplay = true
        }
    }

    /// Dims the content of unfocused panes in a split.
    var dimmed = false { didSet { if dimmed != oldValue { applyDim() } } }
    var isFocusedPane = false { didSet { if isFocusedPane != oldValue { resetBlink(); needsDisplay = true } } }

    /// Padding around the cell grid (Settings → Appearance → Padding).
    var inset: NSEdgeInsets { look.insets }
    private var look: TerminalAppearanceSettings { TerminalAppearance.shared.settings }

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
    /// What the last click selects by, and the span it first selected; drags extend by it.
    private var selUnit: SelectionUnit = .char
    private var selOrigin: SelectionUnit.Span?

    private var scrollAccum: CGFloat = 0
    private var blinkOn = true
    /// Key whose release isn't reported because its press was sent as raw input.
    private var swallowKeyUp: UInt16?
    private var blinkTimer: Timer?
    private var resizeWork: DispatchWorkItem?

    // Cursor motion (smooth movement and shader effects). Only set while animating; the
    // display link runs only then, so an idle pane does no work.
    private var cursorGlide: CursorGlide?
    private var cursorEffect: CursorEffect?
    private var lastCursorRect: CGRect?
    private var animationLink: CADisplayLink?

    // Copy mode (CopyMode.swift): keys drive `copyMode` instead of the shell.
    private(set) var copyMode: CopyModeState?
    /// Where the viewport was when copy mode started.
    private var copyEntry: (top: Int, offset: Int)?
    /// Viewport top we asked the daemon for and haven't seen yet.
    private var copyRequestedTop: (top: Int, at: Date)?
    private var copySeek: CopySeek?
    private let copyBadge = CopyBadgeView()

    /// Items QLPreviewPanel shows while this view controls it.
    private var quickLookItems: QuickLookItems?

    // ⌘-click links (ScreenLinks.swift). `linkMode` is on while ⌘ is held over this view.
    private var linkMode = false
    private var screenLinks: [ScreenLink] = []
    private var hoverLink: ScreenLink?
    /// The link a ⌘-click went down on; it opens if the button comes up on it too.
    private var pressedLink: ScreenLink?
    private var linkStatCache: [String: (exists: Bool, isDir: Bool)] = [:]
    /// Other worktrees of the pane's repository, read once per link mode and folder.
    private var linkWorktrees: (cwd: String?, folders: [String])?
    private let hoverCard = LinkHoverCard()
    /// Shows the hover card once the pointer has rested on a link for `hoverCardDelay`.
    private var hoverCardTimer: Timer?
    private static let hoverCardDelay: TimeInterval = 1.2
    private var linkTracking: NSTrackingArea?
    private var lastMouse: NSPoint?
    /// The terminal under the pointer, which gets ⌘ presses and releases.
    private static weak var hovered: TerminalView?
    private static var flagsMonitor: Any?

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
        copyBadge.isHidden = true
        addSubview(copyBadge)
        hoverCard.isHidden = true
        addSubview(hoverCard)
        NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: nil)
        Self.installFlagsMonitor()
    }

    @objc private func prefsChanged() {
        rowCache.removeAll()
        applyDim()
        resetBlink()
        needsDisplay = true
    }

    private func applyDim() { alphaValue = look.paneAlpha(dimmed: dimmed) }
    required init?(coder: NSCoder) { fatalError() }

    deinit { blinkTimer?.invalidate(); animationLink?.invalidate() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { !Appearance.shared.isGlass }

    // MARK: binding

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            if let p = paneID { model.unregister(self, pane: p) }
            blinkTimer?.invalidate(); blinkTimer = nil
            stopCursorAnimation()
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
        stopCursorAnimation()
        needsDisplay = true
        scheduleResize(immediate: true)
    }

    /// (0, 0) until the view has been laid out. A new card joins the window with a zero
    /// frame, and attaching at that size would shrink the pty to 2×1 and back on every tab
    /// switch, so the program redraws twice and the pane blinks.
    var attachSize: (cols: Int, rows: Int) {
        guard bounds.width >= 1, bounds.height >= 1 else { return (0, 0) }
        let w = bounds.width - inset.left - inset.right
        let h = bounds.height - inset.top - inset.bottom
        return (max(2, Int(w / fonts.cellWidth)), max(1, Int(h / fonts.cellHeight)))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        let first = frame.size.width < 1 || frame.size.height < 1
        super.setFrameSize(newSize)
        // The first real size attaches at once; later ones are debounced (live resize).
        if changed { scheduleResize(immediate: first) }
        positionCopyBadge()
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
        if linkMode { refreshLinks() }
        if let f = buffer?.find, f != lastFind || lastFind == nil {
            if f.query.isEmpty != (lastFind?.query.isEmpty ?? true) { needsDisplay = true }
            lastFind = f; onFindChanged?(f)
        } else if buffer?.find == nil, lastFind != nil {
            // The whole screen was dimmed: repaint it all, not just the dirty rows.
            lastFind = nil; onFindChanged?(nil); needsDisplay = true
        }
        if copyMode != nil { copyScreenUpdated() }
        defer { trackCursorMove() }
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

    /// The cell under `p`, or nil outside the grid.
    private func cellIfInside(_ p: NSPoint) -> (x: Int, y: Int)? {
        guard let b = buffer else { return nil }
        let fx = (p.x - inset.left) / fonts.cellWidth, fy = (p.y - inset.top) / fonts.cellHeight
        guard fx >= 0, fy >= 0, Int(fx) < b.cols, Int(fy) < b.rows else { return nil }
        return (Int(fx), Int(fy))
    }

    // MARK: drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if Appearance.shared.isGlass {
            // Keep the terminal dark like Rex: only a trace of the blurred desktop shows through.
            ctx.clear(dirtyRect)
            ctx.setFillColor((buffer?.bg ?? Theme.cardBG.cgColor).copy(alpha: Theme.glassTerminalAlpha) ?? Theme.cardBG.cgColor)
            ctx.fill(dirtyRect)
        } else {
            ctx.setFillColor(buffer?.bg ?? Theme.cardBG.cgColor)
            ctx.fill(dirtyRect)
        }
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
            var selRect: CGRect?
            if let cm = copyMode {
                if let r = cm.selectionColumns(row: buf.topRow + y, cols: buf.cols) {
                    selRect = CGRect(x: inset.left + CGFloat(r.lowerBound) * cw, y: top, width: CGFloat(r.count) * cw, height: ch)
                }
            } else if let sel, y >= sel.0.y, y <= sel.1.y {
                let c0 = y == sel.0.y ? sel.0.x : 0
                let c1 = y == sel.1.y ? sel.1.x : buf.cols
                if c1 > c0 {
                    selRect = CGRect(x: inset.left + CGFloat(c0) * cw, y: top, width: CGFloat(c1 - c0) * cw, height: ch)
                }
            }
            // Themes with their own selection colours (Rex) draw it over the text, below.
            let colours = Appearance.shared.colors
            let themedSelection = colours.selectionBG != nil && colours.selectionFG != nil
            if let selRect, !themedSelection { fillSelection(ctx, selRect, color: Theme.accent.withAlphaComponent(0.28)) }
            let segs = buf.find?.matches.filter { $0.y == y } ?? []
            for m in segs where !m.sel {
                ctx.setFillColor(Theme.findMatch.cgColor)
                ctx.fill(CGRect(x: inset.left + CGFloat(m.x) * cw, y: top, width: CGFloat(m.w) * cw, height: ch))
            }
            let baseline = top + fonts.ascent
            for t in r.texts { drawLine(t.line, ctx: ctx, x: inset.left + t.x, baseline: baseline) }
            for m in segs where m.sel { drawSelectedMatch(m, buf: buf, ctx: ctx, top: top) }
            if let selRect, themedSelection, let bg = colours.selectionBG, let fg = colours.selectionFG {
                drawThemedSelection(selRect, row: y, buf: buf, ctx: ctx, bg: bg, fg: fg.cgColor, baseline: baseline)
            }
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
            if linkMode { drawLinks(row: y, buf: buf, ctx: ctx, top: top, baseline: baseline) }
        }
        if copyMode != nil { drawCopyCursor(ctx: ctx, buf: buf) } else {
            drawCursorEffect(ctx: ctx)
            drawCursor(ctx: ctx, buf: buf)
        }
        drawFindDim(ctx: ctx, buf: buf, dirtyRect: dirtyRect, rows: first...last)
    }

    /// While a find is active, darkens everything except the matches so they stand out.
    private func drawFindDim(ctx: CGContext, buf: TerminalBuffer, dirtyRect: NSRect, rows: ClosedRange<Int>) {
        guard let f = buf.find, !f.query.isEmpty, copySeek == nil else { return }
        let ch = fonts.cellHeight, cw = fonts.cellWidth
        ctx.saveGState()
        ctx.addRect(dirtyRect)
        for m in f.matches where rows.contains(m.y) {
            ctx.addRect(CGRect(x: inset.left + CGFloat(m.x) * cw, y: inset.top + CGFloat(m.y) * ch,
                               width: CGFloat(m.w) * cw, height: ch))
        }
        ctx.clip(using: .evenOdd)
        ctx.setFillColor(Theme.findDim.cgColor)
        ctx.fill(dirtyRect)
        ctx.restoreGState()
    }

    /// Selection highlight, with rounded corners when Settings asks for them.
    private func fillSelection(_ ctx: CGContext, _ rect: CGRect, color: NSColor) {
        ctx.setFillColor(color.cgColor)
        let r = look.selectionCornerRadius(cellHeight: fonts.cellHeight)
        if r > 0 {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        } else {
            ctx.fill(rect)
        }
    }

    /// A theme's own selection, as in Rex: a solid fill with the selected text redrawn on it
    /// in the theme's selection text colour.
    private func drawThemedSelection(_ rect: CGRect, row y: Int, buf: TerminalBuffer, ctx: CGContext,
                                     bg: NSColor, fg: CGColor, baseline: CGFloat) {
        fillSelection(ctx, rect, color: bg)
        ctx.saveGState()
        ctx.clip(to: rect)
        for t in render(row: y, buf: buf, fgOverride: fg).texts { drawLine(t.line, ctx: ctx, x: inset.left + t.x, baseline: baseline) }
        ctx.restoreGState()
    }

    /// Copy mode's own cursor: an accent block outline, distinct from the shell's cursor.
    private func drawCopyCursor(ctx: CGContext, buf: TerminalBuffer) {
        guard let cm = copyMode else { return }
        let y = cm.cursor.row - buf.topRow
        guard y >= 0, y < buf.rows else { return }
        let cw = fonts.cellWidth
        let w = CGFloat(max(1, buf.cell(cm.cursor.col, y)?.2 ?? 1)) * cw
        let rect = CGRect(x: inset.left + CGFloat(cm.cursor.col) * cw, y: inset.top + CGFloat(y) * fonts.cellHeight,
                          width: w, height: fonts.cellHeight)
        ctx.setFillColor(Theme.accent.withAlphaComponent(0.35).cgColor)
        ctx.fill(rect)
        ctx.setStrokeColor(Theme.accent.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(rect.insetBy(dx: 0.75, dy: 0.75))
    }

    /// The selected find match: solid yellow with the cell text redrawn dark on top.
    private func drawSelectedMatch(_ m: FindSegment, buf: TerminalBuffer, ctx: CGContext, top: CGFloat) {
        let cw = fonts.cellWidth
        ctx.setFillColor(Theme.findSelected.cgColor)
        ctx.fill(CGRect(x: inset.left + CGFloat(m.x) * cw, y: top, width: CGFloat(m.w) * cw, height: fonts.cellHeight))
        var x = m.x
        while x < m.x + m.w {
            guard let (g, st, w) = buf.cell(x, m.y) else { break }
            if g != " " {
                let line = makeLine(g, style: model.style(st), color: Theme.findSelectedText.cgColor, kern: 0)
                drawLine(line, ctx: ctx, x: inset.left + CGFloat(x) * cw, baseline: top + fonts.ascent)
            }
            x += max(1, w)
        }
    }

    private func drawLine(_ line: CTLine, ctx: CGContext, x: CGFloat, baseline: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: baseline)
        ctx.scaleBy(x: 1, y: -1)
        // The text matrix isn't part of the saved graphics state: don't inherit one another
        // view left in a shared context (cacheDisplay snapshots draw every view into one).
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Where the shell cursor rests now and its resolved shape, or nil when it isn't drawn.
    private func cursorTarget(_ buf: TerminalBuffer) -> (rect: CGRect, shape: CursorShape)? {
        let c = buf.cursor
        guard copyMode == nil, buf.hasContent, c.visible, buf.scrollOffset == 0, c.y >= 0, c.y < buf.rows else { return nil }
        let cw = fonts.cellWidth
        let cell = CGRect(x: inset.left + CGFloat(c.x) * cw, y: inset.top + CGFloat(c.y) * fonts.cellHeight,
                          width: CGFloat(max(1, buf.cell(c.x, c.y)?.2 ?? 1)) * cw, height: fonts.cellHeight)
        let shape = look.cursorShape(program: c.style)
        return (CursorGeometry.rect(shape: shape, cell: cell, thickness: look.thickness), shape)
    }

    private func drawCursor(ctx: CGContext, buf: TerminalBuffer) {
        let c = buf.cursor
        if markedText.length > 0 {
            guard buf.scrollOffset == 0, c.y >= 0, c.y < buf.rows else { return }
            let x = inset.left + CGFloat(c.x) * fonts.cellWidth
            let top = inset.top + CGFloat(c.y) * fonts.cellHeight
            let attr = NSMutableAttributedString(attributedString: markedText)
            attr.addAttributes([.font: fonts.regular, .foregroundColor: NSColor(cgColor: buf.fg) ?? .white,
                                .underlineStyle: NSUnderlineStyle.single.rawValue],
                               range: NSRange(location: 0, length: attr.length))
            let line = CTLineCreateWithAttributedString(attr)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.setFillColor(buf.bg)
            ctx.fill(CGRect(x: x, y: top, width: CGFloat(w) + 2, height: fonts.cellHeight))
            drawLine(line, ctx: ctx, x: x, baseline: top + fonts.ascent)
            return
        }
        guard let (target, shape) = cursorTarget(buf) else { return }
        if look.cursorBlinks(programBlink: c.blink) && isFocusedPane && !blinkOn { return }
        var rect = target
        if let g = cursorGlide, g.to == target { rect = g.rect(at: CACurrentMediaTime()) }
        let radius = CursorGeometry.cornerRadius(shape: shape, rect: rect, rounded: look.cursorRounded)
        let active = isFocusedPane && window?.isKeyWindow == true
        if shape == .block && !active {
            let r = rect.insetBy(dx: 0.5, dy: 0.5)
            ctx.setStrokeColor(buf.cursorColor)
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil))
            ctx.strokePath()
            return
        }
        ctx.setFillColor(buf.cursorColor)
        if radius > 0 {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        } else {
            ctx.fill(rect)
        }
        // A resting block shows the character under it in the background colour.
        if shape == .block, rect == target, let (g, s, _) = buf.cell(c.x, c.y), g != " " {
            let line = makeLine(g, style: model.style(s), color: buf.bg, kern: 0)
            drawLine(line, ctx: ctx, x: target.minX, baseline: target.minY + fonts.ascent)
        }
    }

    /// The Trail / Glow cursor shader, while one is running.
    private func drawCursorEffect(ctx: CGContext) {
        guard let e = cursorEffect, let f = e.frame(at: CACurrentMediaTime()), f.alpha > 0 else { return }
        let accent = Theme.accent
        switch f.shape {
        case let .trail(tail, head):
            ctx.addPath(CursorEffect.hull(tail, head))
            ctx.setFillColor(accent.withAlphaComponent(f.alpha).cgColor)
            ctx.fillPath()
        case let .glow(rect, radius):
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: radius, color: accent.withAlphaComponent(f.alpha).cgColor)
            ctx.setFillColor(accent.withAlphaComponent(f.alpha * 0.4).cgColor)
            let r = rect.insetBy(dx: -2, dy: -2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
        }
    }

    // MARK: cursor motion

    /// Starts a glide and/or shader effect when the focused pane's cursor moved.
    private func trackCursorMove() {
        guard let buf = buffer, let target = cursorTarget(buf)?.rect else { lastCursorRect = nil; return }
        let old = lastCursorRect
        lastCursorRect = target
        guard let old, old != target, isFocusedPane, window != nil else { return }
        let now = CACurrentMediaTime()
        if look.cursorGlides {
            let g = cursorGlide?.retargeted(to: target, at: now) ?? CursorGlide(from: old, to: target, start: now)
            setNeedsDisplay(g.from.union(g.to).insetBy(dx: -1, dy: -1))
            cursorGlide = g
        }
        if old.origin != target.origin, let e = CursorEffect.start(look.cursorShader, from: old, to: target, at: now) {
            if let prev = cursorEffect { setNeedsDisplay(prev.bounds) }
            cursorEffect = e
        }
        if cursorGlide != nil || cursorEffect != nil { startCursorAnimation() }
    }

    private func startCursorAnimation() {
        guard animationLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(cursorAnimationTick(_:)))
        link.add(to: .main, forMode: .common)
        animationLink = link
    }

    @objc private func cursorAnimationTick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        var dirty = CGRect.null
        if let g = cursorGlide {
            dirty = dirty.union(g.from.union(g.to).insetBy(dx: -1, dy: -1))
            if g.isFinished(at: now) { cursorGlide = nil }
        }
        if let e = cursorEffect {
            dirty = dirty.union(e.bounds)
            if e.isFinished(at: now) { cursorEffect = nil }
        }
        if !dirty.isNull { setNeedsDisplay(dirty) }
        if cursorGlide == nil && cursorEffect == nil { stopCursorAnimation() }
    }

    private func stopCursorAnimation() {
        animationLink?.invalidate()
        animationLink = nil
        if let g = cursorGlide { setNeedsDisplay(g.from.union(g.to).insetBy(dx: -1, dy: -1)) }
        if let e = cursorEffect { setNeedsDisplay(e.bounds) }
        cursorGlide = nil
        cursorEffect = nil
    }

    private func makeLine(_ s: String, style st: ResolvedStyle, color: CGColor, kern: CGFloat) -> CTLine {
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): fonts.font(bold: st.bold, italic: st.italic),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        if kern != 0 { attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = kern }
        if !look.ligatures { attrs[NSAttributedString.Key(kCTLigatureAttributeName as String)] = Ligatures.attribute(false) }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    /// Builds (and caches) a row's backgrounds, text and decorations. With `fgOverride`, every
    /// glyph uses that colour (selected text) and the result isn't cached.
    private func render(row y: Int, buf: TerminalBuffer, fgOverride: CGColor? = nil) -> RowRender {
        if fgOverride == nil, let r = rowCache[y] { return r }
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
            if let mc = look.effectiveMinimumContrast { fg = Contrast.adjusted(fg: fg, bg: st.bg ?? buf.bg, minimum: mc) }
            if st.dim { fg = fg.copy(alpha: 0.5) ?? fg }
            if let fgOverride { fg = fgOverride }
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
        if fgOverride == nil { rowCache[y] = r }
        return r
    }

    // MARK: cursor blink

    private func resetBlink() {
        blinkOn = true
        blinkTimer?.invalidate()
        blinkTimer = nil
        guard isFocusedPane, window != nil, let interval = look.blinkSpeed.interval else { return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, let b = self.buffer, b.cursor.visible, self.look.cursorBlinks(programBlink: b.cursor.blink) else { return }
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

    // MARK: scrolling commands

    func scroll(to edge: String) { if let p = paneID { model.send(Req.scroll(p, to: edge)) } }
    func scroll(prompts: Int) { if let p = paneID { model.send(Req.scroll(p, prompts: prompts)) } }
    /// Scrolls one page minus a line, so a line of context stays on screen.
    func scrollPage(_ direction: Int) {
        guard let p = paneID else { return }
        let page = max(1, (buffer?.rows ?? 24) - 1)
        if direction > 0, (buffer?.scrollOffset ?? 0) <= page { model.send(Req.scroll(p, to: "bottom")); return }
        model.send(Req.scroll(p, lines: direction * page))
    }

    private func jumpToBottomIfScrolled() {
        if let p = paneID, let b = buffer, b.scrollOffset > 0 {
            model.send(Req.scroll(p, lines: 0))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let pane = paneID else { return }
        if copyMode != nil { copyKeyDown(event); return }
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
        if copyMode != nil { return }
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
        } else if let p = paneID, !s.isEmpty, copyMode == nil {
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
        if event.modifierFlags.contains(.command), copyMode == nil {
            updateLinkMode(flags: event.modifierFlags, at: p)
            if let l = link(at: p) {
                clearSelection()
                pressedLink = l
                needsDisplay = true
                return
            }
        }
        let c = cellAt(p)
        if var cm = copyMode, let buf = buffer {
            // In copy mode a click moves the copy cursor.
            cm.cursor = cm.clamp(CopyPos(buf.topRow + c.y, c.x), in: buf, preferLeft: true)
            copyMode = cm
            needsDisplay = true
            return
        }
        clearSelection()
        if event.clickCount >= 2 {
            // Double-click selects a word, triple-click a line; dragging extends by that unit.
            selUnit = event.clickCount == 2 ? .word : .line
            let row = rowChars(c.y)
            let origin = selUnit.span(at: c.x, y: c.y, row: row)
            if selUnit == .word, c.x >= row.count || SelectionUnit.isBlank(row[c.x]) {
                // Double-click on a blank: nothing selected, but a drag still goes by word.
                selOrigin = (c, c); selAnchor = c; selHead = c
                return
            }
            selOrigin = origin
            selAnchor = origin.start; selHead = origin.end
            needsDisplay = true
            return
        }
        selUnit = .char
        selOrigin = nil
        selAnchor = c
        selHead = c
    }

    private func rowChars(_ y: Int) -> [String] {
        guard let buf = buffer else { return [] }
        return (0..<buf.cols).map { buf.cell($0, y)?.0 ?? " " }
    }

    override func mouseDragged(with event: NSEvent) {
        if pressedLink != nil { return }
        guard selAnchor != nil, copyMode == nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        var c = cellAt(p)
        if selUnit != .char, let origin = selOrigin {
            let (a, h) = SelectionUnit.extend(origin, to: selUnit.span(at: c.x, y: c.y, row: rowChars(c.y)))
            selAnchor = a; selHead = h
            needsDisplay = true
            return
        }
        // Include the cell under the pointer when dragging right/down.
        if let a = selAnchor, (c.y > a.y || (c.y == a.y && c.x >= a.x)) { c.x = min(c.x + 1, buffer?.cols ?? c.x + 1) }
        selHead = c
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let l = pressedLink {
            pressedLink = nil
            needsDisplay = true
            if link(at: convert(event.locationInWindow, from: nil)) == l { LinkOpener.open(l, from: window) }
            return
        }
        if let a = selAnchor, let h = selHead, a == h { clearSelection(); return }
        // Settings › Terminal › Copy on selection.
        if copyMode == nil, TerminalPrefs.copyOnSelection, let t = selectedText, !t.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(t, forType: .string)
        }
    }

    private func clearSelection() {
        if selAnchor != nil { needsDisplay = true }
        selAnchor = nil; selHead = nil; selOrigin = nil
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
        if copyMode != nil { _ = handleCopyKey(.char("y")); return }
        guard let t = selectedText, !t.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard copyMode == nil, let p = paneID else { return }
        switch PasteContent.of(NSPasteboard.general) {
        case .text(let t):
            jumpToBottomIfScrolled()
            model.send(Req.paste(p, t))
        case .image:
            // A terminal can't carry image bytes. Agent CLIs (Claude Code, Codex, …) read
            // the clipboard themselves when they get ⌃V, so ⌘V on an image sends that.
            jumpToBottomIfScrolled()
            model.send(Req.input(p, PasteContent.imagePasteKey))
        case .none:
            break
        }
    }

    override func selectAll(_ sender: Any?) {
        guard copyMode == nil, let buf = buffer else { return }
        selAnchor = (0, 0); selHead = (buf.cols, buf.rows - 1)
        needsDisplay = true
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copy(_:)) { return copyMode.map(\.hasSelection) ?? (normalizedSelection() != nil) }
        if item.action == #selector(paste(_:)) { return paneID != nil && copyMode == nil }
        if item.action == #selector(selectAll(_:)) { return copyMode == nil }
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
        // The daemon passes the wheel to a program that tracks the mouse or sits on the
        // alternate screen (nvim, less, htop), as Ghostty does. ⇧ or copy mode always
        // scrolls the scrollback.
        if copyMode != nil || event.modifierFlags.contains(.shift) {
            model.send(Req.scroll(p, lines: -lines))
            return
        }
        let cell = cellAt(convert(event.locationInWindow, from: nil))
        model.send(Req.wheel(p, lines: -lines, x: cell.x, y: cell.y, mods: KeyMap.mods(event.modifierFlags)))
    }

    // MARK: copy mode

    var isInCopyMode: Bool { copyMode != nil }
    var canEnterCopyMode: Bool { paneID != nil && (buffer?.hasContent ?? false) }

    /// Starts copy mode at the shell cursor (or the viewport's last row when scrolled back).
    func enterCopyMode() {
        guard copyMode == nil, paneID != nil, let buf = buffer, buf.hasContent else { NSSound.beep(); return }
        clearSelection()
        if markedText.length > 0 { inputContext?.discardMarkedText(); markedText = NSMutableAttributedString() }
        buf.recordsHistory = true
        let top = buf.topRow, c = buf.cursor
        let start = buf.scrollOffset == 0 && c.y >= 0 && c.y < buf.rows
            ? CopyPos(top + c.y, c.x) : CopyPos(top + buf.rows - 1, 0)
        var cm = CopyModeState(cursor: start)
        cm.cursor = cm.clamp(start, in: buf, preferLeft: true)
        copyMode = cm
        copyEntry = (top, buf.scrollOffset)
        copyRequestedTop = nil
        window?.makeFirstResponder(self)
        updateCopyBadge()
        needsDisplay = true
    }

    /// Leaves copy mode. With `restore`, the viewport goes back to where it was on entry
    /// (the bottom if it was live then).
    func exitCopyMode(restore: Bool = true) { exitCopyMode(restore: restore, buffer: buffer) }

    private func exitCopyMode(restore: Bool, buffer buf: TerminalBuffer?) {
        guard copyMode != nil else { return }
        cancelSeek()
        if restore, let e = copyEntry, let p = paneID, let buf {
            if e.offset == 0 {
                if buf.scrollOffset != 0 || copyRequestedTop != nil { model.send(Req.scroll(p, to: "bottom")) }
            } else if e.top != copyViewTop {
                model.send(Req.scroll(p, lines: e.top - copyViewTop))
            }
        }
        copyMode = nil
        copyEntry = nil
        copyRequestedTop = nil
        buf?.recordsHistory = false
        updateCopyBadge()
        needsDisplay = true
    }

    private func copyKeyDown(_ event: NSEvent) {
        swallowKeyUp = event.keyCode // its release must not reach the shell either
        guard let key = CopyKey(event: event) else { return }
        _ = handleCopyKey(key)
    }

    /// Feeds one key to copy mode and carries out its effect.
    @discardableResult
    func handleCopyKey(_ key: CopyKey) -> CopyEffect? {
        guard var cm = copyMode, let buf = buffer else { return nil }
        if copySeek != nil { cancelSeek() }
        let effect = cm.handle(key, in: buf)
        copyMode = cm
        switch effect {
        case .none: break
        case .beep: NSSound.beep()
        case .exit: exitCopyMode(); return effect
        case .yank(let t):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(t, forType: .string)
            exitCopyMode()
            return effect
        case .search(let q, let forward): startSeek(q, forward: forward)
        }
        revealCopyCursor()
        updateCopyBadge()
        needsDisplay = true
        return effect
    }

    /// The viewport top, counting a scroll we requested that hasn't arrived yet.
    private var copyViewTop: Int {
        if let r = copyRequestedTop, Date().timeIntervalSince(r.at) < 0.5 { return r.top }
        return buffer?.topRow ?? 0
    }

    /// Scrolls the daemon's viewport so the copy cursor is on screen.
    private func revealCopyCursor() {
        guard let cm = copyMode, let buf = buffer, let p = paneID else { return }
        let top = copyViewTop
        guard let nt = CopyModeState.viewportTop(forCursorRow: cm.cursor.row, top: top, rows: buf.rows,
                                                 maxTop: buf.scrollTotal) else { return }
        if nt >= buf.scrollTotal { model.send(Req.scroll(p, to: "bottom")) }
        else if nt == 0 { model.send(Req.scroll(p, to: "top")) }
        else { model.send(Req.scroll(p, lines: nt - top)) }
        copyRequestedTop = (nt, Date())
    }

    private func copyScreenUpdated() {
        guard let buf = buffer else { return }
        if let r = copyRequestedTop, r.top == buf.topRow { copyRequestedTop = nil }
        if copySeek != nil { seekScreenUpdated() }
        needsDisplay = true
    }

    private func updateCopyBadge() {
        copyBadge.isHidden = copyMode == nil
        copyBadge.text = copyMode?.status ?? ""
        positionCopyBadge()
    }

    private func positionCopyBadge() {
        guard !copyBadge.isHidden else { return }
        let s = copyBadge.fittingSize
        copyBadge.frame = NSRect(x: bounds.width - s.width - inset.right, y: bounds.height - s.height - 6,
                                 width: s.width, height: s.height)
    }

    // MARK: copy-mode search in the daemon (rows not cached yet)

    /// Walks the daemon's find matches (newest first) for the nearest one past `from`.
    private struct CopySeek {
        var query: String
        var forward: Bool
        var from: CopyPos
        var expect = 1
        var candidate: Int?
        var final = false
        /// End the daemon's find afterwards (it wasn't active before).
        var endFind: Bool
        var steps = 0
    }

    private static let seekLimit = 2000

    private func startSeek(_ q: String, forward: Bool) {
        guard let p = paneID, let cm = copyMode, let buf = buffer else { return }
        copySeek = CopySeek(query: q, forward: forward, from: cm.cursor, endFind: buf.find == nil)
        copyRequestedTop = nil
        model.send(Req.find(p, query: q, index: 1))
    }

    private func seekScreenUpdated() {
        guard var s = copySeek, let buf = buffer, let p = paneID,
              let f = buf.find, f.query == s.query else { return }
        if f.total == 0 { finishSeek(nil); return }
        guard f.selected == s.expect else { return }
        guard let seg = f.matches.first(where: { $0.sel }) else { finishSeek(nil); return }
        let pos = CopyPos(buf.topRow + seg.y, seg.x)
        s.steps += 1
        if s.final { finishSeek(pos); return }
        let more = f.selected < f.total && s.steps < Self.seekLimit
        if s.forward {
            // Newest first: the last match still below `from` is the nearest one.
            if pos > s.from {
                s.candidate = f.selected
                if more { s.expect += 1; copySeek = s; model.send(Req.find(p, query: s.query, index: s.expect)); return }
            }
            guard let c = s.candidate else { finishSeek(nil); return }
            if c == f.selected { finishSeek(pos); return }
            s.final = true; s.expect = c; copySeek = s
            model.send(Req.find(p, query: s.query, index: c))
        } else {
            if pos < s.from { finishSeek(pos); return }
            guard more else { finishSeek(nil); return }
            s.expect += 1; copySeek = s
            model.send(Req.find(p, query: s.query, index: s.expect))
        }
    }

    private func finishSeek(_ pos: CopyPos?) {
        guard let s = copySeek else { return }
        copySeek = nil
        if s.endFind, let p = paneID { model.send(Req.find(p, query: "")) }
        if let pos, var cm = copyMode, let buf = buffer {
            cm.cursor = cm.clamp(pos, in: buf, preferLeft: true)
            copyMode = cm
            revealCopyCursor()
        } else {
            NSSound.beep()
        }
        updateCopyBadge()
        needsDisplay = true
    }

    private func cancelSeek() {
        guard let s = copySeek else { return }
        copySeek = nil
        if s.endFind, let p = paneID { model.send(Req.find(p, query: "")) }
    }

    // MARK: Quick Look

    /// Previews the files and file URLs on screen in QLPreviewPanel; ⌘Y again closes it.
    func quickLookLinks() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard let buf = buffer, buf.hasContent else { NSSound.beep(); return }
        let lines = LinkDetector.joinWrapped((0..<buf.rows).map { buf.cells($0) }, cols: buf.cols)
        let cwd = model.pane(paneID)?.cwd, home = NSHomeDirectory()
        let urls = LinkDetector.previewURLs(lines: lines, cwd: cwd, worktrees: GitWorktrees.counterparts(of: cwd, home: home), home: home,
                                            exists: LinkDetector.fileExists)
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { NSSound.beep(); return }
        quickLookItems = QuickLookItems(urls)
        window?.makeFirstResponder(self)
        panel.updateController()
        panel.reloadData()
        panel.currentPreviewItemIndex = 0
        panel.makeKeyAndOrderFront(nil)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { quickLookItems != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = quickLookItems
        panel.delegate = quickLookItems
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        quickLookItems = nil
    }

    // MARK: ⌘-click links

    private static func installFlagsMonitor() {
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
            if let v = hovered { v.updateLinkMode(flags: e.modifierFlags, at: v.lastMouse) }
            return e
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard linkTracking == nil else { return }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        linkTracking = t
    }

    override func mouseEntered(with event: NSEvent) {
        Self.hovered = self
        let p = convert(event.locationInWindow, from: nil)
        lastMouse = p
        updateLinkMode(flags: event.modifierFlags, at: p)
    }

    override func mouseMoved(with event: NSEvent) {
        Self.hovered = self
        let p = convert(event.locationInWindow, from: nil)
        lastMouse = p
        updateLinkMode(flags: event.modifierFlags, at: p)
    }

    override func mouseExited(with event: NSEvent) {
        if Self.hovered === self { Self.hovered = nil }
        lastMouse = nil
        endLinkMode()
    }

    @objc private func windowResignedKey(_ n: Notification) {
        if (n.object as? NSWindow) === window { endLinkMode() }
    }

    /// Turns link mode on while ⌘ alone (or with ⇧) is held over the view, and tracks the
    /// link under the pointer.
    private func updateLinkMode(flags: NSEvent.ModifierFlags, at p: NSPoint?) {
        let mods = flags.intersection([.command, .option, .control])
        guard mods == .command, copyMode == nil, buffer?.hasContent == true, window?.isKeyWindow == true, let p else {
            endLinkMode()
            return
        }
        if !linkMode {
            linkMode = true
            linkStatCache.removeAll()
            linkWorktrees = nil
            refreshLinks()
            needsDisplay = true
        }
        setHover(link(at: p))
    }

    private func endLinkMode() {
        guard linkMode || pressedLink != nil else { return }
        linkMode = false
        pressedLink = nil
        screenLinks = []
        linkStatCache.removeAll()
        linkWorktrees = nil
        setHover(nil)
        needsDisplay = true
    }

    private func link(at p: NSPoint) -> ScreenLink? {
        guard linkMode, let c = cellIfInside(p) else { return nil }
        return screenLinks.first { $0.contains(x: c.x, y: c.y) }
    }

    /// Rescans the screen for links (on entering link mode and on every update while in it).
    private func refreshLinks() {
        guard let buf = buffer, buf.hasContent else { screenLinks = []; return }
        let rows = (0..<buf.rows).map { buf.cells($0) }
        let hyper = (0..<buf.rows).map { buf.cellLinks($0) }
        let cwd = model.pane(paneID)?.cwd, home = NSHomeDirectory()
        if linkWorktrees == nil || linkWorktrees?.cwd != cwd {
            linkWorktrees = (cwd, GitWorktrees.counterparts(of: cwd, home: home))
        }
        screenLinks = LinkScanner.scan(rows: rows, hyperlinks: hyper, cols: buf.cols, cwd: cwd,
                                       worktrees: linkWorktrees?.folders ?? [], home: home) { [weak self] path in
            if let hit = self?.linkStatCache[path] { return hit }
            let e = LinkDetector.fileExists(path)
            self?.linkStatCache[path] = e
            return e
        }
        if let h = hoverLink, !screenLinks.contains(h) { setHover(nil) }
        if let pl = pressedLink, !screenLinks.contains(pl) { pressedLink = nil }
        if let p = lastMouse { setHover(link(at: p)) }
        needsDisplay = true
    }

    /// Tracks the link under the pointer and shows the pointing hand over it. The hand comes
    /// from cursor rects, so AppKit keeps it while the pointer moves instead of flipping back.
    /// The card with the link's target appears only after the pointer rests on the link.
    private func setHover(_ l: ScreenLink?) {
        guard l != hoverLink else { return }
        hoverLink = l
        window?.invalidateCursorRects(for: self)
        (l == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
        hoverCardTimer?.invalidate()
        hoverCardTimer = nil
        hoverCard.isHidden = true
        guard l != nil else { return }
        hoverCardTimer = Timer.scheduledTimer(withTimeInterval: Self.hoverCardDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showHoverCard() }
        }
    }

    private func showHoverCard() {
        hoverCardTimer = nil
        guard let l = hoverLink, let first = l.segments.first else { return }
        // The card sits on the row above the link, or below it on the top row, like Rex's.
        let ch = fonts.cellHeight, cw = fonts.cellWidth
        let row = first.y > 0 ? first.y - 1 : (l.segments.last?.y ?? first.y) + 1
        hoverCard.show(l.label(home: NSHomeDirectory()), font: fonts.regular,
                       at: NSPoint(x: inset.left + CGFloat(first.x) * cw, y: inset.top + CGFloat(row) * ch),
                       height: ch, within: bounds.insetBy(dx: inset.left, dy: 0))
    }

    override func resetCursorRects() {
        guard let l = hoverLink else { return }
        let cw = fonts.cellWidth, ch = fonts.cellHeight
        for s in l.segments {
            addCursorRect(NSRect(x: inset.left + CGFloat(s.x) * cw, y: inset.top + CGFloat(s.y) * ch,
                                 width: CGFloat(s.w) * cw, height: ch), cursor: .pointingHand)
        }
    }

    /// Underlines every link on row `y`; the pressed link is drawn inverted, as in Rex.
    private func drawLinks(row y: Int, buf: TerminalBuffer, ctx: CGContext, top: CGFloat, baseline: CGFloat) {
        let cw = fonts.cellWidth, ch = fonts.cellHeight
        for l in screenLinks {
            for s in l.segments where s.y == y {
                let x0 = inset.left + CGFloat(s.x) * cw
                let st = model.style(buf.cell(s.x, y)?.1 ?? 0)
                let fg = st.fg ?? buf.fg
                if l == pressedLink {
                    ctx.setFillColor(fg)
                    ctx.fill(CGRect(x: x0, y: top, width: CGFloat(s.w) * cw, height: ch))
                    var x = s.x
                    while x < s.x + s.w {
                        guard let (g, si, w) = buf.cell(x, y) else { break }
                        if g != " " {
                            let line = makeLine(g, style: model.style(si), color: st.bg ?? buf.bg, kern: 0)
                            drawLine(line, ctx: ctx, x: inset.left + CGFloat(x) * cw, baseline: baseline)
                        }
                        x += max(1, w)
                    }
                } else {
                    ctx.setFillColor(fg)
                    ctx.fill(CGRect(x: x0, y: baseline + 2, width: CGFloat(s.w) * cw, height: 1))
                }
            }
        }
    }

    // MARK: Insert Path

    /// Pastes `paths`, shell-quoted and space-separated, into the pane.
    func insertPaths(_ paths: [String]) {
        guard copyMode == nil, let p = paneID, !paths.isEmpty else { return }
        model.send(Req.paste(p, ShellQuote.insertionText(paths)))
        window?.makeFirstResponder(self)
    }
}

/// What ⌘V pastes: text wins; a clipboard holding only an image becomes ⌃V for the app.
enum PasteContent: Equatable {
    case text(String), image, none

    /// ⌃V (SYN), the key agent CLIs read as "paste the clipboard image".
    static let imagePasteKey = "\u{16}"

    static func of(_ pb: NSPasteboard) -> PasteContent {
        if let t = pb.string(forType: .string), !t.isEmpty { return .text(t) }
        let images: [NSPasteboard.PasteboardType] = [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")]
        return pb.availableType(from: images) != nil ? .image : .none
    }
}
