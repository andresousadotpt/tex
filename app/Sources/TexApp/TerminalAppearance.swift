import AppKit
import CoreText
import Observation

// Terminal appearance settings (Settings → Terminal and Appearance): cursor, typography,
// contrast, padding, dimming and selection. Everything here is app-side; the daemon only
// reports the cursor's position, visibility and the shape/blink a program asked for.
// UserDefaults keys follow Rex's names where Rex has the same setting.

enum CursorShape: String, CaseIterable, Identifiable {
    case block, bar, underline
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// The shape a program asked for, from `CursorInfo.style`. libghostty reports its default
    /// (no DECSCUSR, or DECSCUSR 0) as "block", so only bar and underline count as a request;
    /// "block"/"block_hollow"/unknown mean "no request" and the setting applies.
    static func programRequest(_ style: String) -> CursorShape? {
        switch style {
        case "bar": return .bar
        case "underline": return .underline
        default: return nil
        }
    }

    /// Force style off: the program's shape wins. Force style on: the setting always wins.
    static func resolve(program style: String, setting: CursorShape, forced: Bool) -> CursorShape {
        if forced { return setting }
        return programRequest(style) ?? setting
    }
}

enum CursorBlinkSpeed: String, CaseIterable, Identifiable {
    case off, slow, normal, fast
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Half-period (time the cursor stays on, then off); nil = no blinking.
    var interval: TimeInterval? {
        switch self {
        case .off: return nil
        case .slow: return 0.9
        case .normal: return 0.6
        case .fast: return 0.35
        }
    }

    /// Whether the cursor blinks: never when Off; with Force style the setting alone decides,
    /// otherwise the program can ask for a steady cursor.
    func blinks(programBlink: Bool, forced: Bool) -> Bool {
        interval != nil && (forced || programBlink)
    }
}

