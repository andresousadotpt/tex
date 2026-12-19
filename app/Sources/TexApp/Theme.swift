import AppKit
import SwiftUI

/// Design tokens shared by AppKit and SwiftUI code. Colours come from the current
/// theme and interface style (`Appearance`); reading them in a SwiftUI body re-renders
/// that view when the appearance changes.
enum Theme {
    private static var c: ResolvedColors { Appearance.shared.colors }
    static var windowBG: NSColor { c.windowBG }
    static var cardBG: NSColor { c.cardBG }
    static var cardBorder: NSColor { c.cardBorder }
    static var rowSelected: NSColor { c.rowSelected }
    static var paletteBG: NSColor { c.paletteBG }
    static var paletteSelected: NSColor { c.paletteSelected }
    static var strong: NSColor { c.strong }
    static var textPrimary: NSColor { c.textPrimary }
    static var textBright: NSColor { c.textBright }
    static var textRow: NSColor { c.textRow }
    static var textSecondary: NSColor { c.textSecondary }
    static var textMuted: NSColor { c.textMuted }
    static var textFaint: NSColor { c.textFaint }
    static var accent: NSColor { c.accent }
    static var green: NSColor { c.green }
    static var red: NSColor { c.red }
    static var dangerFill: NSColor { c.dangerFill }
    // Find: Rex-like pill and match highlights.
    static var findBG: NSColor { c.paletteBG }
    static var findBorder: NSColor { c.strong }
    static var findNoMatch: NSColor { c.red }
    static var findMatch: NSColor { c.findMatch.withAlphaComponent(0.30) }
    static var findSelected: NSColor { c.findMatch }
    /// How opaque the terminal background is in the Glass style.
    static let glassTerminalAlpha: CGFloat = 0.94
    /// Fades the pane behind the matches while a find is active (towards white in light themes).
    static var findDim: NSColor {
        Appearance.shared.active.isLight ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.45)
    }
    static var findSelectedText: NSColor { NSColor(hex: Appearance.shared.active.termBg) ?? .black }
    static var group: NSColor { c.group }
    static var divider: NSColor { c.divider }
    static var control: NSColor { c.control }
    static var field: NSColor { c.field }

    static let sidebarWidth: CGFloat = 240
    static let cardMargin: CGFloat = 8
    static let cardRadius: CGFloat = 10
    static let cardHeader: CGFloat = 34
}

extension Color {
    init(_ ns: NSColor) { self.init(nsColor: ns) }
    static var texWindow: Color { Color(Theme.windowBG) }
    static var texCard: Color { Color(Theme.cardBG) }
    static var texBorder: Color { Color(Theme.cardBorder) }
    static var texRowSelected: Color { Color(Theme.rowSelected) }
    static var texPalette: Color { Color(Theme.paletteBG) }
    static var texPaletteSelected: Color { Color(Theme.paletteSelected) }
    static var texStrong: Color { Color(Theme.strong) }
    static var texPrimary: Color { Color(Theme.textPrimary) }
    static var texBright: Color { Color(Theme.textBright) }
    static var texRow: Color { Color(Theme.textRow) }
    static var texSecondary: Color { Color(Theme.textSecondary) }
    static var texMuted: Color { Color(Theme.textMuted) }
    static var texFaint: Color { Color(Theme.textFaint) }
    static var texAccent: Color { Color(Theme.accent) }
    static var texGreen: Color { Color(Theme.green) }
    static var texRed: Color { Color(Theme.red) }
    static var texDangerFill: Color { Color(Theme.dangerFill) }
    static var texFindSelected: Color { Color(Theme.findSelected) }
    static var texGroup: Color { Color(Theme.group) }
    static var texDivider: Color { Color(Theme.divider) }
    static var texControl: Color { Color(Theme.control) }
    static var texField: Color { Color(Theme.field) }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

/// Cache of parsed `#RRGGBB` colours (the daemon sends hex strings per style).
enum ColorCache {
    private static var cache: [String: CGColor] = [:]
    static func cg(_ hex: String?) -> CGColor? {
        guard let hex else { return nil }
        if let c = cache[hex] { return c }
        guard let ns = NSColor(hex: hex) else { return nil }
        let c = ns.cgColor
        cache[hex] = c
        return c
    }
}

/// Terminal font handling (chosen family, else JetBrains Mono → SF Mono), size adjustable with ⌘+/⌘-/⌘0.
final class TerminalFonts {
    static let shared = TerminalFonts()
    static let defaultSize: CGFloat = 13
    static let changed = Notification.Name("TexTerminalFontChanged")

