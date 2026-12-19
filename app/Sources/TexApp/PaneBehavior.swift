import AppKit
import Observation

// Settings › Appearance › Splits & Focus: how panes take focus, share space and show
// which one is active. App-side only. UserDefaults keys follow Rex's names.

struct PaneBehaviorSettings: Equatable {
    enum Key {
        static let focusFollowsMouse = "focusFollowsMouse"
        static let autobalance = "autobalanceSplits"
        static let highlight = "highlightActivePane"
        static let highlightOpacity = "activePaneHighlightOpacity"
    }

    static let highlightOpacityRange: ClosedRange<Double> = 0.1...1

    /// Focus a pane when the pointer moves over it.
    var focusFollowsMouse = false
    /// Even out a window's panes when one opens or closes; dragged dividers stay put.
    var autobalanceSplits = false
    /// Accent edge on the focused pane when a window shows more than one.
    var highlightActivePane = true
    var highlightOpacity: Double = 0.35

    init() {}

    init(defaults d: UserDefaults) {
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
        focusFollowsMouse = bool(Key.focusFollowsMouse, false)
        autobalanceSplits = bool(Key.autobalance, false)
        highlightActivePane = bool(Key.highlight, true)
        if let n = d.object(forKey: Key.highlightOpacity) as? NSNumber {
            highlightOpacity = min(max(n.doubleValue, Self.highlightOpacityRange.lowerBound),
                                   Self.highlightOpacityRange.upperBound)
        }
    }

    func save(to d: UserDefaults) {
        d.set(focusFollowsMouse, forKey: Key.focusFollowsMouse)
        d.set(autobalanceSplits, forKey: Key.autobalance)
        d.set(highlightActivePane, forKey: Key.highlight)
        d.set(highlightOpacity, forKey: Key.highlightOpacity)
    }

    /// Alpha of the focused card's accent border, or nil for the plain card border.
    func focusBorderAlpha(focused: Bool) -> Double? {
        focused && highlightActivePane ? highlightOpacity : nil
    }
}

/// The live pane behaviour settings. Changes post `PaneBehavior.changed`.
@Observable
final class PaneBehavior {
    static let shared = PaneBehavior(defaults: .standard)
    static let changed = Notification.Name("PaneBehavior.changed")

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var settings: PaneBehaviorSettings

    init(defaults: UserDefaults) {
        self.defaults = defaults
        settings = PaneBehaviorSettings(defaults: defaults)
    }

    func update(_ change: (inout PaneBehaviorSettings) -> Void) {
        let old = settings
        change(&settings)
        guard settings != old else { return }
        settings.save(to: defaults)
        guard self === PaneBehavior.shared else { return }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

// MARK: - autobalance

extension LayoutNode {
    /// How many panes this subtree lines up along one axis (`vertical`: rows, else columns).
    func span(vertical v: Bool) -> Int {
        guard !isLeaf, children.count == 2 else { return 1 }
        let a = children[0].span(vertical: v), b = children[1].span(vertical: v)
        return vertical == v ? a + b : max(a, b)
    }

    /// Gives every pane in a row or column the same share. Splits whose divider was
    /// dragged keep their ratio; the splits inside them are still balanced.
    func balance() {
        guard !isLeaf, children.count == 2 else { return }
        if dragged != true {
            let a = children[0].span(vertical: vertical), b = children[1].span(vertical: vertical)
            ratio = Double(a) / Double(a + b)
        }
        children.forEach { $0.balance() }
    }

    /// Whether going from `old` to `new` leaves is a pane opening or closing in the same
    /// layout (they share a pane and differ), not a switch to another session's layout.
    static func isPaneChange(from old: [String], to new: [String]) -> Bool {
        let o = Set(old), n = Set(new)
        return o != n && !o.isDisjoint(with: n)
    }
}
