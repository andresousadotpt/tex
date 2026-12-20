import AppKit

/// Client-side split layout of a window (PROTOCOL v1 has no layouts). Persisted per session.
final class LayoutNode: Codable {
    var paneID: String?            // leaf when non-nil
    var vertical = false           // split: true → children stacked top/bottom
    var ratio: Double = 0.5
    var children: [LayoutNode] = []
    /// The user dragged this split's divider; autobalance leaves its ratio alone.
    var dragged: Bool?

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
        dragged = other.dragged
    }

    /// Splits the leaf `id`, putting `newID` right of / below it.
    /// Splits leaf `id`; the new pane goes after it (right/below), or before it (left/above).
    func split(_ id: String, with newID: String, vertical v: Bool, before: Bool = false) {
        guard let n = leafNode(id) else { return }
        let old = LayoutNode(pane: id), new = LayoutNode(pane: newID)
        n.paneID = nil
        n.vertical = v
        n.ratio = 0.5
        n.dragged = nil
        n.children = before ? [new, old] : [old, new]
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

    enum CodingKeys: String, CodingKey { case paneID = "pane", vertical, ratio, children, dragged }
}

/// A direction in flipped view coordinates (up is -y).
enum PaneDirection: CaseIterable {
    case left, right, up, down

    var dx: CGFloat { self == .left ? -1 : self == .right ? 1 : 0 }
    var dy: CGFloat { self == .up ? -1 : self == .down ? 1 : 0 }
}

enum PaneGeometry {
    /// Splits `r` into two children with a `gutter` between them, as SplitContainerView draws them.
    static func splitRects(_ r: NSRect, vertical: Bool, ratio: Double, gutter g: CGFloat) -> (NSRect, NSRect) {
        let ratio = CGFloat(min(max(ratio, 0.1), 0.9))
        if vertical {
            let h1 = ((r.height - g) * ratio).rounded()
            let a = NSRect(x: r.minX, y: r.minY, width: r.width, height: h1)
            return (a, NSRect(x: r.minX, y: a.maxY + g, width: r.width, height: r.height - h1 - g))
        }
        let w1 = ((r.width - g) * ratio).rounded()
        let a = NSRect(x: r.minX, y: r.minY, width: w1, height: r.height)
        return (a, NSRect(x: a.maxX + g, y: r.minY, width: r.width - w1 - g, height: r.height))
    }

    /// The nearest frame that lies entirely in `direction` from `cur`. Frames that overlap
    /// `cur` on the other axis win over those that don't, then the closest centre wins
    /// (ties broken by id, so the result is deterministic).
    static func neighbor(of cur: NSRect, among frames: [String: NSRect], excluding self_: String?,
                         _ d: PaneDirection) -> String? {
        var best: (id: String, dist: CGFloat)?
        for (id, r) in frames where id != self_ {
            let ahead: Bool
            switch d {
            case .right: ahead = r.minX >= cur.maxX - 1
            case .left: ahead = r.maxX <= cur.minX + 1
            case .down: ahead = r.minY >= cur.maxY - 1
            case .up: ahead = r.maxY <= cur.minY + 1
            }
            guard ahead else { continue }
            let overlap = d.dx != 0 ? min(r.maxY, cur.maxY) - max(r.minY, cur.minY)
                                    : min(r.maxX, cur.maxX) - max(r.minX, cur.minX)
            let dist = hypot(r.midX - cur.midX, r.midY - cur.midY) + (overlap > 0 ? 0 : 10_000)
            if best == nil || dist < best!.dist || (dist == best!.dist && id < best!.id) { best = (id, dist) }
        }
        return best?.id
    }
}

extension LayoutNode {
    /// Every leaf's frame when the tree is laid out in `r`.
    func frames(in r: NSRect, gutter: CGFloat = Theme.cardMargin) -> [String: NSRect] {
        if let id = paneID { return [id: r] }
        guard children.count == 2 else { return [:] }
        let (a, b) = PaneGeometry.splitRects(r, vertical: vertical, ratio: ratio, gutter: gutter)
        return children[0].frames(in: a, gutter: gutter).merging(children[1].frames(in: b, gutter: gutter)) { x, _ in x }
    }