    private(set) var size: CGFloat
    /// Font family chosen in Settings; empty means the default (JetBrains Mono, else SF Mono).
    private(set) var family: String
    private(set) var regular: NSFont = .systemFont(ofSize: 13)
    private(set) var bold: NSFont = .systemFont(ofSize: 13)
    private(set) var italic: NSFont = .systemFont(ofSize: 13)
    private(set) var boldItalic: NSFont = .systemFont(ofSize: 13)
    private(set) var cellWidth: CGFloat = 8
    private(set) var cellHeight: CGFloat = 18
    private(set) var ascent: CGFloat = 13
    /// Natural advance of one glyph in `regular`; used to kern runs onto the cell grid.
    private(set) var advance: CGFloat = 8

    private init() {
        let saved = UserDefaults.standard.double(forKey: "terminalFontSize")
        size = saved >= 8 ? CGFloat(saved) : TerminalFonts.defaultSize
        family = UserDefaults.standard.string(forKey: "terminalFontFamily") ?? ""
        rebuild()
    }

    func setSize(_ s: CGFloat) {
        size = min(max(s, 8), 32)
        UserDefaults.standard.set(Double(size), forKey: "terminalFontSize")
        rebuild()
        NotificationCenter.default.post(name: TerminalFonts.changed, object: nil)
    }

    /// Rebuilds the fonts after a typography or padding setting changed (`TerminalAppearance`).
    func reload() {
        rebuild()
        NotificationCenter.default.post(name: TerminalFonts.changed, object: nil)
    }

    func setFamily(_ f: String) {
        family = f
        UserDefaults.standard.set(f, forKey: "terminalFontFamily")
        rebuild()
        NotificationCenter.default.post(name: TerminalFonts.changed, object: nil)
    }

    /// Installed fixed-pitch font families, for the Settings picker.
    static func monospacedFamilies() -> [String] {
        let fm = NSFontManager.shared
        return fm.availableFontFamilies.filter { fam in
            guard let members = fm.availableMembers(ofFontFamily: fam), let first = members.first,
                  let name = first.first as? String, let f = NSFont(name: name, size: 12) else { return false }
            return f.isFixedPitch && !fam.hasPrefix(".")
        }.sorted()
    }

