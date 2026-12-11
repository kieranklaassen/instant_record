import SwiftUI
import XCTest
@testable import InstantRecordNative

@MainActor
final class ModifiersTests: XCTestCase {
    // MARK: - parse

    func testParseHandlesEmptyFlagsKeyValuesSpacesAndBlankLines() {
        XCTAssertTrue(Modified.parse("").isEmpty)
        XCTAssertTrue(Modified.parse("\n\n   \n").isEmpty)

        let parsed = Modified.parse("""
        font title2
        padding 12
        glass

        label Hello world with spaces
        color #112233
        """)
        XCTAssertEqual(parsed.map(\.name), ["font", "padding", "glass", "label", "color"])
        XCTAssertEqual(parsed.map(\.value), ["title2", "12", "", "Hello world with spaces", "#112233"])
    }

    func testParseHandlesLinesWithOnlySpacesAndSingleTokens() {
        let parsed = Modified.parse("   \n  bold\n  opacity 0.5  ")
        XCTAssertEqual(parsed.map(\.name), ["bold", "opacity"])
        XCTAssertEqual(parsed.map(\.value), ["", "0.5  "])
    }

    // MARK: - named

    func testNamedExtractsRegularAndConditionalWhenModifiersAndSurvivesMalformedLines() {
        XCTAssertEqual(Modified.named(""), [])
        XCTAssertEqual(Modified.named("font title\npadding 8\nglass"), ["font", "padding", "glass"])

        XCTAssertEqual(
            Modified.named("when liked true color red else ink\npadding 4"),
            ["when", "color", "padding"]
        )
        XCTAssertEqual(
            Modified.named("when open true zoom 1.1\nwhen active false opacity 0.5"),
            ["when", "zoom", "opacity"]
        )

        XCTAssertEqual(Modified.named("when"), ["when"])
        XCTAssertEqual(Modified.named("when open"), ["when"])
        XCTAssertEqual(Modified.named("when open true"), ["when"])
        XCTAssertEqual(Modified.named("when   \n   \nfont body"), ["when", "font"])
    }

    // MARK: - color

    func testColorResolvesThemeTokensNamedColorsHexAndRejectsUnknown() {
        let system = Theme.system
        let cora = Theme.cora

        XCTAssertEqual(Modified.color("tint", theme: system), system.tint)
        XCTAssertEqual(Modified.color("ink", theme: system), system.ink)
        XCTAssertEqual(Modified.color("primary", theme: system), system.ink)
        XCTAssertEqual(Modified.color("muted", theme: system), system.muted)
        XCTAssertEqual(Modified.color("secondary", theme: system), system.muted)
        XCTAssertEqual(Modified.color("accent", theme: system), system.accent)
        XCTAssertNil(Modified.color("surface", theme: system))
        XCTAssertNil(Modified.color("page", theme: system))
        XCTAssertNil(Modified.color("fill", theme: system))

        XCTAssertEqual(Modified.color("surface", theme: cora), cora.surface)
        XCTAssertEqual(Modified.color("page", theme: cora), cora.page)
        XCTAssertEqual(Modified.color("fill", theme: cora), cora.fill)
        XCTAssertEqual(Modified.color("tint", theme: cora), cora.tint)
        XCTAssertEqual(Modified.color("ink", theme: cora), cora.ink)
        XCTAssertEqual(Modified.color("accent", theme: cora), cora.accent)

        let named: [(String, Color)] = [
            ("red", .red), ("orange", .orange), ("yellow", .yellow), ("green", .green),
            ("mint", .mint), ("teal", .teal), ("cyan", .cyan), ("blue", .blue),
            ("indigo", .indigo), ("purple", .purple), ("pink", .pink), ("brown", .brown),
            ("gray", .gray), ("white", .white), ("black", .black), ("clear", .clear),
        ]
        for (token, expected) in named {
            XCTAssertEqual(Modified.color(token, theme: system), expected, "Mismatch for \(token)")
        }

        XCTAssertEqual(Modified.color("#123456", theme: system)?.hex, "#123456")
        XCTAssertEqual(Modified.color("#ff00aa", theme: system)?.hex, "#FF00AA")

        for unknown in ["", "hologram", "#fff", "#zzzzzz", "123456", "RED"] {
            XCTAssertNil(Modified.color(unknown, theme: system), "Expected nil for \(unknown)")
        }
    }

    // MARK: - style & font

