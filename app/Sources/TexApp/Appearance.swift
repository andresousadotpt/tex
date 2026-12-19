import AppKit
import Observation

/// A colour theme: the app's chrome plus the terminal colours sent to the daemon (`set_theme`).
struct TexTheme: Identifiable, Equatable {
    let id: String
    let name: String

    // Chrome
    let windowBG: String       // window, sidebar, gaps between cards
    let cardBG: String         // pane cards, settings content
    let cardBorder: String
    let rowSelected: String
    let paletteBG: String      // popovers, palette, find pill
    let paletteSelected: String
    let strong: String         // toggle track off, selected segment
    let textBright: String
    let textPrimary: String
    let textRow: String
    let textSecondary: String
    let textMuted: String
    let textFaint: String
    let accent: String
    let green: String
    let red: String
    let dangerFill: String
    let findMatch: String
    // Settings
    let group: String
    let divider: String
    let control: String
    let field: String

    // Terminal
    let termFg: String
    let termBg: String
    let termCursor: String
    let ansi: [String] // 16 entries

    static func == (a: TexTheme, b: TexTheme) -> Bool { a.id == b.id }

    /// The `set_theme` payload.
    var protocolColors: [String: Any] { ["fg": termFg, "bg": termBg, "cursor": termCursor, "palette": ansi] }

    /// tex's own look (the original, and the default).
    static let tex = TexTheme(
        id: "tex", name: "Tex",
        windowBG: "#16181C", cardBG: "#0D0E11", cardBorder: "#22252B", rowSelected: "#262930",
        paletteBG: "#1A1C21", paletteSelected: "#2A2D35", strong: "#33363F",
        textBright: "#F2F3F6", textPrimary: "#E6E8EE", textRow: "#C9CCD4", textSecondary: "#8A90A0",
        textMuted: "#6B7080", textFaint: "#4B5060",
        accent: "#FF7A1F", green: "#4FB477", red: "#E5534B", dangerFill: "#2A1D1D", findMatch: "#F2C14A",
        group: "#15171B", divider: "#1F2227", control: "#262930", field: "#1E2026",
        termFg: "#C9CCD4", termBg: "#0D0E11", termCursor: "#FF7A1F",
        ansi: ["#1C1E24", "#E5534B", "#6FCF97", "#F2C14A", "#79C0FF", "#D2A8FF", "#56D4DD", "#C9CCD4",
               "#4B5060", "#FF7B72", "#7EE787", "#FFD580", "#A5D6FF", "#E2C5FF", "#8AE9F0", "#F2F3F6"])

    /// Rex's Merino Dark: blue-black panes, GitHub-style ANSI, blue accent.
    static let rex = TexTheme(
        id: "rex", name: "Rex",
        windowBG: "#131519", cardBG: "#0F1319", cardBorder: "#2E3135", rowSelected: "#222529",
        paletteBG: "#1E2023", paletteSelected: "#2D2F32", strong: "#424549",
        textBright: "#FFFFFF", textPrimary: "#F2F6F9", textRow: "#E6EDF3", textSecondary: "#82878C",
        textMuted: "#666A6F", textFaint: "#5A5E63",
        accent: "#3485FA", green: "#3FB950", red: "#FF7B72", dangerFill: "#2E2125", findMatch: "#D29922",
        group: "#1C1E22", divider: "#202327", control: "#222529", field: "#222427",
        termFg: "#E6EDF3", termBg: "#0D1117", termCursor: "#2F81F7",
        ansi: ["#484F58", "#FF7B72", "#3FB950", "#D29922", "#58A6FF", "#BC8CFF", "#39C5CF", "#B1BAC4",
               "#6E7681", "#FFA198", "#56D364", "#E3B341", "#79C0FF", "#D2A8FF", "#56D4DD", "#FFFFFF"])

    static let all: [TexTheme] = [.tex, .rex]
    static func named(_ id: String?) -> TexTheme { all.first { $0.id == id } ?? .tex }
}

/// Classic: solid window and panes. Glass: the desktop shows through, blurred, behind
/// translucent panes with a light rim.
enum InterfaceStyle: String, CaseIterable, Identifiable {
    case classic, glass
    var id: String { rawValue }
    var label: String { self == .classic ? "Classic" : "Glass" }
}

/// The chosen theme and interface style (Settings → Appearance), stored in UserDefaults.
/// SwiftUI views that read colours through `Theme`/`Color.tex*` re-render on change;
/// AppKit views refresh on `Appearance.changed`.
@Observable
final class Appearance {
    static let shared = Appearance()
    static let changed = Notification.Name("TexAppearanceChanged")

