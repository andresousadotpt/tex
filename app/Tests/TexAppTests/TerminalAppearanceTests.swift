import AppKit
import XCTest
@testable import TexApp

/// Terminal appearance settings: cursor (style, blink, thickness, glide, shaders), typography,
/// contrast, padding, dimming and selection corners.
final class TerminalAppearanceTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "TerminalAppearanceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: defaults, migration, persistence

    func testDefaults() {
        let s = TerminalAppearanceSettings(defaults: defaults)
        XCTAssertEqual(s, TerminalAppearanceSettings())
        XCTAssertEqual(s.cursorStyle, .block)
        XCTAssertEqual(s.blinkSpeed, .normal)
        XCTAssertEqual(s.cursorThickness, 1)
        XCTAssertFalse(s.cursorRounded)
        XCTAssertFalse(s.cursorGlides)
        XCTAssertFalse(s.cursorStyleForced)
        XCTAssertEqual(s.cursorShader, .off)
        XCTAssertEqual(s.fontWeight, .regular)
        XCTAssertEqual(s.characterSpacing, 0)
        XCTAssertEqual(s.lineHeight, 1)
        XCTAssertTrue(s.ligatures)
        XCTAssertFalse(s.improveContrast)
        XCTAssertFalse(s.selectionRounded)
        XCTAssertTrue(s.dimUnfocused)
        XCTAssertEqual(s.fadedPaneOpacity, 0.5)
    }

    func testLegacyBlinkOffMigratesToOff() {
        defaults.set(false, forKey: "cursorBlink")
        XCTAssertEqual(TerminalAppearanceSettings(defaults: defaults).blinkSpeed, .off)
    }

    func testLegacyBlinkOnMigratesToNormal() {
        defaults.set(true, forKey: "cursorBlink")
        XCTAssertEqual(TerminalAppearanceSettings(defaults: defaults).blinkSpeed, .normal)
    }

    func testNewBlinkKeyWinsOverLegacy() {
        defaults.set(false, forKey: "cursorBlink")
        defaults.set("fast", forKey: "terminalCursorBlinkInterval")
        XCTAssertEqual(TerminalAppearanceSettings(defaults: defaults).blinkSpeed, .fast)
    }

    func testRoundTripAndRexKeys() {
        var s = TerminalAppearanceSettings()
        s.cursorStyle = .underline
        s.blinkSpeed = .slow
        s.cursorThickness = 2.5
        s.cursorRounded = true
        s.cursorGlides = true
        s.cursorStyleForced = true
        s.cursorShader = .glow
        s.fontWeight = .medium
        s.characterSpacing = 1.5
        s.lineHeight = 1.2
        s.ligatures = false
        s.improveContrast = true
        s.minimumContrast = 3
        s.selectionRounded = true
        s.paddingX = 20
        s.paddingY = 10
        s.dimUnfocused = false
        s.fadedPaneOpacity = 0.7
        s.save(to: defaults)
        XCTAssertEqual(TerminalAppearanceSettings(defaults: defaults), s)
        XCTAssertEqual(defaults.string(forKey: "terminalCursorStyle"), "underline")
        XCTAssertEqual(defaults.string(forKey: "terminal.cursor.shader"), "glow")
        XCTAssertEqual(defaults.object(forKey: "isTerminalCursorStyleForced") as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: "terminalCursorGlides") as? Bool, true)
        XCTAssertEqual(defaults.double(forKey: "fadedPaneOpacity"), 0.7)
    }

    func testOutOfRangeValuesAreClamped() {
        defaults.set(99.0, forKey: "terminalCursorThickness")
        defaults.set(0.1, forKey: "terminalLineHeight")
        defaults.set(-50.0, forKey: "terminalPaddingX")
        defaults.set(0.0, forKey: "fadedPaneOpacity")
        defaults.set("sparkles", forKey: "terminal.cursor.shader")
        let s = TerminalAppearanceSettings(defaults: defaults)
        XCTAssertEqual(s.cursorThickness, 4)
        XCTAssertEqual(s.lineHeight, 0.8)
        XCTAssertEqual(s.paddingX, 0)
        XCTAssertEqual(s.fadedPaneOpacity, 0.2)
        XCTAssertEqual(s.cursorShader, .off)
    }

    func testStoreSavesOnlyOnChange() {
        let store = TerminalAppearance(defaults: defaults)
        store.update { _ in }
        XCTAssertNil(defaults.object(forKey: "terminalCursorStyle"))
        store.update { $0.cursorStyle = .bar }
        XCTAssertEqual(store.settings.cursorStyle, .bar)
        XCTAssertEqual(TerminalAppearance(defaults: defaults).settings.cursorStyle, .bar)
    }

    // MARK: force style

    func testProgramShapeWinsWhenNotForced() {
        XCTAssertEqual(CursorShape.resolve(program: "bar", setting: .block, forced: false), .bar)
        XCTAssertEqual(CursorShape.resolve(program: "underline", setting: .bar, forced: false), .underline)
    }

    func testDefaultBlockMeansNoRequest() {
        // libghostty reports "block" when no program asked (or after DECSCUSR 0).
        XCTAssertEqual(CursorShape.resolve(program: "block", setting: .bar, forced: false), .bar)
        XCTAssertEqual(CursorShape.resolve(program: "block_hollow", setting: .underline, forced: false), .underline)
        XCTAssertEqual(CursorShape.resolve(program: "", setting: .bar, forced: false), .bar)
    }

    func testForcedSettingAlwaysWins() {
        for p in ["bar", "underline", "block", "block_hollow"] {
            for setting in CursorShape.allCases {
                XCTAssertEqual(CursorShape.resolve(program: p, setting: setting, forced: true), setting)
            }
        }
        var s = TerminalAppearanceSettings()
        s.cursorStyle = .underline
        XCTAssertEqual(s.cursorShape(program: "bar"), .bar)
        s.cursorStyleForced = true
        XCTAssertEqual(s.cursorShape(program: "bar"), .underline)
    }

    // MARK: blink

    func testBlinkIntervals() {
        XCTAssertNil(CursorBlinkSpeed.off.interval)
        let slow = CursorBlinkSpeed.slow.interval!, normal = CursorBlinkSpeed.normal.interval!
        let fast = CursorBlinkSpeed.fast.interval!
        XCTAssertGreaterThan(slow, normal)
        XCTAssertGreaterThan(normal, fast)
        XCTAssertEqual(normal, 0.6, accuracy: 0.001)
    }

    func testBlinkDecision() {
        XCTAssertFalse(CursorBlinkSpeed.off.blinks(programBlink: true, forced: false))
        XCTAssertFalse(CursorBlinkSpeed.off.blinks(programBlink: true, forced: true))
        XCTAssertTrue(CursorBlinkSpeed.normal.blinks(programBlink: true, forced: false))
        XCTAssertFalse(CursorBlinkSpeed.normal.blinks(programBlink: false, forced: false)) // program asked for steady
        XCTAssertTrue(CursorBlinkSpeed.normal.blinks(programBlink: false, forced: true))
    }

    // MARK: geometry

    func testCursorRectPerStyle() {
        let cell = CGRect(x: 16, y: 40, width: 8, height: 18)
        XCTAssertEqual(CursorGeometry.rect(shape: .block, cell: cell, thickness: 2), cell)
        XCTAssertEqual(CursorGeometry.rect(shape: .bar, cell: cell, thickness: 2), CGRect(x: 16, y: 40, width: 2, height: 18))
        XCTAssertEqual(CursorGeometry.rect(shape: .underline, cell: cell, thickness: 2), CGRect(x: 16, y: 56, width: 8, height: 2))
        XCTAssertEqual(CursorGeometry.rect(shape: .underline, cell: cell, thickness: 3.5), CGRect(x: 16, y: 54.5, width: 8, height: 3.5))
    }

    func testCursorRectWideCellAndTinyCell() {
        let wide = CGRect(x: 0, y: 0, width: 16, height: 20)
        XCTAssertEqual(CursorGeometry.rect(shape: .underline, cell: wide, thickness: 1).width, 16)
        // Thickness never exceeds the cell.
        let tiny = CGRect(x: 0, y: 0, width: 3, height: 2)
        XCTAssertEqual(CursorGeometry.rect(shape: .bar, cell: tiny, thickness: 4).width, 2)
    }

    func testThicknessSnapsToHalfSteps() {
        var s = TerminalAppearanceSettings()
        s.cursorThickness = 1.3; XCTAssertEqual(s.thickness, 1.5)
        s.cursorThickness = 0.2; XCTAssertEqual(s.thickness, 1)
        s.cursorThickness = 9; XCTAssertEqual(s.thickness, 4)
    }

    func testCornerRadius() {
        let bar = CGRect(x: 0, y: 0, width: 2, height: 18)
        XCTAssertEqual(CursorGeometry.cornerRadius(shape: .bar, rect: bar, rounded: false), 0)
        XCTAssertEqual(CursorGeometry.cornerRadius(shape: .bar, rect: bar, rounded: true), 1)
        let block = CGRect(x: 0, y: 0, width: 8, height: 18)
        XCTAssertEqual(CursorGeometry.cornerRadius(shape: .block, rect: block, rounded: true), 8.0 / 3, accuracy: 0.001)
    }

    // MARK: smooth movement

    func testGlideInterpolation() {
        let a = CGRect(x: 0, y: 0, width: 8, height: 18), b = CGRect(x: 80, y: 36, width: 8, height: 18)
        let g = CursorGlide(from: a, to: b, start: 10)
        XCTAssertEqual(g.rect(at: 10), a)
        XCTAssertEqual(g.rect(at: 9), a)
        let mid = g.rect(at: 10 + CursorGlide.duration / 2)
        XCTAssertGreaterThan(mid.minX, 40) // ease-out: past halfway at half time
        XCTAssertLessThan(mid.minX, 80)
        XCTAssertEqual(g.rect(at: 10 + CursorGlide.duration), b)
        XCTAssertEqual(g.rect(at: 11), b)
        XCTAssertFalse(g.isFinished(at: 10.04))
        XCTAssertTrue(g.isFinished(at: 10 + CursorGlide.duration))
        XCTAssertEqual(CursorGlide.duration, 0.08, accuracy: 0.001)
    }

    func testGlideRetargetStartsFromCurrentPosition() {
        let a = CGRect(x: 0, y: 0, width: 8, height: 18), b = CGRect(x: 80, y: 0, width: 8, height: 18)
        let c = CGRect(x: 160, y: 0, width: 8, height: 18)
        let g = CursorGlide(from: a, to: b, start: 0)
        let r = g.retargeted(to: c, at: 0.04)
        XCTAssertEqual(r.from, g.rect(at: 0.04))
        XCTAssertEqual(r.to, c)
        XCTAssertEqual(g.retargeted(to: c, at: 1).from, b)
    }

    func testEaseOut() {
        XCTAssertEqual(CursorGeometry.easeOut(0), 0)
        XCTAssertEqual(CursorGeometry.easeOut(1), 1)
        XCTAssertEqual(CursorGeometry.easeOut(2), 1)
        XCTAssertEqual(CursorGeometry.easeOut(0.5), 0.875, accuracy: 0.0001)
    }

    // MARK: shaders

    func testShaderOffOrNoMoveStartsNothing() {
        let a = CGRect(x: 0, y: 0, width: 8, height: 18)
        XCTAssertNil(CursorEffect.start(.off, from: a, to: a.offsetBy(dx: 8, dy: 0), at: 0))
        XCTAssertNil(CursorEffect.start(.trail, from: a, to: a, at: 0))
    }

    func testTrailFadesAndEnds() throws {
        let a = CGRect(x: 0, y: 0, width: 8, height: 18), b = CGRect(x: 80, y: 0, width: 8, height: 18)
        let e = try XCTUnwrap(CursorEffect.start(.trail, from: a, to: b, at: 5))
        XCTAssertEqual(e.duration, 0.15, accuracy: 0.001)
        let f0 = try XCTUnwrap(e.frame(at: 5))
        let f1 = try XCTUnwrap(e.frame(at: 5.1))
        XCTAssertGreaterThan(f0.alpha, f1.alpha)
        guard case let .trail(tail0, head0) = f0.shape, case let .trail(tail1, _) = f1.shape else { return XCTFail() }
        XCTAssertEqual(tail0, a)
        XCTAssertEqual(head0, b)
        XCTAssertGreaterThan(tail1.minX, tail0.minX)
        XCTAssertNil(e.frame(at: 5.15))
        XCTAssertTrue(e.isFinished(at: 5.15))
        XCTAssertTrue(e.bounds.contains(a) && e.bounds.contains(b))
    }

    func testGlowPulsesOnceAndEnds() throws {
        let a = CGRect(x: 0, y: 0, width: 8, height: 18)
        let e = try XCTUnwrap(CursorEffect.start(.glow, from: a, to: a.offsetBy(dx: 8, dy: 0), at: 0))
        let start = try XCTUnwrap(e.frame(at: 0)).alpha
        let peak = try XCTUnwrap(e.frame(at: CursorEffect.glowDuration / 2)).alpha
        let late = try XCTUnwrap(e.frame(at: CursorEffect.glowDuration * 0.9)).alpha
        XCTAssertEqual(start, 0, accuracy: 0.001)
        XCTAssertGreaterThan(peak, late)
        XCTAssertNil(e.frame(at: CursorEffect.glowDuration))
        // The invalidation area covers the halo.
        XCTAssertLessThanOrEqual(e.bounds.minX, -CursorEffect.glowRadius)
    }

    func testTrailHull() {
        let a = CGRect(x: 0, y: 0, width: 2, height: 2), b = CGRect(x: 10, y: 10, width: 2, height: 2)
        let path = CursorEffect.hull(a, b)
        XCTAssertTrue(path.contains(CGPoint(x: 6, y: 6)))
        XCTAssertFalse(path.contains(CGPoint(x: 11, y: 1)))
        XCTAssertEqual(path.boundingBox, a.union(b))
    }

    // MARK: typography

    func testCharacterSpacingWidensCells() {
        var s = TerminalAppearanceSettings()
        XCTAssertEqual(s.cellWidth(advance: 7.8), 8)
        s.characterSpacing = 2
        XCTAssertEqual(s.cellWidth(advance: 7.8), 10)
        s.characterSpacing = -1
        XCTAssertEqual(s.cellWidth(advance: 7.8), 7)
        XCTAssertEqual(s.cellWidth(advance: 0.4), 1)
    }

    func testLineHeightScalesCellsAndCentresBaseline() {
        var s = TerminalAppearanceSettings()
        let base = s.cellMetrics(ascent: 12, descent: 3, leading: 0, size: 13)
        XCTAssertEqual(base.height, ceil(15 + 1.3))
        s.lineHeight = 1.5
        let tall = s.cellMetrics(ascent: 12, descent: 3, leading: 0, size: 13)
        XCTAssertEqual(tall.height, ceil(16.3 * 1.5))
        XCTAssertEqual(tall.ascent, 12 + (tall.height - 15) / 2)
        s.lineHeight = 0.8
        XCTAssertGreaterThanOrEqual(s.cellMetrics(ascent: 12, descent: 3, leading: 0, size: 13).height, 15)
    }

    func testFontWeights() {
        XCTAssertEqual(TerminalFontWeight.regular.managerWeight, 5)
        XCTAssertLessThan(TerminalFontWeight.light.managerWeight, TerminalFontWeight.regular.managerWeight)
        XCTAssertGreaterThan(TerminalFontWeight.bold.boldManagerWeight, TerminalFontWeight.bold.managerWeight)
        XCTAssertEqual(TerminalFontWeight.regular.boldManagerWeight, 9)
    }

    func testLigatures() {
        XCTAssertEqual(Ligatures.attribute(true), 1)
        XCTAssertEqual(Ligatures.attribute(false), 0)
        let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        XCTAssertTrue(Ligatures.apply(true, to: font) === font)
        let off = Ligatures.apply(false, to: font)
        XCTAssertEqual(off.pointSize, 13)
        XCTAssertEqual(off.familyName, font.familyName)
        XCTAssertEqual(Ligatures.offFeatures.compactMap { $0[kCTFontOpenTypeFeatureTag as String] as? String },
                       ["liga", "calt", "dlig"])
        XCTAssertTrue(Ligatures.offFeatures.allSatisfy { $0[kCTFontOpenTypeFeatureValue as String] as? Int == 0 })
        // Fonts with programming ligatures keep the "off" setting (CoreText drops features a font lacks).
        if let jb = NSFont(name: "JetBrainsMono-Regular", size: 13) {
            XCTAssertNotNil(CTFontCopyAttribute(Ligatures.apply(false, to: jb) as CTFont, kCTFontFeatureSettingsAttribute))
        }
    }

    func testGridAffectingChanges() {
        let a = TerminalAppearanceSettings()
        var b = a; b.cursorStyle = .bar
        XCTAssertFalse(b.affectsGrid(comparedTo: a))
        b = a; b.lineHeight = 1.2
        XCTAssertTrue(b.affectsGrid(comparedTo: a))
        b = a; b.paddingY = 2
        XCTAssertTrue(b.affectsGrid(comparedTo: a))
        b = a; b.ligatures = false
        XCTAssertTrue(b.affectsGrid(comparedTo: a))
    }

    // MARK: contrast

    func testContrastRatio() {
        let w = Contrast.RGB(r: 1, g: 1, b: 1), k = Contrast.RGB(r: 0, g: 0, b: 0)
        XCTAssertEqual(Contrast.ratio(w, k), 21, accuracy: 0.01)
        XCTAssertEqual(Contrast.ratio(w, w), 1, accuracy: 0.0001)
    }

    func testContrastAdjustment() {
        let bg = Contrast.RGB(r: 0.05, g: 0.05, b: 0.06)
        let dim = Contrast.RGB(r: 0.2, g: 0.2, b: 0.22)
        let fixed = Contrast.adjusted(fg: dim, bg: bg, minimum: 4.5)
        XCTAssertGreaterThanOrEqual(Contrast.ratio(fixed, bg), 4.5)
        XCTAssertLessThan(Contrast.ratio(fixed, bg), 4.7) // only as far as needed
        XCTAssertGreaterThan(fixed.r, dim.r) // lighter on a dark background
        // Already readable: unchanged.
        let bright = Contrast.RGB(r: 0.9, g: 0.9, b: 0.9)
        XCTAssertEqual(Contrast.adjusted(fg: bright, bg: bg, minimum: 4.5), bright)
        // Light background: darkens.
        let light = Contrast.RGB(r: 0.95, g: 0.95, b: 0.95)
        XCTAssertLessThan(Contrast.adjusted(fg: Contrast.RGB(r: 0.8, g: 0.8, b: 0.8), bg: light, minimum: 4.5).r, 0.8)
    }

    func testEffectiveMinimumContrast() {
        var s = TerminalAppearanceSettings()
        XCTAssertNil(s.effectiveMinimumContrast)
        s.improveContrast = true
        XCTAssertEqual(s.effectiveMinimumContrast, 4.5)
        s.minimumContrast = 1
        XCTAssertNil(s.effectiveMinimumContrast)
    }

    func testCGColorContrast() {
        let bg = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let fg = CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 0.5)
        let out = Contrast.adjusted(fg: fg, bg: bg, minimum: 7)
        XCTAssertEqual(out.alpha, 0.5)
        XCTAssertGreaterThanOrEqual(Contrast.ratio(Contrast.rgb(out)!, Contrast.rgb(bg)!), 6.99)
    }

    // MARK: layout, panes, selection

    func testPaddingInsets() {
        var s = TerminalAppearanceSettings()
        s.paddingX = 20; s.paddingY = 3
        let i = s.insets
        XCTAssertEqual(i.left, 20); XCTAssertEqual(i.right, 20)
        XCTAssertEqual(i.top, 3); XCTAssertEqual(i.bottom, 3)
        // The defaults keep the old grid size (left 16 + right 12, top 4 + bottom 8).
        let d = TerminalAppearanceSettings().insets
        XCTAssertEqual(d.left + d.right, 28)
        XCTAssertEqual(d.top + d.bottom, 12)
    }

    func testPaneDimming() {
        var s = TerminalAppearanceSettings()
        XCTAssertEqual(s.paneAlpha(dimmed: false), 1)
        XCTAssertEqual(s.paneAlpha(dimmed: true), 0.5)
        s.fadedPaneOpacity = 0.8
        XCTAssertEqual(s.paneAlpha(dimmed: true), 0.8, accuracy: 0.0001)
        s.dimUnfocused = false
        XCTAssertEqual(s.paneAlpha(dimmed: true), 1)
    }

    func testSelectionCorners() {
        var s = TerminalAppearanceSettings()
        XCTAssertEqual(s.selectionCornerRadius(cellHeight: 18), 0)
        s.selectionRounded = true
        XCTAssertEqual(s.selectionCornerRadius(cellHeight: 18), 4)
        XCTAssertEqual(s.selectionCornerRadius(cellHeight: 8), 2)
    }
}