    func testStyleAndFontResolveAllTextStylesAndRejectUnknown() {
        let styles: [(String, Font.TextStyle)] = [
            ("largeTitle", .largeTitle),
            ("title", .title),
            ("title2", .title2),
            ("title3", .title3),
            ("headline", .headline),
            ("subheadline", .subheadline),
            ("body", .body),
            ("callout", .callout),
            ("footnote", .footnote),
            ("caption", .caption),
            ("caption2", .caption2),
        ]

        for (name, expected) in styles {
            XCTAssertEqual(Modified.style(name), expected, "Style mismatch for \(name)")
            XCTAssertEqual(Modified.font(name), Font.system(expected), "Font mismatch for \(name)")
        }

        for unknown in ["", "display", "TITLE", "h1"] {
            XCTAssertNil(Modified.style(unknown), "Expected nil style for \(unknown)")
            XCTAssertNil(Modified.font(unknown), "Expected nil font for \(unknown)")
        }
    }

    // MARK: - typeSize

    func testTypeSizeResolvesAllSupportedSizesAndRejectsUnknown() {
        let sizes: [(String, DynamicTypeSize)] = [
            ("small", .small),
            ("medium", .medium),
            ("large", .large),
            ("xLarge", .xLarge),
            ("xxLarge", .xxLarge),
            ("xxxLarge", .xxxLarge),
            ("accessibility1", .accessibility1),
            ("accessibility2", .accessibility2),
            ("accessibility3", .accessibility3),
        ]

        for (name, expected) in sizes {
            XCTAssertEqual(Modified.typeSize(name), expected, "DynamicTypeSize mismatch for \(name)")
        }

        for unknown in ["", "xSmall", "accessibility4", "LARGE"] {
            XCTAssertNil(Modified.typeSize(unknown), "Expected nil typeSize for \(unknown)")
        }
    }

    // MARK: - alignment

    func testAlignmentResolvesAllDirectionsAndDefaultsToCenter() {
        XCTAssertEqual(Modified.alignment("leading"), .leading)
        XCTAssertEqual(Modified.alignment("trailing"), .trailing)
        XCTAssertEqual(Modified.alignment("top"), .top)
        XCTAssertEqual(Modified.alignment("bottom"), .bottom)
        XCTAssertEqual(Modified.alignment("topLeading"), .topLeading)
        XCTAssertEqual(Modified.alignment("topTrailing"), .topTrailing)
        XCTAssertEqual(Modified.alignment("bottomLeading"), .bottomLeading)
        XCTAssertEqual(Modified.alignment("bottomTrailing"), .bottomTrailing)
        XCTAssertEqual(Modified.alignment("center"), .center)
        XCTAssertEqual(Modified.alignment(""), .center)
        XCTAssertEqual(Modified.alignment("unknown"), .center)
    }

    // MARK: - detents

    func testDetentsParsesPresetsFractionsHeightsAndIgnoresInvalidTokens() {
        XCTAssertEqual(Modified.detents(""), [])
        XCTAssertEqual(Modified.detents("   "), [])
        XCTAssertEqual(Modified.detents("medium"), [.medium])
        XCTAssertEqual(Modified.detents("large"), [.large])
        XCTAssertEqual(Modified.detents("medium large"), [.medium, .large])
        XCTAssertEqual(Modified.detents("0.35"), [.fraction(0.35)])
        XCTAssertEqual(Modified.detents("1"), [.fraction(1)])
        XCTAssertEqual(Modified.detents("1.5"), [.height(1.5)])
        XCTAssertEqual(Modified.detents("280"), [.height(280)])
        XCTAssertEqual(Modified.detents("0 -0.5 -100 nan inf -inf unknown small"), [])
        XCTAssertEqual(
            Modified.detents("medium bad 0 -5 nan inf 0.4 300 large"),
            [.medium, .fraction(0.4), .height(300), .large]
        )
    }

    // MARK: - corners

    func testCornersParsesFourClockwiseRadiiClampsNegativeAndRejectsInvalidForms() {
        XCTAssertEqual(
            Modified.corners("10 20 30 40"),
            RectangleCornerRadii(topLeading: 10, bottomLeading: 40, bottomTrailing: 30, topTrailing: 20)
        )
        XCTAssertEqual(
            Modified.corners("-4 8 0 12.5"),
            RectangleCornerRadii(topLeading: 0, bottomLeading: 12.5, bottomTrailing: 0, topTrailing: 8)
        )

        for nonFour in ["", "12", "-5", "10 20", "10 20 30", "10 20 30 40 50", "10 nan 30 40", "10 inf 30 40", "10 -inf 30 40", "10 bad 30 40"] {
            XCTAssertNil(Modified.corners(nonFour), "Expected nil corners for \(nonFour)")
        }
    }