    var theme: TexTheme {
        didSet { save(); rebuild() }
    }
    var style: InterfaceStyle {
        didSet { save(); rebuild() }
    }

    /// Parsed colours for the current theme and style.
    private(set) var colors = ResolvedColors(theme: .tex, glass: false)

    var isGlass: Bool { style == .glass }

    private init() {
        let d = UserDefaults.standard
        theme = TexTheme.named(d.string(forKey: "appearance.theme"))
        style = InterfaceStyle(rawValue: d.string(forKey: "appearance.style") ?? "") ?? .classic
        colors = ResolvedColors(theme: theme, glass: style == .glass)
    }

    private func save() {
        // Demo runs (screenshots, smoke tests) never change the saved choice.
        if ProcessInfo.processInfo.environment["TEX_UI_DEMO"] != nil { return }
        UserDefaults.standard.set(theme.id, forKey: "appearance.theme")
        UserDefaults.standard.set(style.rawValue, forKey: "appearance.style")
    }

    private func rebuild() {
        colors = ResolvedColors(theme: theme, glass: isGlass)
        NotificationCenter.default.post(name: Appearance.changed, object: nil)
    }
}

/// NSColors for one theme + style. In glass, the surfaces that cover the backdrop
/// (window, cards) are translucent and borders become a light rim.
struct ResolvedColors {
    let windowBG, cardBG, cardBorder, rowSelected, paletteBG, paletteSelected, strong: NSColor
    let textBright, textPrimary, textRow, textSecondary, textMuted, textFaint: NSColor
    let accent, green, red, dangerFill, findMatch: NSColor
    let group, divider, control, field: NSColor

    init(theme t: TexTheme, glass: Bool) {
        func c(_ h: String) -> NSColor { NSColor(hex: h) ?? .magenta }
        windowBG = glass ? c(t.windowBG).withAlphaComponent(0.45) : c(t.windowBG)
        cardBG = glass ? c(t.cardBG).withAlphaComponent(0.62) : c(t.cardBG)
        cardBorder = glass ? NSColor.white.withAlphaComponent(0.11) : c(t.cardBorder)
        group = glass ? c(t.group).withAlphaComponent(0.7) : c(t.group)
        rowSelected = c(t.rowSelected)
        paletteBG = c(t.paletteBG)
        paletteSelected = c(t.paletteSelected)
        strong = c(t.strong)
        textBright = c(t.textBright); textPrimary = c(t.textPrimary); textRow = c(t.textRow)
        textSecondary = c(t.textSecondary); textMuted = c(t.textMuted); textFaint = c(t.textFaint)
        accent = c(t.accent); green = c(t.green); red = c(t.red); dangerFill = c(t.dangerFill)
        findMatch = c(t.findMatch)
        divider = c(t.divider); control = c(t.control); field = c(t.field)
    }
}

/// AppKit views that copy theme colours into layers or controls. `Appearance.refresh(window:)`
/// calls them after a change; views that read `Theme` in `draw(_:)` only need a redraw.
protocol ThemeRefreshing: NSView {
    func refreshTheme()
}

extension Appearance {
    /// Applies the window background for the current style and refreshes every view in it.
    /// In glass, a behind-window blur (tagged `GlassBackdrop`) sits under `content`.
    static func refresh(window w: NSWindow, content: NSView) {
        let glass = shared.isGlass
        w.isOpaque = !glass
        w.backgroundColor = glass ? .clear : Theme.windowBG
        let existing = content.subviews.first { $0 is GlassBackdrop }
        if glass, existing == nil {
            let v = GlassBackdrop(frame: content.bounds)
            v.autoresizingMask = [.width, .height]
            content.addSubview(v, positioned: .below, relativeTo: nil)
        } else if !glass {
            existing?.removeFromSuperview()
        }
        content.layer?.backgroundColor = Theme.windowBG.cgColor
        visit(content)
        w.invalidateShadow()
    }

    private static func visit(_ v: NSView) {
        (v as? ThemeRefreshing)?.refreshTheme()
        v.needsDisplay = true
        for s in v.subviews { visit(s) }
    }
}

/// The blurred desktop behind a glass window.
final class GlassBackdrop: NSVisualEffectView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .underWindowBackground
        blendingMode = .behindWindow
        state = .active
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