    /// Swaps two leaves' panes. Returns false if either is missing.
    @discardableResult
    func swap(_ a: String, _ b: String) -> Bool {
        guard a != b, let na = leafNode(a), let nb = leafNode(b) else { return false }
        na.paneID = b
        nb.paneID = a
        return true
    }

    /// The pane next to `id` in direction `d` when laid out in `area`.
    func neighbor(of id: String, _ d: PaneDirection, in area: NSRect) -> String? {
        let f = frames(in: area)
        guard let cur = f[id] else { return nil }
        return PaneGeometry.neighbor(of: cur, among: f, excluding: id, d)
    }

    /// Moves `id` one step in direction `d` by swapping it with its neighbour there.
    @discardableResult
    func move(_ id: String, _ d: PaneDirection, in area: NSRect) -> Bool {
        guard let other = neighbor(of: id, d, in: area) else { return false }
        return swap(id, other)
    }
}

/// One terminal card: rounded inset, one-line header, terminal below.
final class PaneCardView: NSView, ThemeRefreshing {
    let terminal = TerminalView(frame: .zero)
    let header = PaneHeaderView(frame: .zero)
    var pane: Pane? { didSet { header.pane = pane; updateButtons() } }
    var focused = false { didSet { if focused != oldValue { updateBorder(); updateButtons() } } }
    var leadingHeaderInset: CGFloat = 0 { didSet { if leadingHeaderInset != oldValue { header.leadingInset = leadingHeaderInset } } }
    var onSplitRight: (() -> Void)?
    var onSplitDown: (() -> Void)?
    var onZoom: (() -> Void)?
    /// The find pill; created on first ⌘F.
    private(set) var findBar: FindBar?
    var isFinding: Bool { findBar?.isHidden == false }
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
        NotificationCenter.default.addObserver(self, selector: #selector(paneBehaviorChanged),
                                               name: PaneBehavior.changed, object: nil)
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

    /// Opens (or refocuses) the find pill and tells the daemon about its query.
    func openFind(query: String? = nil, index: Int? = nil) {
        let bar = findBar ?? makeFindBar()
        let wasHidden = bar.isHidden
        bar.isHidden = false
        if let query { bar.field.stringValue = query }
        needsLayout = true
        layoutSubtreeIfNeeded()
        bar.focus()
        let q = bar.field.stringValue
        if let p = terminal.paneID, !q.isEmpty, wasHidden || query != nil || index != nil {
            AppModel.shared.send(Req.find(p, query: q, index: index))
        }
        bar.update(AppModel.shared.buffer(for: terminal.paneID ?? "").find)
    }

    func findStep(_ step: String) {
        guard let bar = findBar, !bar.isHidden, let p = terminal.paneID, !bar.field.stringValue.isEmpty else { return }
        AppModel.shared.send(Req.find(p, query: bar.field.stringValue, step: step))
    }

    func closeFind() {
        guard let bar = findBar, !bar.isHidden else { return }
        bar.isHidden = true
        if let p = terminal.paneID { AppModel.shared.send(Req.find(p, query: "")) }
        window?.makeFirstResponder(terminal)
    }

    private func makeFindBar() -> FindBar {
        let bar = FindBar(frame: NSRect(origin: .zero, size: FindBar.size))
        bar.isHidden = true
        bar.onQuery = { [weak self] q in
            guard let p = self?.terminal.paneID else { return }
            AppModel.shared.send(Req.find(p, query: q))
        }
        bar.onStep = { [weak self] step in self?.findStep(step) }
        bar.onClose = { [weak self] in self?.closeFind() }
        terminal.onFindChanged = { [weak bar] f in bar?.update(f) }
        addSubview(bar)
        findBar = bar
        return bar
    }

    @objc private func splitRight() { onSplitRight?() }
    @objc private func splitDown() { onSplitDown?() }
    @objc private func zoom() { onZoom?() }

    func refreshTheme() {
        layer?.backgroundColor = Theme.cardBG.cgColor
        updateBorder()
        for b in buttons { b.contentTintColor = Theme.textFaint }
    }

    @objc private func paneBehaviorChanged() { updateBorder() }

    private func updateBorder() {
        let alpha = PaneBehavior.shared.settings.focusBorderAlpha(focused: focused)
        layer?.borderColor = alpha.map { Theme.accent.withAlphaComponent($0).cgColor } ?? Theme.cardBorder.cgColor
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
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateButtons()
        focusUnderPointer(event)
    }

