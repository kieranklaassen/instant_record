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

    func testParsePreservesLeadingAndSpaceOnlyValues() {
        let parsed = Modified.parse("label   hello\nsep  \nsep \n  font   headline\n  bold  ")
        XCTAssertEqual(parsed.map(\.name), ["label", "sep", "sep", "font", "bold"])
        XCTAssertEqual(parsed.map(\.value), ["  hello", " ", "", "  headline", " "])

        let locals = LocalState()
        locals.declare("prefix   spaced\nblank  ")
        XCTAssertEqual(locals.box("prefix").value, "  spaced")
        XCTAssertEqual(locals.box("blank").value, " ")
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

        for bad in ["", "   ", "star", "rectangle", "capsule 12", "circle 12", "rounded bad", "rounded nan", "rounded inf", "rounded -inf", "rounded 12 16"] {
            XCTAssertNil(Modified.maskShape(bad), "Expected nil maskShape for \(bad)")
        }
    }

    // MARK: - containerShape

    func testContainerShapeParsesAllInsettableShapesAndRejectsInvalidValues() {
        XCTAssertEqual(Modified.containerShape("capsule"), .capsule)
        XCTAssertEqual(Modified.containerShape(" capsule "), .capsule)
        XCTAssertEqual(Modified.containerShape("circle"), .circle)
        XCTAssertEqual(Modified.containerShape(" circle "), .circle)
        XCTAssertEqual(Modified.containerShape("rectangle"), .rectangle)
        XCTAssertEqual(Modified.containerShape(" rectangle "), .rectangle)
        XCTAssertEqual(Modified.containerShape("rounded"), .rounded(12))
        XCTAssertEqual(Modified.containerShape(" rounded "), .rounded(12))
        XCTAssertEqual(Modified.containerShape("rounded 16"), .rounded(16))
        XCTAssertEqual(Modified.containerShape(" rounded  16 "), .rounded(16))
        XCTAssertEqual(Modified.containerShape("rounded 0"), .rounded(0))
        XCTAssertEqual(Modified.containerShape("rounded -5"), .rounded(0))
        XCTAssertEqual(Modified.containerShape("rounded 8.5"), .rounded(8.5))

        for bad in ["", "   ", "star", "capsule 12", "circle 12", "rectangle 8", "rounded bad", "rounded nan", "rounded inf", "rounded -inf", "rounded 12 16"] {
            XCTAssertNil(Modified.containerShape(bad), "Expected nil containerShape for \(bad)")
        }
    }

    // MARK: - borderSpec

    func testBorderSpecParsesRoundedAndRectangularBordersWithOptionalWidth() {
        let theme = Theme.system

        XCTAssertEqual(Modified.borderSpec("", theme: theme), Modified.BorderSpec(color: nil, width: 1, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("   ", theme: theme), Modified.BorderSpec(color: nil, width: 1, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("red", theme: theme), Modified.BorderSpec(color: .red, width: 1, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("tint 2", theme: theme), Modified.BorderSpec(color: theme.tint, width: 2, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("red 2.5", theme: theme), Modified.BorderSpec(color: .red, width: 2.5, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("red 0", theme: theme), Modified.BorderSpec(color: .red, width: 0, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("red -3", theme: theme), Modified.BorderSpec(color: .red, width: 0, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("red nan", theme: theme), Modified.BorderSpec(color: .red, width: 1, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("red inf", theme: theme), Modified.BorderSpec(color: .red, width: 1, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("red wide", theme: theme), Modified.BorderSpec(color: .red, width: 1, rectangular: false))
        XCTAssertEqual(Modified.borderSpec("unknown", theme: theme), Modified.BorderSpec(color: nil, width: 1, rectangular: false))

        XCTAssertEqual(Modified.borderSpec("rectangle", theme: theme), Modified.BorderSpec(color: nil, width: 1, rectangular: true))
        XCTAssertEqual(Modified.borderSpec("rectangle 2", theme: theme), Modified.BorderSpec(color: nil, width: 1, rectangular: true))
        XCTAssertEqual(Modified.borderSpec("rectangle red", theme: theme), Modified.BorderSpec(color: .red, width: 1, rectangular: true))
        XCTAssertEqual(Modified.borderSpec("rectangle red 3", theme: theme), Modified.BorderSpec(color: .red, width: 3, rectangular: true))
        XCTAssertEqual(Modified.borderSpec("rectangle #112233 1.5", theme: theme).color?.hex, "#112233")
        XCTAssertEqual(Modified.borderSpec("rectangle #112233 1.5", theme: theme).width, 1.5)
        XCTAssertTrue(Modified.borderSpec("rectangle #112233 1.5", theme: theme).rectangular)
        XCTAssertEqual(Modified.borderSpec("rectangle red -2", theme: theme), Modified.BorderSpec(color: .red, width: 0, rectangular: true))
        XCTAssertEqual(Modified.borderSpec("rectangle red 2 extra", theme: theme), Modified.BorderSpec(color: .red, width: 1, rectangular: true))
    }

    // MARK: - lineHeight

    func testLineHeightParsesPresetsAndParameterizedFormsAndRejectsInvalidValues() {
        XCTAssertEqual(Modified.lineHeight("normal"), .normal)
        XCTAssertEqual(Modified.lineHeight(" normal "), .normal)
        XCTAssertEqual(Modified.lineHeight("tight"), .tight)
        XCTAssertEqual(Modified.lineHeight(" tight "), .tight)
        XCTAssertEqual(Modified.lineHeight("loose"), .loose)
        XCTAssertEqual(Modified.lineHeight(" loose "), .loose)
        XCTAssertEqual(Modified.lineHeight("variable"), .variable)
        XCTAssertEqual(Modified.lineHeight(" variable "), .variable)
        XCTAssertEqual(Modified.lineHeight("multiple 1.4"), .multiple(1.4))
        XCTAssertEqual(Modified.lineHeight(" multiple  1.4 "), .multiple(1.4))
        XCTAssertEqual(Modified.lineHeight("exact 24"), .exact(24))
        XCTAssertEqual(Modified.lineHeight("leading 4"), .leading(4))
        XCTAssertEqual(Modified.lineHeight("leading 0"), .leading(0))

        for bad in ["", "   ", "wide", "normal 2", "multiple 0", "multiple -1", "multiple nan", "multiple inf", "exact 0", "exact -4", "leading -1", "exact 12 14"] {
            XCTAssertNil(Modified.lineHeight(bad), "Expected nil lineHeight for \(bad)")
        }
    }

    // MARK: - dialogIconSymbol

    func testDialogIconSymbolResolvesSemanticIconsRawSymbolsAndBlank() {
        XCTAssertEqual(Modified.dialogIconSymbol("archive"), "archivebox")
        XCTAssertEqual(Modified.dialogIconSymbol("trash"), "trash")
        XCTAssertEqual(Modified.dialogIconSymbol("  exclamationmark.triangle  "), "exclamationmark.triangle")
        XCTAssertNil(Modified.dialogIconSymbol(""))
        XCTAssertNil(Modified.dialogIconSymbol("   \n\t "))
    }

    // MARK: - actionName, inputLabels & navigationDocumentURL

    func testActionNameTrimsWhitespaceAndRejectsBlank() {
        XCTAssertEqual(Modified.actionName("rename"), "rename")
        XCTAssertEqual(Modified.actionName("  appeared  "), "appeared")
        XCTAssertEqual(Modified.actionName("local:toggle renaming"), "local:toggle renaming")
        XCTAssertNil(Modified.actionName(""))
        XCTAssertNil(Modified.actionName("   \n\t "))
    }

    func testInputLabelsParsesCommaSeparatedValuesAndDropsEmptyItems() {
        XCTAssertEqual(Modified.inputLabels("Save"), ["Save"])
        XCTAssertEqual(Modified.inputLabels("Save, Keep, Done"), ["Save", "Keep", "Done"])
        XCTAssertEqual(Modified.inputLabels("  Save Changes , , Store Draft , "), ["Save Changes", "Store Draft"])
        XCTAssertEqual(Modified.inputLabels(""), [])
        XCTAssertEqual(Modified.inputLabels("   "), [])
        XCTAssertEqual(Modified.inputLabels(", , ,"), [])
    }

    func testNavigationDocumentURLAcceptsWebURLsAndRejectsInvalidOrNonWebInputs() {
        XCTAssertEqual(Modified.navigationDocumentURL("https://example.com/notes/1")?.absoluteString, "https://example.com/notes/1")
        XCTAssertEqual(Modified.navigationDocumentURL("  HTTP://example.com/doc?v=2\n")?.absoluteString, "HTTP://example.com/doc?v=2")

        for bad in ["", "   ", "/relative/path", "https://", "http:", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/a", "data:text/plain,hi", "not a url"] {
            XCTAssertNil(Modified.navigationDocumentURL(bad), "Expected nil navigationDocumentURL for \(bad)")
        }
    }

    // MARK: - customContent, userActivity & transform

    func testCustomContentParsesFirstColonAndRejectsMissingOrBlankParts() {
        XCTAssertEqual(Modified.customContent("Author: Ada"), Modified.CustomContentSpec(label: "Author", value: "Ada"))
        XCTAssertEqual(Modified.customContent("Updated: 12:30 PM"), Modified.CustomContentSpec(label: "Updated", value: "12:30 PM"))
        XCTAssertEqual(Modified.customContent("  Status :  Open  "), Modified.CustomContentSpec(label: "Status", value: "Open"))
        XCTAssertEqual(Modified.customContent("URL:https://example.com"), Modified.CustomContentSpec(label: "URL", value: "https://example.com"))

        for bad in ["", "   ", "NoColon", ":", ": Value", "   : Value", "Label:", "Label:   \n"] {
            XCTAssertNil(Modified.customContent(bad), "Expected nil customContent for \(bad)")
        }
    }

    func testUserActivityParsesReverseDNSTypeWithOptionalTitleAndRejectsInvalidInputs() {
        XCTAssertEqual(Modified.userActivity("com.example.view"), Modified.UserActivitySpec(type: "com.example.view", title: nil))
        XCTAssertEqual(Modified.userActivity("  com.example.app.view-letter  "), Modified.UserActivitySpec(type: "com.example.app.view-letter", title: nil))
        XCTAssertEqual(
            Modified.userActivity("com.example.app.view-letter Night shift"),
            Modified.UserActivitySpec(type: "com.example.app.view-letter", title: "Night shift")
        )
        XCTAssertEqual(
            Modified.userActivity("  io.instantrecord.note_1   Draft #4  "),
            Modified.UserActivitySpec(type: "io.instantrecord.note_1", title: "Draft #4")
        )

        for bad in ["", "   ", "singleword", ".com.example", "com..example", "com.example.", "com.example/bad", "com.-bad.view", "com.example:view"] {
            XCTAssertNil(Modified.userActivity(bad), "Expected nil userActivity for \(bad)")
        }
    }

    func testTransformParsesSixFiniteNumbersAndRejectsInvalidCountsOrNonFiniteValues() {
        XCTAssertEqual(Modified.transform("1 0 0 1 0 0"), .identity)
        XCTAssertEqual(
            Modified.transform(" 1  0.25  -0.5  2  12.5  -8 "),
            CGAffineTransform(a: 1, b: 0.25, c: -0.5, d: 2, tx: 12.5, ty: -8)
        )

        for bad in [
            "",
            "   ",
            "1 0 0 1",
            "1 0 0 1 0 0 0",
            "1 0 0 1 nan 0",
            "1 0 0 1 inf 0",
            "1 0 0 1 -inf 0",
            "1 0 0 1 1e999 0",
            "1 0 0 1 a b",
        ] {
            XCTAssertNil(Modified.transform(bad), "Expected nil transform for \(bad)")
        }
    }

    // MARK: - hoverSpec & keyPress

    func testHoverSpecParsesSingleEnterLeaveAndLocalShorthandAndDispatches() throws {
        let single = try XCTUnwrap(Modified.hoverSpec("preview"))
        XCTAssertEqual(single, Modified.HoverSpec(enter: "preview", leave: nil))
        var fired: [String] = []
        single.handle(hovering: true) { fired.append($0) }
        single.handle(hovering: false) { fired.append($0) }
        XCTAssertEqual(fired, ["preview"])

        let pair = try XCTUnwrap(Modified.hoverSpec("  hover_in ;  hover_out  "))
        XCTAssertEqual(pair, Modified.HoverSpec(enter: "hover_in", leave: "hover_out"))
        fired = []
        pair.handle(hovering: true) { fired.append($0) }
        pair.handle(hovering: false) { fired.append($0) }
        XCTAssertEqual(fired, ["hover_in", "hover_out"])

        let local = try XCTUnwrap(Modified.hoverSpec("$hovered"))
        XCTAssertEqual(local, Modified.HoverSpec(enter: "local:set hovered true", leave: "local:set hovered false"))
        fired = []
        local.handle(hovering: true) { fired.append($0) }
        local.handle(hovering: false) { fired.append($0) }
        XCTAssertEqual(fired, ["local:set hovered true", "local:set hovered false"])

        for bad in ["", "   ", "$", "$a b", "$a;b", "; leave", "enter;", "enter;   ", "a; b; c"] {
            XCTAssertNil(Modified.hoverSpec(bad), "Expected nil hoverSpec for \(bad)")
        }
    }

    func testKeyPressParsesNamedKeysAndSingleCharsAndReturnsHandledOrIgnored() throws {
        let named: [(String, KeyEquivalent)] = [
            ("return", .return),
            ("escape", .escape),
            ("space", .space),
            ("tab", .tab),
            ("delete", .delete),
            ("delete-forward", .deleteForward),
            ("up", .upArrow),
            ("down", .downArrow),
            ("left", .leftArrow),
            ("right", .rightArrow),
            ("home", .home),
            ("end", .end),
            ("page-up", .pageUp),
            ("page-down", .pageDown),
        ]
        for (token, expected) in named {
            XCTAssertEqual(Modified.keyEquivalent(token), expected, "Key mismatch for \(token)")
        }
        XCTAssertEqual(Modified.keyEquivalent("j"), KeyEquivalent("j"))
        XCTAssertEqual(Modified.keyEquivalent("/"), KeyEquivalent("/"))

        let spec = try XCTUnwrap(Modified.keyPress("  return   local:toggle playing  "))
        XCTAssertEqual(spec, Modified.KeyPressSpec(key: .return, action: "local:toggle playing"))

        var fired: [String] = []
        XCTAssertEqual(spec.handle(.return) { fired.append($0) }, .handled)
        XCTAssertEqual(spec.handle(.escape) { fired.append($0) }, .ignored)
        XCTAssertEqual(fired, ["local:toggle playing"])

        let charSpec = try XCTUnwrap(Modified.keyPress("j next_item"))
        XCTAssertEqual(charSpec.handle(KeyEquivalent("j")) { fired.append($0) }, .handled)
        XCTAssertEqual(charSpec.handle(KeyEquivalent("k")) { fired.append($0) }, .ignored)
        XCTAssertEqual(fired, ["local:toggle playing", "next_item"])

        for bad in ["", "   ", "return", "return   ", "enter send", "ab send", "\u{0001} send", "\u{007F} send"] {
            XCTAssertNil(Modified.keyPress(bad), "Expected nil keyPress for \(bad)")
        }
    }

    func testKeyPressIgnoresCommandControlAndOptionModifiersWhileAllowingShiftAndNumericPad() throws {
        let searchSpec = try XCTUnwrap(Modified.keyPress("s search"))
        let helpSpec = try XCTUnwrap(Modified.keyPress("? help"))
        let digitSpec = try XCTUnwrap(Modified.keyPress("1 select_first"))

        var fired: [String] = []
        XCTAssertEqual(searchSpec.handle(KeyEquivalent("s"), modifiers: .command) { fired.append($0) }, .ignored)
        XCTAssertEqual(searchSpec.handle(KeyEquivalent("s"), modifiers: .control) { fired.append($0) }, .ignored)
        XCTAssertEqual(searchSpec.handle(KeyEquivalent("s"), modifiers: .option) { fired.append($0) }, .ignored)
        XCTAssertEqual(searchSpec.handle(KeyEquivalent("s"), modifiers: [.command, .shift]) { fired.append($0) }, .ignored)
        XCTAssertEqual(searchSpec.handle(KeyEquivalent("s"), modifiers: [.control, .option]) { fired.append($0) }, .ignored)
        XCTAssertEqual(fired, [])

        XCTAssertEqual(searchSpec.handle(KeyEquivalent("s"), modifiers: []) { fired.append($0) }, .handled)
        XCTAssertEqual(helpSpec.handle(KeyEquivalent("?"), modifiers: .shift) { fired.append($0) }, .handled)
        XCTAssertEqual(digitSpec.handle(KeyEquivalent("1"), modifiers: .numericPad) { fired.append($0) }, .handled)
        XCTAssertEqual(fired, ["search", "help", "select_first"])
    }

    func testContinueUserActivityParsesReverseDNSTypeAndActionAndRejectsInvalidInputs() {
        XCTAssertEqual(
            Modified.continueUserActivity("com.example.view open_handoff"),
            Modified.ContinueUserActivitySpec(type: "com.example.view", action: "open_handoff")
        )
        XCTAssertEqual(
            Modified.continueUserActivity("  io.instantrecord.note_1   local:toggle opened  "),
            Modified.ContinueUserActivitySpec(type: "io.instantrecord.note_1", action: "local:toggle opened")
        )

        for bad in ["", "   ", "com.example.view", "com.example.view   ", "singleword open", "com..example open", "com.example/bad open"] {
            XCTAssertNil(Modified.continueUserActivity(bad), "Expected nil continueUserActivity for \(bad)")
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

    func testModifiedBodyAppliesCopyableContainerShapeBordersAndLineHeightSafely() {
        let cases = [
            "copyable Order #42",
            "copyable",
            "container-shape capsule",
            "container-shape circle",
            "container-shape rectangle",
            "container-shape rounded",
            "container-shape rounded 16",
            "container-shape unknown",
            "border",
            "border red",
            "border red 4",
            "border rectangle",
            "border rectangle red",
            "border rectangle red 4",
            "line-height normal",
            "line-height tight",
            "line-height loose",
            "line-height variable",
            "line-height multiple 1.6",
            "line-height exact 28",
            "line-height leading 6",
            "line-height unknown",
        ]

        for raw in cases {
            let view = Text("Line one\nLine two")
                .frame(width: 140, height: 64)
                .modifier(Modified(list: Modified.parse(raw), act: { _ in }))
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Expected view to render for '\(raw)'")
        }

        func boxPixels(for style: String) -> Data? {
            let box = Color.white
                .frame(width: 64, height: 64)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
            return ImageRenderer(content: box).cgImage?.dataProvider?.data as Data?
        }

        let plain = boxPixels(for: "")
        let roundedBorder = boxPixels(for: "border red 4")
        let rectBorder = boxPixels(for: "border rectangle red 4")
        XCTAssertNotNil(plain)
        XCTAssertNotNil(roundedBorder)
        XCTAssertNotNil(rectBorder)
        XCTAssertNotEqual(plain, roundedBorder)
        XCTAssertNotEqual(plain, rectBorder)
        XCTAssertNotEqual(roundedBorder, rectBorder)
        XCTAssertNotEqual(boxPixels(for: "border red 1"), roundedBorder)
        XCTAssertNotEqual(boxPixels(for: "border rectangle red 1"), rectBorder)
        XCTAssertEqual(plain, boxPixels(for: "border red 0"))
        XCTAssertEqual(plain, boxPixels(for: "border rectangle red 0"))

        func multilinePixels(for style: String) -> Data? {
            let sample = Text("Alpha\nBeta")
                .font(.body)
                .frame(width: 120, height: 80, alignment: .topLeading)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
            return ImageRenderer(content: sample).cgImage?.dataProvider?.data as Data?
        }

        let tightText = multilinePixels(for: "line-height tight")
        let exactText = multilinePixels(for: "line-height exact 36")
        XCTAssertNotNil(tightText)
        XCTAssertNotNil(exactText)
        if #available(iOS 26, macOS 26, *) {
            XCTAssertNotEqual(tightText, exactText)
        } else {
            XCTAssertEqual(tightText, exactText)
        }

        func containerShapePixels<Outer: InsettableShape>(for style: String, outer: Outer) -> Data? {
            let sample = ContainerRelativeShape()
                .fill(Color.blue)
                .frame(width: 80, height: 40)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
                .containerShape(outer)
            return ImageRenderer(content: sample).cgImage?.dataProvider?.data as Data?
        }

        let unknownInCircle = containerShapePixels(for: "container-shape unknown", outer: Circle())
        let rectInCircle = containerShapePixels(for: "container-shape rectangle", outer: Circle())
        let capsuleInCircle = containerShapePixels(for: "container-shape capsule", outer: Circle())
        let roundedInCircle = containerShapePixels(for: "container-shape rounded 8", outer: Circle())
        let unknownInRect = containerShapePixels(for: "container-shape unknown", outer: Rectangle())
        let circleInRect = containerShapePixels(for: "container-shape circle", outer: Rectangle())

        XCTAssertNotNil(unknownInCircle)
        XCTAssertNotNil(rectInCircle)
        XCTAssertNotNil(capsuleInCircle)
        XCTAssertNotNil(roundedInCircle)
        XCTAssertNotNil(unknownInRect)
        XCTAssertNotNil(circleInRect)
        XCTAssertNotEqual(rectInCircle, unknownInCircle)
        XCTAssertNotEqual(capsuleInCircle, unknownInCircle)
        XCTAssertNotEqual(roundedInCircle, unknownInCircle)
        XCTAssertNotEqual(rectInCircle, capsuleInCircle)
        XCTAssertNotEqual(rectInCircle, roundedInCircle)
        XCTAssertNotEqual(capsuleInCircle, roundedInCircle)
        XCTAssertNotEqual(circleInRect, unknownInRect)

        // Swapping between rounded and rectangular borders via `when` resolves both branches and
        // renders distinct borders through the unconditional border modifier chain.
        let activeTrue = Motion.when("active true border red 3 else rectangle blue 3", local: { $0 == "active" ? "true" : "" })
        let activeFalse = Motion.when("active true border red 3 else rectangle blue 3", local: { $0 == "active" ? "false" : "" })
        XCTAssertEqual(activeTrue?.name, "border")
        XCTAssertEqual(activeTrue?.value, "red 3")
        XCTAssertEqual(activeFalse?.name, "border")
        XCTAssertEqual(activeFalse?.value, "rectangle blue 3")

        func whenBorderPixels(active: Bool) -> Data? {
            let host = AppHost(engine: FakeEngine(), root: Route("mailbox"), store: { _ in AppHost.Store(database: "", endpoint: "") },
                               exchange: { _ in "200\n" }, clock: ManualClock(), reachability: ManualReachability())
            host.locals.of(host.root).declare(active ? "active true" : "active false")
            let node = Node(kind: "text", id: "", text: "Hi", action: "", params: [:], args: [:],
                            props: ["with": "width 48\nheight 48\nbackground #FFFFFF\nwhen active true border red 3 else rectangle blue 3"], children: [])
            return ImageRenderer(content: NodeView(node: node, route: host.root, host: host).frame(width: 48, height: 48)).cgImage?.dataProvider?.data as Data?
        }

        let whenRounded = whenBorderPixels(active: true)
        let whenRectangular = whenBorderPixels(active: false)
        XCTAssertNotNil(whenRounded)
        XCTAssertNotNil(whenRectangular)
        XCTAssertNotEqual(whenRounded, whenRectangular)
    }

    func testModifiedBodyAppliesLifecycleRenameInputLabelsAndNavigationDocumentSafely() {
        let cases = [
            "on-appear loaded",
            "on-appear",
            "on-appear    ",
            "on-disappear closed",
            "on-disappear",
            "on-rename start_rename",
            "on-rename",
            "input-labels Save, Keep, Store Draft",
            "input-labels  , , ",
            "input-labels",
            "navigation-document https://example.com/notes/1",
            "navigation-document http://example.com",
            "navigation-document https://",
            "navigation-document file:///etc/passwd",
            "navigation-document javascript:alert(1)",
            "navigation-document",
        ]

        for raw in cases {
            let view = Text("Document")
                .frame(width: 140, height: 48)
                .modifier(Modified(list: Modified.parse(raw), act: { _ in }))
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Expected view to render for '\(raw)'")
        }
    }

    func testModifiedBodyAppliesCustomContentUserActivityAndTransformSafely() {
        let cases = [
            "custom-content Author: Ada",
            "custom-content Updated: 12:30 PM",
            "custom-content InvalidNoColon",
            "custom-content : MissingLabel",
            "custom-content MissingValue:",
            "custom-content",
            "user-activity com.example.view",
            "user-activity com.example.view Night shift",
            "user-activity singleword",
            "user-activity",
            "transform 1 0 0 1 0 0",
            "transform 1 0 0 1 12 -6",
            "transform 1 0.3 0 1 0 0",
            "transform 1 0 0 1 nan 0",
            "transform 1 0 0 1 inf 0",
            "transform 1 0 0 1",
            "transform",
        ]

        for raw in cases {
            let view = Text("Transform")
                .frame(width: 140, height: 48)
                .modifier(Modified(list: Modified.parse(raw), act: { _ in }))
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Expected view to render for '\(raw)'")
        }

        func boxPixels(for style: String) -> Data? {
            let box = Color.blue
                .frame(width: 24, height: 24)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
                .frame(width: 80, height: 80, alignment: .topLeading)
                .background(Color.white)
            return ImageRenderer(content: box).cgImage?.dataProvider?.data as Data?
        }

        let plain = boxPixels(for: "")
        let identity = boxPixels(for: "transform 1 0 0 1 0 0")
        let shifted = boxPixels(for: "transform 1 0 0 1 20 12")
        let skewed = boxPixels(for: "transform 1 0.3 0 1 0 0")
        let invalidNaN = boxPixels(for: "transform 1 0 0 1 nan 0")
        let invalidShort = boxPixels(for: "transform 1 0 0 1")
        XCTAssertNotNil(plain)
        XCTAssertEqual(plain, identity)
        XCTAssertEqual(plain, invalidNaN)
        XCTAssertEqual(plain, invalidShort)
        XCTAssertNotEqual(plain, shifted)
        XCTAssertNotEqual(plain, skewed)
        XCTAssertNotEqual(shifted, skewed)
    }

    #if os(macOS)
    @MainActor
    func testModifiedLifecycleAndRenameActionsDispatchAndGuardBlankNamesInWindow() {
        struct RenameProbe: View {
            @Environment(\.rename) private var rename
            let capture: (RenameAction?) -> Void

            var body: some View {
                Text("Probe").onAppear { capture(rename) }
            }
        }

        var lifecycleActions: [String] = []
        let lifecycleView = Text("Tracked")
            .modifier(Modified(list: Modified.parse("on-appear   loaded  \non-disappear   closed  "), act: { lifecycleActions.append($0) }))
        let (lifecycleWindow, lifecycleHosting) = hostInWindow(lifecycleView, width: 160, height: 80)
        defer { lifecycleWindow.orderOut(nil) }
        XCTAssertEqual(lifecycleActions, ["loaded"])

        lifecycleHosting.rootView = AnyView(EmptyView())
        lifecycleHosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertEqual(lifecycleActions, ["loaded", "closed"])

        var renameActions: [String] = []
        var capturedRename: RenameAction?
        let renameView = RenameProbe { capturedRename = $0 }
            .modifier(Modified(list: Modified.parse("on-rename   start_rename  "), act: { renameActions.append($0) }))
        let (renameWindow, _) = hostInWindow(renameView, width: 160, height: 80)
        defer { renameWindow.orderOut(nil) }
        XCTAssertNotNil(capturedRename)
        capturedRename?()
        XCTAssertEqual(renameActions, ["start_rename"])

        var blankActions: [String] = []
        var outerRenameCalls = 0
        var blankRename: RenameAction?
        let blankView = RenameProbe { blankRename = $0 }
            .modifier(Modified(list: Modified.parse("on-appear   \non-disappear\non-rename   "), act: { blankActions.append($0) }))
            .renameAction { outerRenameCalls += 1 }
        let (blankWindow, blankHosting) = hostInWindow(blankView, width: 160, height: 80)
        defer { blankWindow.orderOut(nil) }
        XCTAssertNotNil(blankRename)
        blankRename?()
        blankHosting.rootView = AnyView(EmptyView())
        blankHosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        XCTAssertTrue(blankActions.isEmpty)
        XCTAssertEqual(outerRenameCalls, 1)
    }

    @MainActor
    func testModifiedCustomContentUserActivityAndTransformHostSafelyInWindow() {
        let validView = Text("Handoff")
            .modifier(Modified(list: Modified.parse("""
            custom-content Author: Ada
            user-activity com.example.handoff.view Reading Letter
            transform 1 0 0 1 8 4
            """), act: { _ in }))
        let (validWindow, validHosting) = hostInWindow(validView, width: 160, height: 80)
        defer { validWindow.orderOut(nil) }
        XCTAssertGreaterThan(validHosting.fittingSize.width, 0)

        let invalidView = Text("Fallback")
            .modifier(Modified(list: Modified.parse("""
            custom-content invalid
            user-activity not-reverse-dns
            transform 1 0 0 1 nan inf
            """), act: { _ in }))
        let (invalidWindow, invalidHosting) = hostInWindow(invalidView, width: 160, height: 80)
        defer { invalidWindow.orderOut(nil) }
        XCTAssertGreaterThan(invalidHosting.fittingSize.width, 0)
    }

    @MainActor
    func testOnTaskSpecParsingFastPathExclusionAndLiveDispatchInWindow() {
        XCTAssertEqual(Modified.taskSpec("load"), Modified.TaskSpec(id: nil, action: "load"))
        XCTAssertEqual(Modified.taskSpec("  local:set loaded true  "), Modified.TaskSpec(id: nil, action: "local:set loaded true"))
        XCTAssertEqual(Modified.taskSpec("v1; refresh"), Modified.TaskSpec(id: "v1", action: "refresh"))
        XCTAssertEqual(Modified.taskSpec("  item-2 ; local:toggle ready  "), Modified.TaskSpec(id: "item-2", action: "local:toggle ready"))
        for bad in ["", "   ", "; load", "v1;", "v1;   ", "a; b; c"] {
            XCTAssertNil(Modified.taskSpec(bad), "Expected nil for '\(bad)'")
        }

        // on-task must never collapse into StyledBox or StyledTypography fast paths.
        let parsed = Modified.parse("on-task v1; load")
        XCTAssertNil(ParsedStyle.BoxSpec.match(parsed[...]))
        XCTAssertNil(ParsedStyle.TypographySpec.match(parsed[...]))

        struct TaskHost: View {
            let label: String
            let style: String
            let onAction: (String) -> Void

            var body: some View {
                Text(label)
                    .modifier(Modified(list: Modified.parse(style), act: onAction))
            }
        }

        var fired: [String] = []
        let (window, hosting) = hostInWindow(
            TaskHost(label: "First", style: "on-task v1; load_item", onAction: { fired.append($0) }),
            width: 160,
            height: 80
        )
        defer { window.orderOut(nil) }
        for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(fired, ["load_item"])

        // Unrelated redraw with identical task id must not re-fire.
        hosting.rootView = AnyView(
            TaskHost(label: "Redrawn", style: "on-task v1; load_item", onAction: { fired.append($0) })
                .frame(width: 160)
        )
        hosting.layoutSubtreeIfNeeded()
        for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(fired, ["load_item"])

        // Changing the task id re-fires once.
        hosting.rootView = AnyView(
            TaskHost(label: "Next", style: "on-task v2; load_item", onAction: { fired.append($0) })
                .frame(width: 160)
        )
        hosting.layoutSubtreeIfNeeded()
        for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(fired, ["load_item", "load_item"])

        // Invalid/blank on-task dispatches nothing.
        var blankFired: [String] = []
        let (blankWindow, _) = hostInWindow(
            TaskHost(label: "Blank", style: "on-task   \non-task ; bad", onAction: { blankFired.append($0) }),
            width: 160,
            height: 80
        )
        defer { blankWindow.orderOut(nil) }
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(blankFired.isEmpty)
    }
    #endif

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
        dialog-icon trash
        dialog-icon archive
        dialog-icon
        on-appear appeared
        on-appear
        on-disappear disappeared
        on-rename rename
        on-task load_once
        on-task v1; refresh_item
        on-task ; invalid
        on-task
        on-change filter filter_changed
        on-change page; page_changed
        on-change invalid
        focused email_focus
        focused active=email
        focused invalid=
        default-focus
        default-focus true
        default-focus false
        default-focus active=email
        default-focus invalid=
        drop-destination dropped
        drop-destination
        on-continuous-hover pointer_moved
        on-continuous-hover
        on-scroll-visibility mark_seen
        on-scroll-visibility 0.5 mark_seen
        on-scroll-visibility nan mark_seen
        on-scroll-target-visibility targets_seen
        on-scroll-target-visibility 0.5 targets_seen
        on-scroll-target-visibility nan targets_seen
        on-scroll-phase scroll_phase_changed
        on-scroll-phase $scroll_phase
        on-scroll-phase $bad phase
        on-scroll-geometry scroll_moved
        on-scroll-geometry
        on-geometry measured
        on-geometry
        on-interactive-resize resize_changed
        on-interactive-resize resize_start; resize_end
        on-interactive-resize $resizing
        on-interactive-resize $bad name
        on-pencil-double-tap pencil_tapped
        on-pencil-double-tap
        on-pencil-squeeze pencil_squeezed
        on-pencil-squeeze
        external-events letters; letters, *
        external-events bad;
        accessibility-scroll-action scroll_page
        accessibility-scroll-action
        find-navigator finding
        find-navigator two words
        search-focused search_active
        search-focused active=search
        search-focused invalid=
        coordinate-space letters-scroll
        coordinate-space
        alignment-guide leading 8
        alignment-guide first-text-baseline -2
        alignment-guide leading nan
        on-drag Sample payload
        on-drag   
        on-drop dropped_text
        on-drop $drop_over; dropped_text
        on-drop $bad;
        file-dialog-directory documents
        file-dialog-directory caches
        file-dialog-directory temporary
        file-dialog-directory /tmp
        dismissal-confirmation Discard draft?; $dirty; Discard; discard_draft
        dismissal-confirmation invalid
        input-labels Save, Keep
        input-labels ,
        custom-content Author: Ada
        custom-content invalid
        transform 1 0 0 1 4 2
        transform 1 0 0 1 nan 0
        navigation-document https://example.com/notes/1
        navigation-document file:///etc/passwd
        user-activity com.example.view Sample
        user-activity invalid
        on-continue-user-activity com.example.view open_handoff
        on-continue-user-activity invalid
        on-hover preview
        on-hover hover_in; hover_out
        on-hover $hovered
        on-hover $
        on-key-press return send
        on-key-press j next_item
        on-key-press unknown send
        unknown-future-modifier whatever
        """)

        let view = Text("Hello")
            .modifier(Modified(list: styles, act: { _ in }))
            .environment(\.theme, .cora)
            .frame(width: 200, height: 80)

        let renderer = ImageRenderer(content: view)
        XCTAssertNotNil(renderer.cgImage)
    }

    func testModifierOrderPreservedForPaddingBackgroundCornerAndDuplicates() {
        func boxPixels(for style: String) -> Data? {
            let box = Color.red
                .frame(width: 24, height: 24)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
                .frame(width: 80, height: 80)
                .background(Color.white)
            return ImageRenderer(content: box).cgImage?.dataProvider?.data as Data?
        }

        let paddingThenBg = boxPixels(for: "padding 12\nbackground blue")
        let bgThenPadding = boxPixels(for: "background blue\npadding 12")
        XCTAssertNotNil(paddingThenBg)
        XCTAssertNotNil(bgThenPadding)
        XCTAssertNotEqual(paddingThenBg, bgThenPadding, "padding then background must differ from background then padding")

        let padBgCorner = boxPixels(for: "padding 8\nbackground blue\ncorner 16")
        let cornerBgPad = boxPixels(for: "corner 16\nbackground blue\npadding 8")
        XCTAssertNotNil(padBgCorner)
        XCTAssertNotNil(cornerBgPad)
        XCTAssertNotEqual(padBgCorner, cornerBgPad, "corner after background must differ from corner before background")

        let nestedFrames = boxPixels(for: "padding 6\nbackground blue\npadding 6\nbackground green\ncorner 10\nopacity 0.9")
        let singleFrame = boxPixels(for: "padding 12\nbackground green\ncorner 10\nopacity 0.9")
        XCTAssertNotNil(nestedFrames)
        XCTAssertNotNil(singleFrame)
        XCTAssertNotEqual(nestedFrames, singleFrame, "multi-step interleaved modifiers (5+ chain) must preserve exact layering")

        func textPixels(for style: String) -> Data? {
            let sample = Text("Order")
                .font(.headline)
                .frame(width: 80, height: 32)
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: sample)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let redOnly = textPixels(for: "color red")
        let redThenBlue = textPixels(for: "color red\ncolor blue")
        let blueThenRed = textPixels(for: "color blue\ncolor red")
        XCTAssertNotNil(redOnly)
        XCTAssertEqual(redThenBlue?.count, redOnly?.count)
        if let redOnly, let redThenBlue, let blueThenRed {
            let sameMaxDelta = zip(redOnly, redThenBlue).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            XCTAssertLessThanOrEqual(sameMaxDelta, 1, "inner color must win when color is applied twice")
            let oppositeMaxDelta = zip(redThenBlue, blueThenRed).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            XCTAssertGreaterThan(oppositeMaxDelta, 100, "reversing duplicate colors must change rendered text color")
        }
    }

    func testBoldAndWeightPrecedenceMatchesDirectSwiftUIModifiersAcrossFastPaths() {
        func render<V: View>(_ view: V) -> Data? {
            let framed = view
                .frame(width: 120, height: 36, alignment: .leading)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: framed)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let host = AppHost(
            engine: FakeEngine(),
            root: Route("mailbox"),
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )

        func nodeTextPixels(for style: String) -> Data? {
            let node = Node(kind: "text", id: "", text: "Weight", action: "", params: [:], args: [:], props: ["with": style], children: [])
            return render(NodeView(node: node, route: host.root, host: host).environment(\.theme, .system))
        }

        let baseText: Text = Text(verbatim: "Weight").foregroundStyle(Theme.system.ink)

        func modifiedTextPixels(for style: String) -> Data? {
            let view = baseText
                .modifier(Modified(list: Modified.parse(style), act: { _ in }))
                .environment(\.theme, .system)
            return render(view)
        }

        let cases: [(String, AnyView)] = [
            (
                "font body\nbold\nweight ultraLight",
                AnyView(baseText.modifier(EmptyModifier()).font(.system(.body)).bold(true).fontWeight(.ultraLight))
            ),
            (
                "font body\nbold false\nweight heavy",
                AnyView(baseText.modifier(EmptyModifier()).font(.system(.body)).bold(false).fontWeight(.heavy))
            ),
            (
                "font body\nweight ultraLight\nbold",
                AnyView(baseText.modifier(EmptyModifier()).font(.system(.body)).fontWeight(.ultraLight).bold(true))
            ),
            (
                "font body\nweight heavy\nbold false",
                AnyView(baseText.modifier(EmptyModifier()).font(.system(.body)).fontWeight(.heavy).bold(false))
            ),
            (
                "font body\nbold false\nbold",
                AnyView(baseText.modifier(EmptyModifier()).font(.system(.body)).bold(false).bold(true))
            ),
            (
                "font body\nweight bold\nweight ultraLight",
                AnyView(baseText.modifier(EmptyModifier()).font(.system(.body)).fontWeight(.bold).fontWeight(.ultraLight))
            ),
            (
                "font body\nbold\nweight ultraLight\npadding 4",
                AnyView(baseText.modifier(EmptyModifier()).font(.system(.body)).bold(true).fontWeight(.ultraLight).padding(4))
            ),
        ]

        for (style, expectedView) in cases {
            let expected = render(expectedView)
            let mod = modifiedTextPixels(for: style)
            let node = nodeTextPixels(for: style)
            XCTAssertNotNil(expected, "Expected reference pixels for '\(style)'")
            XCTAssertEqual(mod, expected, "Modified diverged for '\(style)'")
            XCTAssertEqual(node?.count, expected?.count, "NodeView pixel buffer size diverged for '\(style)'")
            if let expected, let node {
                let maxChannelDelta = zip(expected, node).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
                XCTAssertLessThanOrEqual(maxChannelDelta, 1, "NodeView text diverged for '\(style)' (maxChannelDelta=\(maxChannelDelta))")
            }
        }

        // Order between bold and weight visibly changes the rendered pixels.
        let boldThenUltra = nodeTextPixels(for: "font body\nbold\nweight ultraLight")
        let ultraThenBold = nodeTextPixels(for: "font body\nweight ultraLight\nbold")
        XCTAssertNotNil(boldThenUltra)
        XCTAssertNotNil(ultraThenBold)
        if let boldThenUltra, let ultraThenBold {
            let differingBytes = zip(boldThenUltra, ultraThenBold).filter { $0 != $1 }.count
            XCTAssertGreaterThan(differingBytes, 500, "bold+weight order must materially change rendered weight")
        }

        // Confirm bold + weight combinations do not take StyledTypography or Text folding.
        XCTAssertNil(ParsedStyle.TypographySpec.match(Modified.parse("font body\nbold\nweight ultraLight")[...]))
        XCTAssertNil(ParsedStyle.TypographySpec.match(Modified.parse("font body\nweight ultraLight\nbold")[...]))
        XCTAssertEqual(ParsedStyle.of("font body\nbold\nweight ultraLight").textTailStart, 0)
    }

    #if os(macOS)
    @MainActor
    func testModifiedPreservesChildStateAcrossStyleValueUpdates() {
        final class TokenBox {
            var tokens: [UUID] = []
        }

        struct StateProbe: View {
            let label: String
            let box: TokenBox
            @State private var token = UUID()

            var body: some View {
                let _ = box.tokens.append(token)
                Text(label)
            }
        }

        struct HostWrapper: View {
            let styles: [(name: String, value: String)]
            let label: String
            let box: TokenBox

            var body: some View {
                StateProbe(label: label, box: box)
                    .modifier(Modified(list: styles, act: { _ in }))
            }
        }

        let pairs: [(String, String, String)] = [
            // StyledBox fast path
            ("StyledBox", "padding 8\nbackground red\ncorner 8\nopacity 0.5", "padding 16\nbackground blue\ncorner 14\nopacity 1.0"),
            // StyledBox lines valid -> empty keeps fast path and structural view identity
            ("StyledBox lines", "padding 8\nlines 2", "padding 8\nlines "),
            // StyledTypography fast path
            ("StyledTypography", "font caption\ncolor red\nmonospaced", "font headline\ncolor blue\nmonospaced"),
            // StyledTypography weight/lines valid -> invalid/empty keeps fast path and structural view identity
            ("StyledTypography weight+lines", "font headline\nweight bold\nlines 2", "font headline\nweight none\nlines "),
            // General 1..4 StyleStep path (out-of-order background before padding)
            ("StyleStep", "background red\npadding 8", "background blue\npadding 16"),
            // General 5+ StyleChain path
            ("StyleChain", "background red\npadding 4\nborder green 2\ncorner 6\nopacity 0.6", "background blue\npadding 8\nborder orange 4\ncorner 10\nopacity 0.9"),
        ]

        for (pathName, firstStyle, secondStyle) in pairs {
            let box = TokenBox()
            let (window, hosting) = hostInWindow(
                HostWrapper(styles: Modified.parse(firstStyle), label: "one", box: box),
                width: 200,
                height: 100
            )
            defer { window.orderOut(nil) }
            XCTAssertFalse(box.tokens.isEmpty, "\(pathName) should mount probe")
            let initialToken = box.tokens.first!

            hosting.rootView = AnyView(
                HostWrapper(styles: Modified.parse(secondStyle), label: "two", box: box)
                    .frame(width: 200)
            )
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            hosting.layoutSubtreeIfNeeded()

            XCTAssertGreaterThanOrEqual(box.tokens.count, 2, "\(pathName) should re-evaluate probe on update")
            XCTAssertTrue(
                box.tokens.allSatisfy { $0 == initialToken },
                "\(pathName) must preserve child @State across style value updates"
            )
        }
    }
    #endif
}
