import Foundation
import CoreGraphics

/// One floating pane: its card frame (main-area coordinates, flipped) and whether it is
/// minimized to a capsule.
struct FloatingPane: Codable, Equatable {
    var id: String
    var frame: CGRect
    var minimized = false

    init(id: String, frame: CGRect, minimized: Bool = false) {
        self.id = id; self.frame = frame; self.minimized = minimized
    }

    enum CodingKeys: String, CodingKey { case id = "pane", x, y, w, h, minimized = "min" }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        frame = CGRect(x: try c.decode(Double.self, forKey: .x), y: try c.decode(Double.self, forKey: .y),
                       width: try c.decode(Double.self, forKey: .w), height: try c.decode(Double.self, forKey: .h))
        minimized = try c.decodeIfPresent(Bool.self, forKey: .minimized) ?? false
    }

    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(Double(frame.minX), forKey: .x)
        try c.encode(Double(frame.minY), forKey: .y)
        try c.encode(Double(frame.width), forKey: .w)
        try c.encode(Double(frame.height), forKey: .h)
        if minimized { try c.encode(true, forKey: .minimized) }
    }
}

/// Floating panes of one session, back to front. Pure state: the window controller owns
/// one and FloatingContainerView draws it. Persisted per session like LayoutNode.
struct FloatingLayout: Codable, Equatable {
    static let minSize = CGSize(width: 240, height: 140)

    private(set) var panes: [FloatingPane] = []
    /// The floating pane shown filling the main area (not persisted).
    var zoomed: String?

    enum CodingKeys: String, CodingKey { case panes }

    var isEmpty: Bool { panes.isEmpty }
    var ids: Set<String> { Set(panes.map(\.id)) }
    func contains(_ id: String) -> Bool { panes.contains { $0.id == id } }
    func pane(_ id: String) -> FloatingPane? { panes.first { $0.id == id } }
    func isMinimized(_ id: String) -> Bool { pane(id)?.minimized ?? false }
    /// Shown panes, back to front.
    var visible: [String] { panes.filter { !$0.minimized }.map(\.id) }
    /// Minimized panes, in the order they were minimized.
    var minimized: [String] { panes.filter(\.minimized).map(\.id) }
    /// The frontmost shown pane.
    var top: String? { visible.last }

    // MARK: changes

    /// Floats `id` on top with `frame`, or a default cascaded frame, clamped to `area`.
    mutating func add(_ id: String, frame: CGRect? = nil, in area: CGRect) {
        remove(id)
        let f = frame ?? Self.defaultFrame(in: area, index: panes.count)
        panes.append(FloatingPane(id: id, frame: Self.clamp(f, to: area)))
    }

    @discardableResult
    mutating func remove(_ id: String) -> Bool {
        guard let i = panes.firstIndex(where: { $0.id == id }) else { return false }
        panes.remove(at: i)
        if zoomed == id { zoomed = nil }
        return true
    }

    /// Brings `id` to the front.
    mutating func raise(_ id: String) {
        guard let i = panes.firstIndex(where: { $0.id == id }), i != panes.count - 1 else { return }
        panes.append(panes.remove(at: i))
    }

    mutating func setFrame(_ id: String, _ frame: CGRect, in area: CGRect) {
        guard let i = panes.firstIndex(where: { $0.id == id }) else { return }
        panes[i].frame = Self.clamp(frame, to: area)
    }

    /// Minimizing moves the pane to the end, so the last minimized pane is restored first.
    mutating func setMinimized(_ id: String, _ m: Bool) {
        guard let i = panes.firstIndex(where: { $0.id == id }) else { return }
        var p = panes.remove(at: i)
        p.minimized = m
        panes.append(p)
        if m && zoomed == id { zoomed = nil }
    }

    enum MinimizeResult: Equatable { case minimized(String), restored(String), none }

    /// ⌥⌘M: minimizes `focused` if it is a shown floating pane, otherwise restores the most
    /// recently minimized one.
    mutating func toggleMinimize(focused: String?) -> MinimizeResult {
        if let f = focused, let p = pane(f), !p.minimized {
            setMinimized(f, true)
            return .minimized(f)
        }
        if let r = minimized.last {
            setMinimized(r, false)
            return .restored(r)
        }
        return .none
    }

    /// ⌥⇧⌘↵: minimizes every pane, or restores them all if all are minimized. Returns true
    /// if the panes are now minimized.
    @discardableResult
    mutating func toggleMinimizeAll() -> Bool {
        let minimize = panes.contains { !$0.minimized }
        for i in panes.indices { panes[i].minimized = minimize }
        if minimize { zoomed = nil }
        return minimize
    }

    /// Drops panes that no longer exist.
    mutating func prune(keeping live: Set<String>) {
        panes.removeAll { !live.contains($0.id) }
        if let z = zoomed, !live.contains(z) { zoomed = nil }
    }

    // MARK: geometry

    /// About 60% of the area, centred, shifted down-right for each pane already floating.
    static func defaultFrame(in area: CGRect, index: Int) -> CGRect {
        let w = min(max(area.width * 0.6, minSize.width), area.width)
        let h = min(max(area.height * 0.6, minSize.height), area.height)
        let step = CGFloat(index % 6) * 26
        let f = CGRect(x: (area.midX - w / 2 + step).rounded(), y: (area.midY - h / 2 + step).rounded(), width: w, height: h)
        return clamp(f, to: area)
    }

    /// Keeps a frame at least `minSize` (or the area, if smaller) and fully inside `area`.
    static func clamp(_ f: CGRect, to area: CGRect) -> CGRect {
        let minW = min(minSize.width, area.width), minH = min(minSize.height, area.height)
        let w = min(max(f.width, minW), area.width), h = min(max(f.height, minH), area.height)
        let x = min(max(f.minX, area.minX), area.maxX - w)
        let y = min(max(f.minY, area.minY), area.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Edges being dragged; empty means the whole frame moves.
    struct Edges: OptionSet, Hashable {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2)
        static let top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
    }

    /// The frame after dragging `edges` (or the whole frame) of `start` by `delta`
    /// (flipped: +y is down), kept inside `area` and at least `minSize`.
    static func dragged(_ start: CGRect, edges: Edges, by delta: CGSize, in area: CGRect) -> CGRect {
        if edges.isEmpty { return clamp(start.offsetBy(dx: delta.width, dy: delta.height), to: area) }
        let minW = min(minSize.width, area.width), minH = min(minSize.height, area.height)
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if edges.contains(.left) { minX = min(max(minX + delta.width, area.minX), maxX - minW) }
        if edges.contains(.right) { maxX = max(min(maxX + delta.width, area.maxX), minX + minW) }
        if edges.contains(.top) { minY = min(max(minY + delta.height, area.minY), maxY - minH) }
        if edges.contains(.bottom) { maxY = max(min(maxY + delta.height, area.maxY), minY + minH) }
        return clamp(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), to: area)
    }

    // MARK: persistence

    func encoded() -> Data? { try? JSONEncoder().encode(self) }
    static func decode(_ d: Data) -> FloatingLayout? { try? JSONDecoder().decode(FloatingLayout.self, from: d) }

    static func load(session: String, defaults: UserDefaults = .standard) -> FloatingLayout {
        defaults.data(forKey: "floating." + session).flatMap(decode) ?? FloatingLayout()
    }

    func save(session: String, defaults: UserDefaults = .standard) {
        if panes.isEmpty { defaults.removeObject(forKey: "floating." + session) }
        else if let d = encoded() { defaults.set(d, forKey: "floating." + session) }
    }
}