    /// Focus follows mouse: takes focus when the pointer enters this card where it is
    /// visible, unless a button is held (drag, selection) or a text field is being edited.
    private func focusUnderPointer(_ event: NSEvent) {
        guard PaneBehavior.shared.settings.focusFollowsMouse, let window, window.isKeyWindow,
              NSEvent.pressedMouseButtons == 0, window.firstResponder !== terminal,
              !(window.firstResponder is NSTextView),
              let content = window.contentView,
              let hit = content.hitTest(content.convert(event.locationInWindow, from: nil)),
              hit === self || hit.isDescendant(of: self) else { return }
        window.makeFirstResponder(terminal)
    }
    override func mouseExited(with event: NSEvent) { hovering = false; updateButtons() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = Theme.cardHeader
        terminal.frame = NSRect(x: 0, y: h - 4, width: bounds.width, height: max(0, bounds.height - h + 4))
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h - 4)
        if let bar = findBar {
            let w = min(FindBar.size.width, max(160, bounds.width - 24))
            bar.frame = NSRect(x: bounds.width - w - 12, y: h + 2, width: w, height: FindBar.size.height)
        }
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

    /// Fonts are made once and the constant `>_` glyph is measured once. Rebuilding and
    /// re-measuring them on every redraw (this view redraws on each title/cwd change) hit a
    /// rare CoreText abort in `-[NSAttributedString size]` ("attempt to insert nil object",
    /// inside `TAttributes::ApplyFont`), always on the glyph's measurement.
    private enum Style {
        static let glyphFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        static let nameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
        static let detailFont = NSFont.systemFont(ofSize: 12)
        static let glyphSize = NSAttributedString(string: ">_", attributes: [.font: glyphFont]).size()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pane else { return }
        let parts = pane.titleParts
        let x0: CGFloat = 15 + leadingInset
        let cy: CGFloat = 17
        let glyph = NSAttributedString(string: ">_", attributes: [
            .font: Style.glyphFont, .foregroundColor: Theme.textMuted])
        let glyphSize = Style.glyphSize
        glyph.draw(at: NSPoint(x: x0, y: cy - glyphSize.height / 2))

        let name = NSAttributedString(string: pane.name ?? parts.name, attributes: [
            .font: Style.nameFont, .foregroundColor: Theme.textPrimary])
        let nameSize = name.size()
        let nx = x0 + glyphSize.width + 8
        name.draw(at: NSPoint(x: nx, y: cy - nameSize.height / 2))

        let dx = nx + nameSize.width + 6
        let maxW = bounds.width - dx - 100
        guard maxW > 20 else { return }
        var detail = parts.detail.isEmpty ? Fmt.tildePath(pane.cwd) : parts.detail
        if !pane.isRunning { detail += detail.isEmpty ? "" : "  ·  "; detail += "exited \(pane.exitCode ?? 0)" }
        let det = NSAttributedString(string: detail, attributes: [
            .font: Style.detailFont, .foregroundColor: Theme.textMuted])
        let detH = det.size().height
        det.draw(with: NSRect(x: dx, y: cy - detH / 2, width: maxW, height: detH),
                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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

    /// Leaves at the last reload, to tell a pane opening or closing from a session switch.
    private var lastLeaves: [String] = []

    func reload() {
        let leaves = root?.leaves ?? []
        if PaneBehavior.shared.settings.autobalanceSplits, LayoutNode.isPaneChange(from: lastLeaves, to: leaves) {
            root?.balance()
        }
        lastLeaves = leaves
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
        let (a, b) = PaneGeometry.splitRects(r, vertical: n.vertical, ratio: n.ratio, gutter: g)
        let gutter = n.vertical ? NSRect(x: r.minX, y: a.maxY, width: r.width, height: g)
                                : NSRect(x: a.maxX, y: r.minY, width: g, height: r.height)
        gutters.append((gutter, n, r))
        place(n.children[0], in: a); place(n.children[1], in: b)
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
        d.node.dragged = true
        needsLayout = true
    }

    override func mouseUp(with event: NSEvent) {
        if dragging != nil { dragging = nil; onLayoutChanged?() }
    }
}