enum CursorShader: String, CaseIterable, Identifiable {
    case off, trail, glow
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum TerminalFontWeight: String, CaseIterable, Identifiable {
    case light, regular, medium, semibold, bold
    var id: String { rawValue }
    var label: String { self == .semibold ? "Semibold" : rawValue.capitalized }
    /// NSFontManager weight (0–15; 5 = regular, 9 = bold).
    var managerWeight: Int {
        switch self {
        case .light: return 3
        case .regular: return 5
        case .medium: return 6
        case .semibold: return 8
        case .bold: return 9
        }
    }
    var nsWeight: NSFont.Weight {
        switch self {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }
    /// Weight used for bold text: at least bold, and heavier than the base weight.
    var boldManagerWeight: Int { max(9, managerWeight + 3) }
}

/// All terminal appearance settings, as a value so the logic is testable.
struct TerminalAppearanceSettings: Equatable {
    // Cursor
    var cursorStyle: CursorShape = .block
    var blinkSpeed: CursorBlinkSpeed = .normal
    /// Bar width / underline height in points (Bar and Underline only).
    var cursorThickness: Double = 1
    var cursorRounded = false
    var cursorGlides = false
    var cursorStyleForced = false
    var cursorShader: CursorShader = .off
    // Typography
    var fontWeight: TerminalFontWeight = .regular
    /// Extra points added to each cell's width.
    var characterSpacing: Double = 0
    /// Multiplier on the font's natural line height.
    var lineHeight: Double = 1
    var ligatures = true
    // Colours
    var improveContrast = false
    /// WCAG contrast ratio text is pushed to when `improveContrast` is on (1–21).
    var minimumContrast: Double = 4.5
    var selectionRounded = false
    // Layout
    var paddingX: Double = 14
    var paddingY: Double = 6
    // Panes
    var dimUnfocused = true
    var fadedPaneOpacity: Double = 0.5

    static let thicknessRange: ClosedRange<Double> = 1...4
    static let characterSpacingRange: ClosedRange<Double> = -1...4
    static let lineHeightRange: ClosedRange<Double> = 0.8...1.6
    static let minimumContrastRange: ClosedRange<Double> = 1...7
    static let paddingXRange: ClosedRange<Double> = 0...40
    static let paddingYRange: ClosedRange<Double> = 0...30
    static let fadedOpacityRange: ClosedRange<Double> = 0.2...1

    enum Key {
        static let cursorStyle = "terminalCursorStyle"
        static let blink = "terminalCursorBlinkInterval"
        static let thickness = "terminalCursorThickness"
        static let rounded = "terminalCursorRounded"
        static let glides = "terminalCursorGlides"
        static let forced = "isTerminalCursorStyleForced"
        static let shader = "terminal.cursor.shader"
        static let fontWeight = "terminalFontWeight"
        static let characterSpacing = "terminalCharacterSpacing"
        static let lineHeight = "terminalLineHeight"
        static let ligatures = "terminalAllowsLigatures"
        static let improveContrast = "terminalImproveTextContrast"
        static let minimumContrast = "minimumContrast"
        static let selectionCorners = "terminal.selection.corners"
        static let paddingX = "terminalPaddingX"
        static let paddingY = "terminalPaddingY"
        static let dimUnfocused = "dimsUnfocusedPanes"
        static let fadedOpacity = "fadedPaneOpacity"
        /// Old tex setting (Bool), migrated to `blink`.
        static let legacyBlink = "cursorBlink"
    }

    static func clamp(_ v: Double, _ r: ClosedRange<Double>, step: Double? = nil) -> Double {
        var x = min(max(v, r.lowerBound), r.upperBound)
        if let step, step > 0 { x = (x / step).rounded() * step }
        return min(max(x, r.lowerBound), r.upperBound)
    }

    /// Thickness snapped to 0.5 pt steps within 1–4.
    var thickness: CGFloat { CGFloat(Self.clamp(cursorThickness, Self.thicknessRange, step: 0.5)) }

    init() {}

    init(defaults d: UserDefaults) {
        func dbl(_ k: String, _ def: Double, _ r: ClosedRange<Double>) -> Double {
            (d.object(forKey: k) as? NSNumber).map { Self.clamp($0.doubleValue, r) } ?? def
        }
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) as? Bool ?? def }
        cursorStyle = CursorShape(rawValue: d.string(forKey: Key.cursorStyle) ?? "") ?? .block
        if let s = d.string(forKey: Key.blink), let b = CursorBlinkSpeed(rawValue: s) {
            blinkSpeed = b
        } else if d.object(forKey: Key.legacyBlink) as? Bool == false {
            blinkSpeed = .off // migrated: "Blinking cursor" was turned off
        }
        cursorThickness = dbl(Key.thickness, 1, Self.thicknessRange)
        cursorRounded = bool(Key.rounded, false)
        cursorGlides = bool(Key.glides, false)
        cursorStyleForced = bool(Key.forced, false)
        cursorShader = CursorShader(rawValue: d.string(forKey: Key.shader) ?? "") ?? .off
        fontWeight = TerminalFontWeight(rawValue: d.string(forKey: Key.fontWeight) ?? "") ?? .regular
        characterSpacing = dbl(Key.characterSpacing, 0, Self.characterSpacingRange)
        lineHeight = dbl(Key.lineHeight, 1, Self.lineHeightRange)
        ligatures = bool(Key.ligatures, true)
        improveContrast = bool(Key.improveContrast, false)
        minimumContrast = dbl(Key.minimumContrast, 4.5, Self.minimumContrastRange)
        selectionRounded = bool(Key.selectionCorners, false)
        paddingX = dbl(Key.paddingX, 14, Self.paddingXRange)
        paddingY = dbl(Key.paddingY, 6, Self.paddingYRange)
        dimUnfocused = bool(Key.dimUnfocused, true)
        fadedPaneOpacity = dbl(Key.fadedOpacity, 0.5, Self.fadedOpacityRange)
    }

