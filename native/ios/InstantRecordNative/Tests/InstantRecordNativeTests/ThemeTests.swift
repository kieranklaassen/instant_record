import SwiftUI
import XCTest
@testable import InstantRecordNative

final class ThemeTests: XCTestCase {
    func testTheSystemThemeLeavesTheSystemsLookAlone() {
        let theme = Theme.system

        XCTAssertNil(theme.page)
        XCTAssertNil(theme.surface)
        XCTAssertNil(theme.fill)
        XCTAssertNil(theme.hairline)
        XCTAssertEqual(.default, theme.ui)
        XCTAssertEqual(.default, theme.reading)
        XCTAssertEqual(.primary, theme.ink)
        XCTAssertEqual(.secondary, theme.muted)
        XCTAssertEqual(.white, theme.onAccent)
        XCTAssertEqual(16, theme.corner)
    }

    func testTheSystemsFacesStandUntilAThemeNamesOne() {
        XCTAssertNil(Theme.system.font(.largeTitle))
        XCTAssertNil(Theme.system.font(.body, reading: true))
        XCTAssertNil(Theme.cora.font(.headline))
    }

    /// Titles take the title face, the rest the interface's, and running
    /// text the reading face, each at its style's size, scaled with it.
    func testANamedFaceTakesEachStyleItIsFor() {
        var theme = Theme()
        theme.titleFont = "Display"
        theme.uiFont = "Interface"
        theme.readingFont = "Reading"

        XCTAssertEqual(Font.custom("Display", size: 34, relativeTo: .largeTitle), theme.font(.largeTitle))
        XCTAssertEqual(Font.custom("Display", size: 17, relativeTo: .headline), theme.font(.headline))
        XCTAssertEqual(Font.custom("Interface", size: 12, relativeTo: .caption), theme.font(.caption))
        XCTAssertEqual(Font.custom("Interface", size: 17, relativeTo: .body), theme.font(.body))
        XCTAssertEqual(Font.custom("Reading", size: 17, relativeTo: .body), theme.font(.body, reading: true))
    }

    func testAFaceIsAskedForWhateverTheStyle() {
        var theme = Theme()
        theme.titleFont = "Display"
        theme.uiFont = "Interface"

        XCTAssertEqual(Font.custom("Interface", size: 28, relativeTo: .title), theme.font(.title, face: "ui"))
        XCTAssertEqual(Font.custom("Display", size: 12, relativeTo: .caption), theme.font(.caption, face: "title"))
        XCTAssertNil(theme.font(.title, face: "reading"))
    }

    func testTitlesFallBackToTheInterfaceFaceAndReadingToTheSystem() {
        var theme = Theme()
        theme.uiFont = "Interface"

        XCTAssertEqual(Font.custom("Interface", size: 28, relativeTo: .title), theme.font(.title))
        XCTAssertNil(theme.font(.body, reading: true))
    }

    func testReadingFontAloneAppliesOnlyToReadingTextOrExplicitReadingFace() {
        var theme = Theme()
        theme.readingFont = "Reading"

        XCTAssertEqual(Font.custom("Reading", size: 17, relativeTo: .body), theme.font(.body, reading: true))
        XCTAssertEqual(Font.custom("Reading", size: 28, relativeTo: .title), theme.font(.title, face: "reading"))
        XCTAssertNil(theme.font(.headline))
        XCTAssertNil(theme.font(.caption))
    }

    func testCoraSetsItsPaperAndItsTwoFaces() {
        let theme = Theme.cora

        XCTAssertNotNil(theme.page)
        XCTAssertNotNil(theme.surface)
        XCTAssertNotNil(theme.fill)
        XCTAssertNotNil(theme.hairline)
        XCTAssertEqual(.rounded, theme.ui)
        XCTAssertEqual(.serif, theme.reading)
        XCTAssertEqual(0xFBF8F2, Theme.Cora.page.light)
        XCTAssertEqual(0x221E1B, Theme.Cora.page.dark)
    }

    /// WCAG AA for text is 4.5 to 1. Every pair the renderer and the Inbox's
    /// views put text on holds it, in the light and in the dark.
    func testCorasTextHoldsAAContrastOnEveryGroundItIsSetOn() {
        typealias C = Theme.Cora
        let pairs: [(String, Theme.Shade, Theme.Shade)] = [
            ("ink on page", C.ink, C.page), ("ink on surface", C.ink, C.surface), ("ink on fill", C.ink, C.fill),
            ("muted on page", C.muted, C.page), ("muted on surface", C.muted, C.surface), ("muted on fill", C.muted, C.fill),
            ("tint on page", C.tint, C.page), ("tint on surface", C.tint, C.surface),
            ("text on accent", C.onAccent, C.accent),
        ]
        for (name, text, ground) in pairs {
            XCTAssertGreaterThanOrEqual(contrast(text.light, ground.light), 4.5, name + " in the light")
            XCTAssertGreaterThanOrEqual(contrast(text.dark, ground.dark), 4.5, name + " in the dark")
        }
    }