    // MARK: - maskShape

    func testMaskShapeParsesCapsuleCircleRoundedAndRejectsInvalidValues() {
        XCTAssertEqual(Modified.maskShape("capsule"), .capsule)
        XCTAssertEqual(Modified.maskShape("circle"), .circle)
        XCTAssertEqual(Modified.maskShape("rounded"), .rounded(12))
        XCTAssertEqual(Modified.maskShape("rounded 16"), .rounded(16))
        XCTAssertEqual(Modified.maskShape("rounded 0"), .rounded(0))
        XCTAssertEqual(Modified.maskShape("rounded -5"), .rounded(0))
        XCTAssertEqual(Modified.maskShape("rounded 8.5"), .rounded(8.5))

        for bad in ["", "   ", "star", "capsule 12", "circle 12", "rounded bad", "rounded nan", "rounded inf", "rounded -inf", "rounded 12 16"] {
            XCTAssertNil(Modified.maskShape(bad), "Expected nil maskShape for \(bad)")
        }
    }

    // MARK: - Rendering edge cases

    func testModifiedBodyAppliesDetentsUnevenCornersMonospacedTextAndMasksSafely() {
        let cases = [
            "detents medium large",
            "detents 0.4 300",
            "detents invalid 0 -1 nan",
            "corner",
            "corner 8",
            "corner 16 16 0 0",
            "corner -4 8 0 12",
            "monospaced",
            "monospaced-text",
            "monospaced-text true",
            "monospaced-text false",
            "mask capsule",
            "mask circle",
            "mask rounded",
            "mask rounded 10",
            "mask rounded -4",
            "mask unknown",
        ]

        for raw in cases {
            let view = Text("012345")
                .frame(width: 120, height: 48)
                .background(Color.blue)
                .modifier(Modified(list: Modified.parse(raw), act: { _ in }))
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Expected view to render for '\(raw)'")
        }

        func pixels(for style: String) -> Data? {
            let box = Color.blue
                .frame(width: 64, height: 64)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
            return ImageRenderer(content: box).cgImage?.dataProvider?.data as Data?
        }

        let plain = pixels(for: "")
        XCTAssertNotNil(plain)
        XCTAssertEqual(plain, pixels(for: "mask unknown"))
        XCTAssertNotEqual(plain, pixels(for: "mask circle"))
        XCTAssertNotEqual(plain, pixels(for: "corner 24 0 0 0"))

        func textPixels(for style: String) -> Data? {
            let sample = Text("iiiWWW")
                .font(.body)
                .frame(width: 140, height: 32, alignment: .leading)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
            return ImageRenderer(content: sample).cgImage?.dataProvider?.data as Data?
        }

        let proportional = textPixels(for: "")
        let monospacedOn = textPixels(for: "monospaced-text")
        XCTAssertNotNil(proportional)
        XCTAssertNotNil(monospacedOn)
        XCTAssertNotEqual(proportional, monospacedOn)
        XCTAssertEqual(monospacedOn, textPixels(for: "monospaced-text true"))
        XCTAssertEqual(proportional, textPixels(for: "monospaced-text false"))
    }

    func testModifiedBodyAppliesValidAndEdgeCaseModifiersWithoutCrashing() {
        let styles = Modified.parse("""
        face title
        font headline
        weight semibold
        design rounded
        bold true
        italic false
        underline false
        strike false
        lines 2
        align leading
        tracking nan
        case upper
        monospaced
        selectable
        scale -5
        line-spacing -4
        font-width condensed
        type-size xxLarge
        padding 8
        width -10
        height nan
        max-width inf
        ratio -1
        offset-x nan
        offset-y inf
        color tint
        background #112233
        corner -5
        border unknown
        shadow -2
        opacity 5
        blur -3
        clip capsule
        saturation nan
        contrast inf
        brightness 0
        grayscale 0.5
        hue 45
        blend multiply
        gradient red blue unknown
        rotate nan
        zoom inf
        disabled false
        hidden false
        label Accessible
        hint Tap it
        value One
        heading
        id test-id
        size small
        rendering hierarchical
        number
        scheme dark
        help Tooltip
        unknown-future-modifier whatever
        """)

        let view = Text("Hello")
            .modifier(Modified(list: styles, act: { _ in }))
            .environment(\.theme, .cora)
            .frame(width: 200, height: 80)

        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.cgImage)
    }
}