    func save(to d: UserDefaults) {
        d.set(cursorStyle.rawValue, forKey: Key.cursorStyle)
        d.set(blinkSpeed.rawValue, forKey: Key.blink)
        d.set(cursorThickness, forKey: Key.thickness)
        d.set(cursorRounded, forKey: Key.rounded)
        d.set(cursorGlides, forKey: Key.glides)
        d.set(cursorStyleForced, forKey: Key.forced)
        d.set(cursorShader.rawValue, forKey: Key.shader)
        d.set(fontWeight.rawValue, forKey: Key.fontWeight)
        d.set(characterSpacing, forKey: Key.characterSpacing)
        d.set(lineHeight, forKey: Key.lineHeight)
        d.set(ligatures, forKey: Key.ligatures)
        d.set(improveContrast, forKey: Key.improveContrast)
        d.set(minimumContrast, forKey: Key.minimumContrast)
        d.set(selectionRounded, forKey: Key.selectionCorners)
        d.set(paddingX, forKey: Key.paddingX)
        d.set(paddingY, forKey: Key.paddingY)
        d.set(dimUnfocused, forKey: Key.dimUnfocused)
        d.set(fadedPaneOpacity, forKey: Key.fadedOpacity)
    }

    /// Whether a change from `old` needs the fonts and cell grid rebuilt (and a resize).
    func affectsGrid(comparedTo old: TerminalAppearanceSettings) -> Bool {
        fontWeight != old.fontWeight || characterSpacing != old.characterSpacing
            || lineHeight != old.lineHeight || ligatures != old.ligatures
            || paddingX != old.paddingX || paddingY != old.paddingY
    }

    // MARK: derived values

    func cursorShape(program style: String) -> CursorShape {
        CursorShape.resolve(program: style, setting: cursorStyle, forced: cursorStyleForced)
    }

    func cursorBlinks(programBlink: Bool) -> Bool {
        blinkSpeed.blinks(programBlink: programBlink, forced: cursorStyleForced)
    }

    /// Insets around the cell grid inside a pane.
    var insets: NSEdgeInsets {
        let x = CGFloat(paddingX), y = CGFloat(paddingY)
        return NSEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    /// Alpha of a pane's terminal: faded when unfocused and dimming is on.
    func paneAlpha(dimmed: Bool) -> CGFloat {
        dimmed && dimUnfocused ? CGFloat(Self.clamp(fadedPaneOpacity, Self.fadedOpacityRange)) : 1
    }

    /// Contrast ratio applied to text, or nil when contrast adjustment is off.
    var effectiveMinimumContrast: Double? {
        improveContrast && minimumContrast > 1 ? minimumContrast : nil
    }

    func selectionCornerRadius(cellHeight: CGFloat) -> CGFloat {
        selectionRounded ? min(4, cellHeight / 4) : 0
    }

    /// Cell width for a font whose "M" advances `advance` points.
    func cellWidth(advance: CGFloat) -> CGFloat {
        max(1, (advance + CGFloat(characterSpacing)).rounded())
    }

    /// Cell height (and the baseline offset from the cell top) for a font's metrics.
    func cellMetrics(ascent a: CGFloat, descent d: CGFloat, leading l: CGFloat, size: CGFloat) -> (height: CGFloat, ascent: CGFloat) {
        let natural = a + d + max(l, size * 0.1)
        let lh = CGFloat(Self.clamp(lineHeight, Self.lineHeightRange))
        let h = max(ceil(a + d), ceil(natural * lh))
        return (h, a + (h - (a + d)) / 2)
    }
}

// MARK: - cursor geometry

enum CursorGeometry {
    /// The cursor's rect inside one cell (`cell` spans the cell's full width, wide chars included).
    static func rect(shape: CursorShape, cell: CGRect, thickness: CGFloat) -> CGRect {
        let t = min(thickness, cell.width, cell.height)
        switch shape {
        case .block: return cell
        case .bar: return CGRect(x: cell.minX, y: cell.minY, width: t, height: cell.height)
        case .underline: return CGRect(x: cell.minX, y: cell.maxY - t, width: cell.width, height: t)
        }
    }

    static func cornerRadius(shape: CursorShape, rect: CGRect, rounded: Bool) -> CGFloat {
        guard rounded else { return 0 }
        switch shape {
        case .block: return min(3, rect.width / 3, rect.height / 3)
        case .bar, .underline: return min(rect.width, rect.height) / 2
        }
    }

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    static func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: lerp(a.minX, b.minX, t), y: lerp(a.minY, b.minY, t),
               width: lerp(a.width, b.width, t), height: lerp(a.height, b.height, t))
    }

    /// Cubic ease-out, clamped to 0…1.
    static func easeOut(_ p: Double) -> CGFloat {
        let x = min(max(p, 0), 1)
        return CGFloat(1 - pow(1 - x, 3))
    }
}