    private func contrast(_ one: UInt32, _ other: UInt32) -> Double {
        let (lighter, darker) = (max(luminance(one), luminance(other)), min(luminance(one), luminance(other)))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func luminance(_ rgb: UInt32) -> Double {
        let parts = [16, 8, 0].map { shift -> Double in
            let value = Double((rgb >> UInt32(shift)) & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }

    func testEmptyAndWhitespaceCustomFontNamesFallBackCleanly() {
        var blank = Theme()
        blank.titleFont = ""
        blank.uiFont = "   "
        blank.readingFont = "\n\t"

        XCTAssertNil(blank.font(.largeTitle))
        XCTAssertNil(blank.font(.headline))
        XCTAssertNil(blank.font(.body))
        XCTAssertNil(blank.font(.body, reading: true))
        XCTAssertNil(blank.font(.title, face: "title"))
        XCTAssertNil(blank.font(.title, face: "ui"))
        XCTAssertNil(blank.font(.title, face: "reading"))

        var fallback = Theme()
        fallback.titleFont = "  "
        fallback.uiFont = "  Interface  "
        fallback.readingFont = ""

        XCTAssertEqual(Font.custom("Interface", size: 34, relativeTo: .largeTitle), fallback.font(.largeTitle))
        XCTAssertEqual(Font.custom("Interface", size: 22, relativeTo: .title2), fallback.font(.title2))
        XCTAssertEqual(Font.custom("Interface", size: 20, relativeTo: .title3), fallback.font(.title3))
        XCTAssertEqual(Font.custom("Interface", size: 17, relativeTo: .headline), fallback.font(.headline))
        XCTAssertEqual(Font.custom("Interface", size: 15, relativeTo: .subheadline), fallback.font(.subheadline, face: "title"))
        XCTAssertEqual(Font.custom("Interface", size: 16, relativeTo: .callout), fallback.font(.callout, face: "unknown"))
        XCTAssertNil(fallback.font(.body, reading: true))
        XCTAssertNil(fallback.font(.body, face: "reading"))
    }

    func testCustomFontUsesDefaultDynamicTypeSizeForEveryTextStyle() {
        var theme = Theme()
        theme.uiFont = "Interface"
        let expected: [(Font.TextStyle, CGFloat)] = [
            (.largeTitle, 34),
            (.title, 28),
            (.title2, 22),
            (.title3, 20),
            (.headline, 17),
            (.body, 17),
            (.callout, 16),
            (.subheadline, 15),
            (.footnote, 13),
            (.caption, 12),
            (.caption2, 11),
        ]
        for (style, size) in expected {
            XCTAssertEqual(Font.custom("Interface", size: size, relativeTo: style), theme.font(style))
        }
    }

    func testEnvironmentThemeDefaultsToSystemAndCanBeOverridden() {
        var env = EnvironmentValues()
        XCTAssertNil(env.theme.page)
        XCTAssertEqual(.default, env.theme.ui)
        env.theme = .cora
        XCTAssertNotNil(env.theme.page)
        XCTAssertEqual(.rounded, env.theme.ui)
    }

    func testThemeEquatableDistinguishesSystemCoraAndCustomFonts() {
        XCTAssertEqual(Theme.system, Theme())
        XCTAssertEqual(Theme.cora, Theme.cora)
        XCTAssertNotEqual(Theme.system, Theme.cora)

        var custom = Theme.system
        custom.uiFont = "Interface"
        XCTAssertNotEqual(Theme.system, custom)
        var matching = Theme.system
        matching.uiFont = "Interface"
        XCTAssertEqual(custom, matching)
    }

    func testBarSystemDesignMapsAllFontDesignsIncludingMonospaced() {
        XCTAssertEqual(Theme.barSystemDesign(for: .default), .default)
        XCTAssertEqual(Theme.barSystemDesign(for: .rounded), .rounded)
        XCTAssertEqual(Theme.barSystemDesign(for: .serif), .serif)
        XCTAssertEqual(Theme.barSystemDesign(for: .monospaced), .monospaced)
    }

    #if canImport(UIKit)
    /// The largest letters make a title in the bar as large as the bar has room for.
    @MainActor
    func testABarTitleGrowsOnceWithTheReadersLetters() throws {
        let usual = UITraitCollection(preferredContentSizeCategory: .large)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        for (style, size, most) in [(UIFont.TextStyle.largeTitle, CGFloat(34), CGFloat(48)), (.headline, 17, 23)] {
            XCTAssertEqual(size, try XCTUnwrap(Theme.barFace("Georgia-Bold", style, compatibleWith: usual)).pointSize, accuracy: 0.5)
            XCTAssertEqual(most, try XCTUnwrap(Theme.barFace("Georgia-Bold", style, compatibleWith: largest)).pointSize, accuracy: 0.5)
        }
        XCTAssertNil(Theme.barFace("NoSuchFace", .headline))
    }
    #endif
}
