import AppKit

/// Client-side split layout of a window (PROTOCOL v1 has no layouts). Persisted per session.
final class LayoutNode: Codable {
    var paneID: String?            // leaf when non-nil
    var vertical = false           // split: true → children stacked top/bottom
    var ratio: Double = 0.5
    var children: [LayoutNode] = []

    init(pane: String) { paneID = pane }
    init(vertical: Bool, a: LayoutNode, b: LayoutNode) { self.vertical = vertical; children = [a, b] }

    var isLeaf: Bool { paneID != nil }

    var leaves: [String] { isLeaf ? [paneID!] : children.flatMap(\.leaves) }

    func contains(_ id: String) -> Bool { leaves.contains(id) }

    private func leafNode(_ id: String) -> LayoutNode? {
        if paneID == id { return self }
        for c in children { if let n = c.leafNode(id) { return n } }
        return nil
    }

    private func parent(of node: LayoutNode) -> LayoutNode? {
        for c in children {
            if c === node { return self }
            if let p = c.parent(of: node) { return p }
        }
        return nil
    }

    private func become(_ other: LayoutNode) {
        paneID = other.paneID; vertical = other.vertical; ratio = other.ratio; children = other.children
    }

    /// Splits the leaf `id`, putting `newID` right of / below it.
    func split(_ id: String, with newID: String, vertical v: Bool) {
        guard let n = leafNode(id) else { return }
        let old = LayoutNode(pane: id)
        n.paneID = nil
        n.vertical = v
        n.ratio = 0.5
        n.children = [old, LayoutNode(pane: newID)]
    }

    func replace(_ id: String, with newID: String) { leafNode(id)?.paneID = newID }

    /// Removes a leaf. Returns false if the root itself was that leaf (layout now empty).
    func remove(_ id: String) -> Bool {
        if paneID == id { return false }
        guard let n = leafNode(id), let p = parent(of: n) else { return true }
        let sibling = p.children.first { $0 !== n }!
        p.become(sibling)
        return true
    }

    /// Drops leaves whose panes are gone. Returns nil if nothing is left.
    func pruned(keeping live: Set<String>) -> LayoutNode? {
        if isLeaf { return live.contains(paneID!) ? self : nil }
        let kept = children.compactMap { $0.pruned(keeping: live) }
        if kept.count == 2 { children = kept; return self }
        return kept.first
    }

    // MARK: persistence

    static func load(session: String) -> LayoutNode? {
        guard let d = UserDefaults.standard.data(forKey: "layout." + session) else { return nil }
        return try? JSONDecoder().decode(LayoutNode.self, from: d)
    }

    func save(session: String) {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: "layout." + session) }
    }

    enum CodingKeys: String, CodingKey { case paneID = "pane", vertical, ratio, children }
}