/// Smooth movement: the cursor glides from one cell to the next with a short ease-out.
struct CursorGlide: Equatable {
    static let duration: TimeInterval = 0.08
    var from: CGRect
    var to: CGRect
    var start: TimeInterval

    func progress(at now: TimeInterval) -> Double { min(max((now - start) / Self.duration, 0), 1) }
    func isFinished(at now: TimeInterval) -> Bool { now - start >= Self.duration }
    func rect(at now: TimeInterval) -> CGRect {
        isFinished(at: now) ? to : CursorGeometry.lerp(from, to, CursorGeometry.easeOut(progress(at: now)))
    }

    /// Re-targets a running glide from where the cursor is drawn now.
    func retargeted(to new: CGRect, at now: TimeInterval) -> CursorGlide {
        CursorGlide(from: isFinished(at: now) ? to : rect(at: now), to: new, start: now)
    }
}

/// One frame of a cursor shader effect.
struct CursorEffectFrame: Equatable {
    enum Shape: Equatable {
        /// Filled streak: the convex hull of `tail` and `head`.
        case trail(tail: CGRect, head: CGRect)
        /// Soft halo around `rect` with blur `radius`.
        case glow(rect: CGRect, radius: CGFloat)
    }
    var shape: Shape
    var alpha: CGFloat
}

/// Cheap versions of Rex's "trailblaze"/"cursorblaze": a short animation after each cursor
/// move. It only exists while running; once finished the view drops it and stops its display link.
struct CursorEffect: Equatable {
    static let trailDuration: TimeInterval = 0.15
    static let glowDuration: TimeInterval = 0.3
    static let glowRadius: CGFloat = 10

    var kind: CursorShader
    var from: CGRect
    var to: CGRect
    var start: TimeInterval

    var duration: TimeInterval { kind == .glow ? Self.glowDuration : Self.trailDuration }

    /// nil for `.off`, or when the cursor didn't move.
    static func start(_ kind: CursorShader, from: CGRect, to: CGRect, at now: TimeInterval) -> CursorEffect? {
        guard kind != .off, from != to else { return nil }
        return CursorEffect(kind: kind, from: from, to: to, start: now)
    }

    func isFinished(at now: TimeInterval) -> Bool { now - start >= duration }

    /// The frame to draw at `now`, or nil once finished (nothing left to draw).
    func frame(at now: TimeInterval) -> CursorEffectFrame? {
        guard !isFinished(at: now) else { return nil }
        let p = min(max((now - start) / duration, 0), 1)
        switch kind {
        case .off:
            return nil
        case .trail:
            // The tail catches up with the head while the streak fades out.
            let tail = CursorGeometry.lerp(from, to, CursorGeometry.easeOut(p))
            return CursorEffectFrame(shape: .trail(tail: tail, head: to), alpha: 0.45 * CGFloat(1 - p))
        case .glow:
            // One pulse: up and back down.
            let a = CGFloat(sin(Double.pi * p))
            return CursorEffectFrame(shape: .glow(rect: to, radius: Self.glowRadius * (0.5 + 0.5 * a)), alpha: 0.85 * a)
        }
    }

    /// Area the effect can touch, for invalidation.
    var bounds: CGRect {
        let pad = kind == .glow ? Self.glowRadius * 2 + 2 : 2
        return from.union(to).insetBy(dx: -pad, dy: -pad)
    }

    /// Convex hull of two rects as a path (the trail's streak).
    static func hull(_ a: CGRect, _ b: CGRect) -> CGPath {
        let pts = [a, b].flatMap { r in
            [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
             CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        }
        let hull = convexHull(pts)
        let path = CGMutablePath()
        if let first = hull.first {
            path.move(to: first)
            for p in hull.dropFirst() { path.addLine(to: p) }
            path.closeSubpath()
        }
        return path
    }

    /// Monotone chain convex hull.
    static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
        let p = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard p.count > 2 else { return p }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for pt in p {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], pt) <= 0 { lower.removeLast() }
            lower.append(pt)
        }
        for pt in p.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], pt) <= 0 { upper.removeLast() }
            upper.append(pt)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }
}

// MARK: - contrast

