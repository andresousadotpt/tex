import AppKit

/// Covers the main area above the split. Hosts floating cards and the capsule bar of
/// minimized panes; clicks anywhere else fall through to the split below.
final class FloatingContainerView: NSView {
    var makeCard: ((String) -> PaneCardView)?
    /// The user clicked a floating card (header/edges) or a capsule.
    var onActivate: ((String) -> Void)?
    var onRestore: ((String) -> Void)?
    /// A drag or resize ended with this card frame.
    var onFrameChanged: ((String, CGRect) -> Void)?

    private(set) var views: [String: FloatingPaneView] = [:]
    private var capsules: [FloatingCapsuleView] = []
    private var state = FloatingLayout()
    private var order: [String] = []

    override var isFlipped: Bool { true }

    /// Where floating cards may go.
    var area: CGRect { bounds.insetBy(dx: Theme.cardMargin, dy: Theme.cardMargin) }

    func card(_ id: String) -> PaneCardView? {
        guard let v = views[id], !v.isHidden else { return nil }
        return v.card
    }

    /// Card frame of a shown floating pane, in this view's (= the split's) coordinates.
    func cardFrame(_ id: String) -> CGRect? {
        guard let v = views[id], !v.isHidden else { return nil }
        return v.frame.insetBy(dx: FloatingPaneView.pad, dy: FloatingPaneView.pad)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v === self ? nil : v
    }

    /// Brings the views in line with `layout`; `title` names a pane for its capsule.
    func update(_ layout: FloatingLayout, title: (String) -> String) {
        state = layout
        for (id, v) in views where !layout.contains(id) {
            if let r = window?.firstResponder as? NSView, r.isDescendant(of: v) { window?.makeFirstResponder(nil) }
            v.removeFromSuperview()
            views[id] = nil
        }
        for p in layout.panes {
            let v: FloatingPaneView
            if let existing = views[p.id] {
                v = existing
            } else {
                guard let c = makeCard?(p.id) else { continue }
                v = FloatingPaneView(card: c, paneID: p.id)
                v.onActivate = { [weak self] id in self?.onActivate?(id) }
                v.onFrameChanged = { [weak self] id, f in self?.onFrameChanged?(id, f) }
                v.area = { [weak self] in self?.area ?? .zero }
                addSubview(v)
                views[p.id] = v
            }
            if p.minimized, !v.isHidden, let r = window?.firstResponder as? NSView, r.isDescendant(of: v) {
                window?.makeFirstResponder(nil)
            }
            v.isHidden = p.minimized
        }
        let newOrder = layout.panes.map(\.id)
        if newOrder != order { order = newOrder; applyOrder() }

        let minimized = layout.minimized
        while capsules.count > minimized.count { capsules.removeLast().removeFromSuperview() }
        while capsules.count < minimized.count {
            let c = FloatingCapsuleView(frame: .zero)
            c.onClick = { [weak self] id in self?.onRestore?(id) }
            addSubview(c, positioned: .above, relativeTo: nil)
            capsules.append(c)
        }
        for (c, id) in zip(capsules, minimized) { c.paneID = id; c.title = title(id) }
        needsLayout = true
    }

    func removeAll() {
        update(FloatingLayout(), title: { $0 })
    }

    /// Reorders subviews without removing them (removing would detach the terminals).
    private func applyOrder() {
        final class Box { var rank: [ObjectIdentifier: Int] = [:] }
        let box = Box()
        for (i, id) in order.enumerated() { if let v = views[id] { box.rank[ObjectIdentifier(v)] = i } }
        let ctx = Unmanaged.passUnretained(box).toOpaque()
        sortSubviews({ a, b, ctx in
            let rank = Unmanaged<Box>.fromOpaque(ctx!).takeUnretainedValue().rank
            let ra = rank[ObjectIdentifier(a)] ?? Int.max, rb = rank[ObjectIdentifier(b)] ?? Int.max
            return ra < rb ? .orderedAscending : ra > rb ? .orderedDescending : .orderedSame
        }, context: ctx)
        withExtendedLifetime(box) {}
    }

    override func layout() {
        super.layout()
        let a = area
        for p in state.panes {
            guard let v = views[p.id], !v.isDragging else { continue }
            let f = state.zoomed == p.id ? a : FloatingLayout.clamp(p.frame, to: a)
            v.frame = f.integral.insetBy(dx: -FloatingPaneView.pad, dy: -FloatingPaneView.pad)
        }
        // Capsules: centred along the bottom edge.
        let h: CGFloat = 26, gap: CGFloat = 8
        let widths = capsules.map { $0.preferredWidth }
        var x = (bounds.width - widths.reduce(0, +) - gap * CGFloat(max(0, widths.count - 1))) / 2
        x = max(Theme.cardMargin + 4, x)
        for (c, w) in zip(capsules, widths) {
            c.frame = NSRect(x: x, y: bounds.height - h - 12, width: w, height: h)
            x += w + gap
        }
    }
}

/// A floating card: the normal PaneCardView with a shadow, a draggable header and
/// resizable edges. Its frame is the card frame grown by `pad` on every side, which
/// gives the edges a grab zone outside the terminal.
final class FloatingPaneView: NSView {
    static let pad: CGFloat = 4
    static let grab: CGFloat = 8

    let card: PaneCardView
    let paneID: String
    var onActivate: ((String) -> Void)?
    var onFrameChanged: ((String, CGRect) -> Void)?
    var area: () -> CGRect = { .zero }

    private struct Drag { var start: CGRect; var mouse: NSPoint; var edges: FloatingLayout.Edges }
    private var drag: Drag?
    private var escMonitor: Any?
    var isDragging: Bool { drag != nil }