/// One terminal card: rounded inset, one-line header, terminal below.
final class PaneCardView: NSView {
    let terminal = TerminalView(frame: .zero)
    let header = PaneHeaderView(frame: .zero)
    var pane: Pane? { didSet { header.pane = pane; updateButtons() } }
    var focused = false { didSet { if focused != oldValue { updateBorder(); updateButtons() } } }
    var leadingHeaderInset: CGFloat = 0 { didSet { if leadingHeaderInset != oldValue { header.leadingInset = leadingHeaderInset } } }
    var onSplitRight: (() -> Void)?
    var onSplitDown: (() -> Void)?
    var onZoom: (() -> Void)?
    private var buttons: [NSButton] = []
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Theme.cardRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.cardBG.cgColor
        layer?.borderWidth = 1
        updateBorder()
        addSubview(terminal)
        addSubview(header)
        let specs: [(String, String, Selector)] = [
            ("rectangle.split.2x1", "Split right ⌘D", #selector(splitRight)),
            ("rectangle.split.1x2", "Split down ⇧⌘D", #selector(splitDown)),
            ("arrow.up.left.and.arrow.down.right", "Zoom pane", #selector(zoom)),
        ]
        for (sym, tip, sel) in specs {
            let b = NSButton(image: NSImage(systemSymbolName: sym, accessibilityDescription: tip)!
                .withSymbolConfiguration(.init(pointSize: 10.5, weight: .regular))!, target: self, action: sel)
            b.isBordered = false
            b.contentTintColor = Theme.textFaint
            b.toolTip = tip
            b.isHidden = true
            buttons.append(b)
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func splitRight() { onSplitRight?() }
    @objc private func splitDown() { onSplitDown?() }
    @objc private func zoom() { onZoom?() }

    private func updateBorder() {
        layer?.borderColor = focused ? Theme.accent.withAlphaComponent(0.35).cgColor : Theme.cardBorder.cgColor
    }

    private func updateButtons() {
        for b in buttons { b.isHidden = !(focused || hovering) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; updateButtons() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateButtons() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = Theme.cardHeader
        terminal.frame = NSRect(x: 0, y: h - 4, width: bounds.width, height: max(0, bounds.height - h + 4))
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h - 4)
        var x = bounds.width - 14
        for b in buttons.reversed() {
            b.frame = NSRect(x: x - 18, y: 8, width: 18, height: 18)
            x -= 26
        }
    }

    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(terminal) }
}

/// The card's one-line header: `>_` glyph, process name, muted cwd/detail.
final class PaneHeaderView: NSView {
    var pane: Pane? { didSet { needsDisplay = true } }
    var leadingInset: CGFloat = 0 { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let pane else { return }
        let parts = pane.titleParts
        let x0: CGFloat = 15 + leadingInset
        let glyph = NSAttributedString(string: ">_", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium), .foregroundColor: Theme.textMuted])
        let name = NSAttributedString(string: parts.name, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Theme.textPrimary])
        var detail = parts.detail.isEmpty ? Fmt.tildePath(pane.cwd) : parts.detail
        if !pane.isRunning { detail += detail.isEmpty ? "" : "  ·  "; detail += "exited \(pane.exitCode ?? 0)" }
        let det = NSAttributedString(string: detail, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: Theme.textMuted,
        ])
        let cy: CGFloat = 17
        glyph.draw(at: NSPoint(x: x0, y: cy - glyph.size().height / 2))
        let nx = x0 + glyph.size().width + 8
        name.draw(at: NSPoint(x: nx, y: cy - name.size().height / 2))
        let dx = nx + name.size().width + 6
        let maxW = bounds.width - dx - 100
        if maxW > 20 {
            det.draw(with: NSRect(x: dx, y: cy - det.size().height / 2, width: maxW, height: det.size().height),
                     options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

/// Lays out pane cards according to a LayoutNode, with draggable 8 pt gutters.
final class SplitContainerView: NSView {
    var root: LayoutNode?
    var zoomedPane: String?
    private(set) var cards: [String: PaneCardView] = [:]
    var makeCard: ((String) -> PaneCardView)?
    var onLayoutChanged: (() -> Void)?
    /// Extra left padding for the top-left card header (traffic lights when the sidebar is hidden).
    var topLeftHeaderInset: CGFloat = 0 { didSet { needsLayout = true } }

    private var gutters: [(rect: NSRect, node: LayoutNode, frame: NSRect)] = []
    private var dragging: (node: LayoutNode, frame: NSRect)?

    override var isFlipped: Bool { true }

    func card(_ pane: String) -> PaneCardView? { cards[pane] }

    func reload() {
        let visible: [String]
        if let z = zoomedPane, root?.contains(z) == true { visible = [z] } else { visible = root?.leaves ?? [] }
        for (id, c) in cards where !visible.contains(id) {
            c.removeFromSuperview()
            cards[id] = nil
        }
        for id in visible where cards[id] == nil {
            if let c = makeCard?(id) { cards[id] = c; addSubview(c) }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        gutters.removeAll()
        let m = Theme.cardMargin
        let area = bounds.insetBy(dx: m, dy: m)
        if let z = zoomedPane, let c = cards[z] {
            c.frame = area
            c.leadingHeaderInset = topLeftHeaderInset
        } else if let root {
            place(root, in: area)
        }
        for c in cards.values { c.frame = c.frame.integral }
        window?.invalidateCursorRects(for: self)
    }

    private func place(_ n: LayoutNode, in r: NSRect) {
        if let id = n.paneID {
            if let c = cards[id] {
                c.frame = r
                c.leadingHeaderInset = (r.minX <= Theme.cardMargin + 1 && r.minY <= Theme.cardMargin + 1) ? topLeftHeaderInset : 0
            }
            return
        }
        let g = Theme.cardMargin
        let ratio = CGFloat(min(max(n.ratio, 0.1), 0.9))
        if n.vertical {
            let h1 = ((r.height - g) * ratio).rounded()
            let a = NSRect(x: r.minX, y: r.minY, width: r.width, height: h1)
            let b = NSRect(x: r.minX, y: a.maxY + g, width: r.width, height: r.height - h1 - g)
            gutters.append((NSRect(x: r.minX, y: a.maxY, width: r.width, height: g), n, r))
            place(n.children[0], in: a); place(n.children[1], in: b)
        } else {
            let w1 = ((r.width - g) * ratio).rounded()
            let a = NSRect(x: r.minX, y: r.minY, width: w1, height: r.height)
            let b = NSRect(x: a.maxX + g, y: r.minY, width: r.width - w1 - g, height: r.height)
            gutters.append((NSRect(x: a.maxX, y: r.minY, width: g, height: r.height), n, r))
            place(n.children[0], in: a); place(n.children[1], in: b)
        }
    }

    override func resetCursorRects() {
        for g in gutters { addCursorRect(g.rect, cursor: g.node.vertical ? .resizeUpDown : .resizeLeftRight) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let g = gutters.first(where: { $0.rect.contains(p) }) { dragging = (g.node, g.frame) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = dragging else { return }
        let p = convert(event.locationInWindow, from: nil)
        let r = d.node.vertical ? (p.y - d.frame.minY) / d.frame.height : (p.x - d.frame.minX) / d.frame.width
        d.node.ratio = Double(min(max(r, 0.1), 0.9))
        needsLayout = true
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil { dragging = nil; onLayoutChanged?() }
    }
}