enum Contrast {
    struct RGB: Equatable { var r, g, b: Double }

    static func luminance(_ c: RGB) -> Double {
        func ch(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b)
    }

    /// WCAG contrast ratio, 1…21.
    static func ratio(_ a: RGB, _ b: RGB) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `fg` moved toward white or black (whichever reaches more contrast against `bg`) just far
    /// enough to reach `minimum`, or as far as it goes.
    static func adjusted(fg: RGB, bg: RGB, minimum: Double) -> RGB {
        guard ratio(fg, bg) < minimum else { return fg }
        let white = RGB(r: 1, g: 1, b: 1), black = RGB(r: 0, g: 0, b: 0)
        let target = ratio(white, bg) >= ratio(black, bg) ? white : black
        func mix(_ t: Double) -> RGB {
            RGB(r: fg.r + (target.r - fg.r) * t, g: fg.g + (target.g - fg.g) * t, b: fg.b + (target.b - fg.b) * t)
        }
        if ratio(target, bg) <= minimum { return target }
        var lo = 0.0, hi = 1.0
        for _ in 0..<20 {
            let mid = (lo + hi) / 2
            if ratio(mix(mid), bg) >= minimum { hi = mid } else { lo = mid }
        }
        return mix(hi)
    }

    static func rgb(_ c: CGColor) -> RGB? {
        guard let s = CGColorSpace(name: CGColorSpace.sRGB),
              let conv = c.converted(to: s, intent: .defaultIntent, options: nil),
              let comps = conv.components, comps.count >= 3 else { return nil }
        return RGB(r: Double(comps[0]), g: Double(comps[1]), b: Double(comps[2]))
    }

    /// `fg` adjusted against `bg` for drawing; returns `fg` unchanged when it already passes.
    static func adjusted(fg: CGColor, bg: CGColor, minimum: Double) -> CGColor {
        guard let f = rgb(fg), let b = rgb(bg) else { return fg }
        let a = adjusted(fg: f, bg: b, minimum: minimum)
        if a == f { return fg }
        return CGColor(srgbRed: a.r, green: a.g, blue: a.b, alpha: fg.alpha)
    }
}

// MARK: - ligatures

enum Ligatures {
    /// Font feature settings that turn programming ligatures off (`liga`, `calt`, `dlig`).
    /// CoreText keeps only the ones the font has (JetBrains Mono's ligatures live in `calt`).
    static let offFeatures: [[String: Any]] = ["liga", "calt", "dlig"].map {
        [kCTFontOpenTypeFeatureTag as String: $0, kCTFontOpenTypeFeatureValue as String: 0]
    }

    /// `font` with ligatures disabled, or `font` itself when they're allowed.
    static func apply(_ allowed: Bool, to font: NSFont) -> NSFont {
        guard !allowed else { return font }
        let ct = font as CTFont
        let d = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(ct),
                                                         [kCTFontFeatureSettingsAttribute: offFeatures] as CFDictionary)
        return CTFontCreateWithFontDescriptor(d, font.pointSize, nil) as NSFont
    }

    /// Value for `kCTLigatureAttributeName`: 1 = standard ligatures, 0 = only required ones.
    static func attribute(_ allowed: Bool) -> Int { allowed ? 1 : 0 }
}

// MARK: - store

/// The live settings, saved in UserDefaults. Cursor/colour changes post `TerminalPrefs.changed`;
/// font and padding changes rebuild `TerminalFonts` (which posts `TerminalFonts.changed`).
/// Observable, so the Settings pages re-render when any value changes.
@Observable
final class TerminalAppearance {
    static let shared = TerminalAppearance(defaults: .standard)

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var settings: TerminalAppearanceSettings

    init(defaults: UserDefaults) {
        self.defaults = defaults
        settings = TerminalAppearanceSettings(defaults: defaults)
    }

    func update(_ change: (inout TerminalAppearanceSettings) -> Void) {
        let old = settings
        change(&settings)
        guard settings != old else { return }
        settings.save(to: defaults)
        guard self === TerminalAppearance.shared else { return }
        if settings.affectsGrid(comparedTo: old) { TerminalFonts.shared.reload() }
        NotificationCenter.default.post(name: TerminalPrefs.changed, object: nil)
    }
}