    private func rebuild() {
        let fm = NSFontManager.shared
        let look = TerminalAppearance.shared.settings
        let weight = look.fontWeight
        let w = weight.managerWeight, bw = weight.boldManagerWeight
        if !family.isEmpty, let base = fm.font(withFamily: family, traits: [], weight: w, size: size) {
            regular = base
            bold = fm.font(withFamily: family, traits: .boldFontMask, weight: bw, size: size) ?? base
            italic = fm.font(withFamily: family, traits: .italicFontMask, weight: w, size: size) ?? base
            boldItalic = fm.font(withFamily: family, traits: [.boldFontMask, .italicFontMask], weight: bw, size: size) ?? bold
        } else if weight != .regular {
            let base = fm.font(withFamily: "JetBrains Mono", traits: [], weight: w, size: size)
                ?? NSFont.monospacedSystemFont(ofSize: size, weight: weight.nsWeight)
            let fam = base.familyName ?? "JetBrains Mono"
            regular = base
            bold = fm.font(withFamily: fam, traits: .boldFontMask, weight: bw, size: size)
                ?? fm.convert(base, toHaveTrait: .boldFontMask)
            italic = fm.font(withFamily: fam, traits: .italicFontMask, weight: w, size: size)
                ?? fm.convert(base, toHaveTrait: .italicFontMask)
            boldItalic = fm.font(withFamily: fam, traits: [.boldFontMask, .italicFontMask], weight: bw, size: size)
                ?? fm.convert(bold, toHaveTrait: .italicFontMask)
        } else {
            let base = NSFont(name: "JetBrainsMono-Regular", size: size)
                ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            regular = base
            bold = NSFont(name: "JetBrainsMono-Bold", size: size) ?? fm.convert(base, toHaveTrait: .boldFontMask)
            italic = NSFont(name: "JetBrainsMono-Italic", size: size) ?? fm.convert(base, toHaveTrait: .italicFontMask)
            boldItalic = NSFont(name: "JetBrainsMono-BoldItalic", size: size)
                ?? fm.convert(bold, toHaveTrait: .italicFontMask)
        }
        if !look.ligatures {
            regular = Ligatures.apply(false, to: regular)
            bold = Ligatures.apply(false, to: bold)
            italic = Ligatures.apply(false, to: italic)
            boldItalic = Ligatures.apply(false, to: boldItalic)
        }
        let base = regular
        let ct = base as CTFont
        var glyph = CGGlyph(0)
        var ch: UniChar = 0x4D // "M"
        CTFontGetGlyphsForCharacters(ct, &ch, &glyph, 1)
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(ct, .horizontal, &glyph, &adv, 1)
        advance = adv.width
        cellWidth = look.cellWidth(advance: adv.width)
        let m = look.cellMetrics(ascent: CTFontGetAscent(ct), descent: CTFontGetDescent(ct),
                                 leading: CTFontGetLeading(ct), size: size)
        cellHeight = m.height
        ascent = m.ascent
    }

    func font(bold b: Bool, italic i: Bool) -> NSFont {
        switch (b, i) {
        case (true, true): return boldItalic
        case (true, false): return bold
        case (false, true): return italic
        default: return regular
        }
    }
}

/// Logo artwork, embedded so the app renders it without bundle resources (NSImage reads SVG).
enum Logo {
    static let markPath = "M404 190H500V384H720V544H608V480H500V834H404V480H304V384H404Z"
    /// Bounding box of `markPath`, as an SVG viewBox and its width/height ratio.
    static let markViewBox = "304 190 416 644"
    static let markAspect: CGFloat = 416.0 / 644.0

    static let markSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(markViewBox)" width="416" height="644">
      <path d="\(markPath)" fill="#FF7A1F"/>
    </svg>
    """

    static let iconSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
      <defs>
        <radialGradient id="bg" cx="50%" cy="42%" r="75%">
          <stop offset="0" stop-color="#232325"/><stop offset="1" stop-color="#161617"/>
        </radialGradient>
        <linearGradient id="glyph" x1="0" y1="190" x2="0" y2="834" gradientUnits="userSpaceOnUse">
          <stop offset="0" stop-color="#FF8A2E"/><stop offset="1" stop-color="#EE5A10"/>
        </linearGradient>
      </defs>
      <rect width="1024" height="1024" rx="184" fill="url(#bg)"/>
      <path d="\(markPath)" fill="url(#glyph)"/>
    </svg>
    """

    static let mark: NSImage = NSImage(data: Data(markSVG.utf8)) ?? NSImage()

    /// The bundled .icns when running from Tex.app, else the SVG.
    static let appIcon: NSImage = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) { return img }
        return NSImage(data: Data(iconSVG.utf8)) ?? NSImage()
    }()
}

enum Fmt {
    /// "2d 4h", "13m", "4s".
    static func duration(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { let h = s / 3600, m = (s % 3600) / 60; return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
        let d = s / 86400, h = (s % 86400) / 3600
        return h > 0 ? "\(d)d \(h)h" : "\(d)d"
    }

    /// Largest unit only: "6h", "2d".
    static func coarse(_ t: TimeInterval) -> String {
        String(duration(t).split(separator: " ").first ?? "0s")
    }

    static func tildePath(_ p: String) -> String {
        let home = NSHomeDirectory()
        if p == home { return "~" }
        if p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    static func date(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        return isoFrac.date(from: s) ?? iso.date(from: s)
    }
}