    init(card: PaneCardView, paneID: String) {
        self.card = card
        self.paneID = paneID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.55
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -6)
        addSubview(card)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var cardRect: NSRect { bounds.insetBy(dx: Self.pad, dy: Self.pad) }
    private var headerRect: NSRect {
        let c = cardRect
        return NSRect(x: c.minX, y: c.minY, width: c.width, height: Theme.cardHeader - 4)
    }

    override func layout() {
        super.layout()
        card.frame = cardRect
        layer?.shadowPath = CGPath(roundedRect: cardRect, cornerWidth: Theme.cardRadius,
                                   cornerHeight: Theme.cardRadius, transform: nil)
        window?.invalidateCursorRects(for: self)
    }

    private func edges(at p: NSPoint) -> FloatingLayout.Edges {
        var e: FloatingLayout.Edges = []
        let g = Self.grab
        if p.x < g { e.insert(.left) } else if p.x > bounds.width - g { e.insert(.right) }
        if p.y < g { e.insert(.top) } else if p.y > bounds.height - g { e.insert(.bottom) }
        return e
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let sv = superview else { return nil }
        let p = convert(point, from: sv)
        guard bounds.contains(p) else { return nil }
        if !edges(at: p).isEmpty { return self }
        if headerRect.contains(p) {
            let hit = super.hitTest(point)
            return hit is NSButton ? hit : self
        }
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func resetCursorRects() {
        let g = Self.grab, b = bounds
        typealias P = NSCursor.FrameResizePosition
        let rects: [(NSRect, P)] = [
            (NSRect(x: 0, y: 0, width: g, height: g), .topLeft),
            (NSRect(x: b.width - g, y: 0, width: g, height: g), .topRight),
            (NSRect(x: 0, y: b.height - g, width: g, height: g), .bottomLeft),
            (NSRect(x: b.width - g, y: b.height - g, width: g, height: g), .bottomRight),
            (NSRect(x: g, y: 0, width: b.width - 2 * g, height: g), .top),
            (NSRect(x: g, y: b.height - g, width: b.width - 2 * g, height: g), .bottom),
            (NSRect(x: 0, y: g, width: g, height: b.height - 2 * g), .left),
            (NSRect(x: b.width - g, y: g, width: g, height: b.height - 2 * g), .right),
        ]
        for (r, pos) in rects { addCursorRect(r, cursor: NSCursor.frameResize(position: pos, directions: .all)) }
        let h = headerRect
        addCursorRect(NSRect(x: h.minX + g, y: max(h.minY, g), width: max(0, h.width - 2 * g - 90),
                             height: h.maxY - max(h.minY, g)), cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?(paneID)
        guard let sv = superview else { return }
        let local = convert(event.locationInWindow, from: nil)
        let start = frame.insetBy(dx: Self.pad, dy: Self.pad)
        drag = Drag(start: start, mouse: sv.convert(event.locationInWindow, from: nil), edges: edges(at: local))
        if escMonitor == nil {
            escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, self.drag != nil, e.keyCode == 53 else { return e }
                self.cancelDrag()
                return nil
            }
        }
        if drag?.edges.isEmpty == true { NSCursor.closedHand.push() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = drag, let sv = superview else { return }
        let p = sv.convert(event.locationInWindow, from: nil)
        let f = FloatingLayout.dragged(d.start, edges: d.edges, by: CGSize(width: p.x - d.mouse.x, height: p.y - d.mouse.y),
                                       in: area())
        frame = f.integral.insetBy(dx: -Self.pad, dy: -Self.pad)
    }

    override func mouseUp(with event: NSEvent) {
        guard let d = drag else { return }
        endDrag(d)
        let f = frame.insetBy(dx: Self.pad, dy: Self.pad)
        if f != d.start { onFrameChanged?(paneID, f) }
    }

    /// Esc while dragging: put the card back where it was.
    func cancelDrag() {
        guard let d = drag else { return }
        endDrag(d)
        frame = d.start.insetBy(dx: -Self.pad, dy: -Self.pad)
    }

    private func endDrag(_ d: Drag) {
        drag = nil
        if d.edges.isEmpty { NSCursor.pop() }
        if let m = escMonitor { NSEvent.removeMonitor(m) }
        escMonitor = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, drag != nil { cancelDrag() }
    }
}

/// A minimized floating pane in the bottom bar: a capsule with the pane's title.
final class FloatingCapsuleView: NSView {
    var paneID = ""
    var title = "" { didSet { if title != oldValue { needsDisplay = true; superview?.needsLayout = true } } }
    var onClick: ((String) -> Void)?
    private var hovering = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    private var attributed: NSAttributedString {
        NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: Theme.textPrimary])
    }

    private static let glyph = NSAttributedString(string: ">_", attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium), .foregroundColor: Theme.textMuted])

    var preferredWidth: CGFloat {
        min(220, ceil(attributed.size().width + Self.glyph.size().width) + 34)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        (hovering ? Theme.paletteSelected : Theme.paletteBG).setFill()
        path.fill()
        Theme.findBorder.setStroke()
        path.lineWidth = 1
        path.stroke()
        let g = Self.glyph, t = attributed
        g.draw(at: NSPoint(x: 13, y: (bounds.height - g.size().height) / 2))
        let tx = 13 + g.size().width + 7
        t.draw(with: NSRect(x: tx, y: (bounds.height - t.size().height) / 2, width: max(0, bounds.width - tx - 12),
                            height: t.size().height),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(paneID) }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
