import XCTest
@testable import TexApp

/// Settings › Appearance: theme variants for the colour scheme, selection colours, Blend style.
final class AppearanceTests: XCTestCase {
    func testRexFollowsTheColourScheme() {
        XCTAssertEqual(TexTheme.rex.resolved(scheme: .dark, systemIsDark: false).id, "rex")
        XCTAssertEqual(TexTheme.rex.resolved(scheme: .light, systemIsDark: true).id, "rex-light")
        XCTAssertEqual(TexTheme.rex.resolved(scheme: .auto, systemIsDark: true).id, "rex")
        XCTAssertEqual(TexTheme.rex.resolved(scheme: .auto, systemIsDark: false).id, "rex-light")
    }

    func testThemesWithoutALightVariantStayDark() {
        XCTAssertEqual(TexTheme.tex.resolved(scheme: .light, systemIsDark: false).id, "tex")
        XCTAssertEqual(TexTheme.tex.resolved(scheme: .auto, systemIsDark: false).id, "tex")
    }

    func testLightVariantIsNamedButNotListed() {
        XCTAssertEqual(TexTheme.named("rex-light").id, "rex-light")
        XCTAssertTrue(TexTheme.named("rex-light").isLight)
        XCTAssertFalse(TexTheme.all.contains { $0.id == "rex-light" })
        XCTAssertEqual(TexTheme.named("nope").id, "rex")
    }

    func testThemesHaveCompleteValidColours() {
        for t in TexTheme.all + [TexTheme.rexLight] {
            XCTAssertEqual(t.ansi.count, 16, t.id)
            for hex in t.ansi + [t.termFg, t.termBg, t.termCursor, t.windowBG, t.cardBG, t.accent] {
                XCTAssertNotNil(NSColor(hex: hex), "\(t.id) \(hex)")
            }
        }
    }

    func testRexSelectionInvertsLikeRex() {
        let dark = ResolvedColors(theme: .rex, style: .classic)
        XCTAssertEqual(dark.selectionBG?.hexString, "#E6EDF3")
        XCTAssertEqual(dark.selectionFG?.hexString, "#0D1117")
        let light = ResolvedColors(theme: .rexLight, style: .classic)
        XCTAssertEqual(light.selectionBG?.hexString, "#1F2328")
        XCTAssertEqual(light.selectionFG?.hexString, "#FFFFFF")
        // Tex keeps the accent tint.
        XCTAssertNil(ResolvedColors(theme: .tex, style: .classic).selectionBG)
    }

    func testBlendTintsOnlyTheWindow() {
        let blend = ResolvedColors(theme: .rex, style: .blend)
        XCTAssertLessThan(blend.windowBG.alphaComponent, 1)
        XCTAssertEqual(blend.cardBG.alphaComponent, 1)
        XCTAssertEqual(blend.cardBorder.hexString, "#2E3135")
        XCTAssertTrue(InterfaceStyle.blend.translucentWindow)
        XCTAssertFalse(InterfaceStyle.classic.translucentWindow)
        let glass = ResolvedColors(theme: .rex, style: .glass)
        XCTAssertLessThan(glass.cardBG.alphaComponent, 1)
    }
}

private extension NSColor {
    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "?" }
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
