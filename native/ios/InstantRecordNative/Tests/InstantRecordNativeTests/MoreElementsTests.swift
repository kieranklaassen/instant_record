import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class MoreElementsTests: XCTestCase {
    // MARK: - Avatar URL & Initials

    func testURLWebResolvesAndGuardsEmptyAndUnsafeInputs() {
        let server = URL(string: "https://example.invalid")!

        XCTAssertNil(URL.web("", relativeTo: server))
        XCTAssertNil(URL.web("   \t\n ", relativeTo: server))
        XCTAssertNil(URL.web(""))
        XCTAssertEqual(
            URL.web("/avatars/maya.png", relativeTo: server)?.absoluteString,
            "https://example.invalid/avatars/maya.png"
        )
        XCTAssertEqual(
            URL.web("  /avatars/maya.png  ", relativeTo: server)?.absoluteString,
            "https://example.invalid/avatars/maya.png"
        )
        XCTAssertNil(URL.web("/avatars/maya.png", relativeTo: nil))
        XCTAssertEqual(
            URL.web("HTTPS://cdn.example.invalid/pic.jpg", relativeTo: server)?.absoluteString,
            "HTTPS://cdn.example.invalid/pic.jpg"
        )
        XCTAssertEqual(
            URL.web("  HTTP://cdn.example.invalid/pic.jpg\n")?.absoluteString,
            "HTTP://cdn.example.invalid/pic.jpg"
        )

        for unsafe in ["file:///etc/passwd", "javascript:alert(1)", "ftp://example.invalid/a.png", "data:image/png;base64,AAAA"] {
            XCTAssertNil(URL.web(unsafe, relativeTo: server), "Expected nil for \(unsafe)")
        }
    }

    func testAvatarInitialsHandlesEmptyWhitespaceAndMultiWordNames() {
        XCTAssertEqual(MoreElementView.initials(""), "")
        XCTAssertEqual(MoreElementView.initials("    "), "")
        XCTAssertEqual(MoreElementView.initials("\t \n  "), "")
        XCTAssertEqual(MoreElementView.initials("Ada"), "A")
        XCTAssertEqual(MoreElementView.initials("Ada Lovelace"), "AL")
        XCTAssertEqual(MoreElementView.initials("  Ada   Byron   Lovelace  "), "AB")
        XCTAssertEqual(MoreElementView.initials("\tAda\nLovelace "), "AL")
        XCTAssertEqual(MoreElementView.initials("Élodie Åstrand"), "ÉÅ")
    }

    // MARK: - Picture.small

    func testPictureSmallResizesValidImageAndRejectsInvalidInputs() throws {
        let widePNG = try makePNG(width: 240, height: 120)

        let shrunk = try XCTUnwrap(Picture.small(widePNG, side: 64))
        XCTAssertEqual(Array(shrunk.prefix(2)), [0xFF, 0xD8], "Expected JPEG output")

        let source = try XCTUnwrap(CGImageSourceCreateWithData(shrunk as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertLessThanOrEqual(max(image.width, image.height), 64)
        XCTAssertGreaterThan(image.width, image.height)

        XCTAssertNil(Picture.small(Data()))
        XCTAssertNil(Picture.small(Data("not an image".utf8)))
        XCTAssertNil(Picture.small(widePNG, side: 0))
        XCTAssertNil(Picture.small(widePNG, side: -10))
        XCTAssertNil(Picture.small(widePNG, side: .nan))
        XCTAssertNil(Picture.small(widePNG, side: .infinity))
    }

    // MARK: - Code.image

    @MainActor
    func testCodeImageGeneratesQRCodeAndReturnsNilForEmptyInput() {
        XCTAssertNil(Code.image(""))

        let first = Code.image("https://example.com/ticket/42")
        let second = Code.image("hello world")
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertGreaterThan(first?.width ?? 0, 0)
        XCTAssertGreaterThan(first?.height ?? 0, 0)
        XCTAssertGreaterThan(second?.width ?? 0, 0)
    }

    // MARK: - Signature

    func testSignatureStrokesSeparatesConsecutiveStrokesAndIgnoresNonFinitePoints() {
        var strokes = Signature.Strokes()

        strokes.add(CGPoint(x: 10, y: 20))
        strokes.add(CGPoint(x: 30, y: 40))
        strokes.add(CGPoint(x: Double.nan, y: 50))
        strokes.add(CGPoint(x: 60, y: Double.infinity))
        strokes.end()

        // Starting a second stroke after end() must begin a new line even without translation == .zero.
        strokes.add(CGPoint(x: 100, y: 120))
        strokes.add(CGPoint(x: 140, y: 160))
        strokes.end()

        XCTAssertEqual(strokes.lines, [
            [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)],
            [CGPoint(x: 100, y: 120), CGPoint(x: 140, y: 160)],
        ])
        XCTAssertFalse(strokes.drawing)
        XCTAssertEqual(Signature.svg(strokes.lines), "M10 20 L30 40 M100 120 L140 160")
    }

    func testSignatureStrokesEndOnCancelledDragSeparatesNextStroke() {
        var strokes = Signature.Strokes()

        strokes.add(CGPoint(x: 5, y: 10))
        strokes.add(CGPoint(x: 15, y: 25))
        XCTAssertTrue(strokes.drawing)

        // Gesture cancellation resets activeDrag and invokes strokes.end() without calling onEnded.
        strokes.end()
        XCTAssertFalse(strokes.drawing)
        // A redundant end() call (e.g., onEnded followed by activeDrag reset) is idempotent.
        strokes.end()
        XCTAssertFalse(strokes.drawing)

        strokes.add(CGPoint(x: 80, y: 90))
        strokes.end()

        XCTAssertEqual(strokes.lines, [
            [CGPoint(x: 5, y: 10), CGPoint(x: 15, y: 25)],
            [CGPoint(x: 80, y: 90)],
        ])
        XCTAssertEqual(Signature.svg(strokes.lines), "M5 10 L15 25 M80 90")
    }

    func testSignatureSVGFiltersEmptyLinesAndNonFiniteCoordinates() {
        XCTAssertEqual(Signature.svg([]), "")
        XCTAssertEqual(Signature.svg([[], []]), "")
        XCTAssertEqual(
            Signature.svg([
                [],
                [CGPoint(x: 1.9, y: 2.1)],
                [],
                [CGPoint(x: 5, y: 6), CGPoint(x: Double.nan, y: 7), CGPoint(x: 1e20, y: 8), CGPoint(x: 9, y: 10)],
                [CGPoint(x: Double.infinity, y: -Double.infinity)],
            ]),
            "M1 2 M5 6 L9 10"
        )
    }

    // MARK: - Reorder

    func testReorderPendingFallsBackOnMismatchAndProtectsSecondDragFromStaleTimer() {
        let given = ["a", "b", "c"]
        var pending = Reorder.Pending()

        XCTAssertEqual(pending.displayed(given: given), given)

        let first = pending.move(given: given, from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(first.order, ["c", "a", "b"])
        XCTAssertEqual(pending.displayed(given: given), ["c", "a", "b"])

        // Mismatched counts, elements, or duplicate multiplicities must fall back to given.
        XCTAssertEqual(pending.displayed(given: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(pending.displayed(given: ["a", "b", "d"]), ["a", "b", "d"])
        var mismatched = Reorder.Pending(order: ["a", "b"])
        XCTAssertEqual(mismatched.displayed(given: ["a", "b", "a"]), ["a", "b", "a"])
        mismatched = Reorder.Pending(order: ["a", "a", "b"])
        XCTAssertEqual(mismatched.displayed(given: ["a", "b", "b"]), ["a", "b", "b"])

        // A second drag within 1s must not be wiped when the first drag's timer fires.
        let second = pending.move(given: given, from: IndexSet(integer: 0), to: 2)
        XCTAssertEqual(second.order, ["a", "c", "b"])
        pending.expire(first.generation)
        XCTAssertEqual(pending.order, ["a", "c", "b"])
        XCTAssertEqual(pending.displayed(given: given), ["a", "c", "b"])

        pending.expire(second.generation)
        XCTAssertTrue(pending.order.isEmpty)
        XCTAssertEqual(pending.displayed(given: given), given)

        // External sync invalidates earlier pending timers.
        let third = pending.move(given: given, from: IndexSet(integer: 0), to: 3)
        pending.sync()
        XCTAssertTrue(pending.order.isEmpty)
        let fourth = pending.move(given: given, from: IndexSet(integer: 1), to: 0)
        pending.expire(third.generation)
        XCTAssertEqual(pending.order, fourth.order)
    }

    // MARK: - AudioBar

    @MainActor
    func testAudioBarPlaybackGuardsNilCapabilitiesAndInvalidURLs() async {
        let server = URL(string: "https://example.invalid")!
        var playback = AudioBar.Playback()

        // Nil capabilities resets playing, bumps generation, and emits no command.
        XCTAssertNil(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: nil))
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(playback.generation, 1)

        // Capabilities present: invalid/empty/relative-without-server URLs return nil without calling audio.play.
        var recordedCalls: [(String, [String: String])] = []
        let capabilities = Capabilities(standard: false)
        capabilities.add("audio.play") { args in
            recordedCalls.append(("audio.play", args))
            return [:]
        }
        capabilities.add("audio.stop") { args in
            recordedCalls.append(("audio.stop", args))
            return [:]
        }

        XCTAssertNil(playback.tap(url: "", server: server, capabilities: capabilities))
        XCTAssertNil(playback.tap(url: "file:///etc/passwd", server: server, capabilities: capabilities))
        XCTAssertNil(playback.tap(url: "/clips/intro.mp3", server: nil, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(playback.generation, 4)
        XCTAssertTrue(recordedCalls.isEmpty)

        // Valid URL starts playback and runs audio.play, then second tap runs audio.stop.
        let playStep = try! XCTUnwrap(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: capabilities))
        XCTAssertTrue(playback.playing)
        let started = await AudioBar.Playback.run(playStep.command)
        playback.finish(playStep.generation, playing: started)
        XCTAssertTrue(started)
        XCTAssertTrue(playback.playing)
        XCTAssertEqual(recordedCalls.count, 1)
        XCTAssertEqual(recordedCalls[0].0, "audio.play")
        XCTAssertEqual(recordedCalls[0].1["url"], "https://example.invalid/clips/intro.mp3")

        let stopStep = try! XCTUnwrap(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        let stopped = await AudioBar.Playback.run(stopStep.command)
        playback.finish(stopStep.generation, playing: stopped)
        XCTAssertFalse(stopped)
        XCTAssertFalse(playback.playing)
        XCTAssertEqual(recordedCalls.count, 2)
        XCTAssertEqual(recordedCalls[1].0, "audio.stop")

        // Failing audio.play resets playing to false when its generation finishes.
        capabilities.add("audio.play") { _ in throw Capabilities.Failure("broken") }
        let failStep = try! XCTUnwrap(playback.tap(url: "/clips/intro.mp3", server: server, capabilities: capabilities))
        XCTAssertTrue(playback.playing)
        let failed = await AudioBar.Playback.run(failStep.command)
        playback.finish(failStep.generation, playing: failed)
        XCTAssertFalse(failed)
        XCTAssertFalse(playback.playing)
    }

    @MainActor
    func testAudioBarPlaybackIgnoresStaleCompletionsAfterStopNilCapabilitiesOrInvalidURL() async throws {
        let server = URL(string: "https://example.invalid")!
        let capabilities = Capabilities(standard: false)
        capabilities.add("audio.play") { _ in [:] }
        capabilities.add("audio.stop") { _ in [:] }

        var playback = AudioBar.Playback()

        // 1. Out-of-order completion: user taps play, then taps stop before play's task finishes.
        let firstPlay = try XCTUnwrap(playback.tap(url: "/clips/a.mp3", server: server, capabilities: capabilities))
        let stopTap = try XCTUnwrap(playback.tap(url: "/clips/a.mp3", server: server, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        let stopResult = await AudioBar.Playback.run(stopTap.command)
        playback.finish(stopTap.generation, playing: stopResult)
        let stalePlayResult = await AudioBar.Playback.run(firstPlay.command)
        XCTAssertTrue(stalePlayResult)
        playback.finish(firstPlay.generation, playing: stalePlayResult)
        XCTAssertFalse(playback.playing, "Stale play completion must not overwrite newer stop state")

        // 2. Capabilities become nil while a play task is in-flight: tap must still bump generation.
        let secondPlay = try XCTUnwrap(playback.tap(url: "/clips/b.mp3", server: server, capabilities: capabilities))
        XCTAssertTrue(playback.playing)
        let beforeNilCapGeneration = playback.generation
        XCTAssertNil(playback.tap(url: "/clips/b.mp3", server: server, capabilities: nil))
        XCTAssertFalse(playback.playing)
        XCTAssertGreaterThan(playback.generation, beforeNilCapGeneration)
        playback.finish(secondPlay.generation, playing: true)
        XCTAssertFalse(playback.playing, "Stale play completion must not flip playing back to true after nil-capabilities tap")

        // 3. Invalid URL tap bumps generation and invalidates any earlier generation token.
        let staleGeneration = playback.generation
        XCTAssertNil(playback.tap(url: "file:///etc/passwd", server: server, capabilities: capabilities))
        XCTAssertFalse(playback.playing)
        XCTAssertGreaterThan(playback.generation, staleGeneration)
        playback.finish(staleGeneration, playing: true)
        XCTAssertFalse(playback.playing, "Stale completion must not flip playing back to true after invalid-URL tap")
    }

    // MARK: - Rating, Skeleton & Gradient Helpers

    @MainActor
    func testRatingSkeletonAndGradientHelpers() {
        XCTAssertEqual(MoreElementView.clampedRating(""), 0)
        XCTAssertEqual(MoreElementView.clampedRating("abc"), 0)
        XCTAssertEqual(MoreElementView.clampedRating("-3"), 0)
        XCTAssertEqual(MoreElementView.clampedRating("3"), 3)
        XCTAssertEqual(MoreElementView.clampedRating("99"), 5)

        XCTAssertEqual(MoreElementView.adjustedRating("", increment: true), 1)
        XCTAssertEqual(MoreElementView.adjustedRating("", increment: false), 1)
        XCTAssertEqual(MoreElementView.adjustedRating("3", increment: true), 4)
        XCTAssertEqual(MoreElementView.adjustedRating("3", increment: false), 2)
        XCTAssertEqual(MoreElementView.adjustedRating("5", increment: true), 5)
        XCTAssertEqual(MoreElementView.adjustedRating("99", increment: false), 4)

        XCTAssertEqual(MoreElementView.skeletonLines(""), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("0"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("-5"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("nan"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("inf"), 1)
        XCTAssertEqual(MoreElementView.skeletonLines("4"), 4)
        XCTAssertEqual(MoreElementView.skeletonLines("50"), 20)

        XCTAssertEqual(MoreElementView.gradientColors("", theme: .system).count, 1)
        XCTAssertEqual(MoreElementView.gradientColors("   \t ", theme: .system).count, 1)
        XCTAssertEqual(MoreElementView.gradientColors("red   blue\n#00FF00", theme: .system).count, 3)
    }

    // MARK: - MoreElementView Rendering

    @MainActor
    func testMoreElementViewRendersAllKindsAndEdgeCasesSafely() {
        let host = makeHost(server: URL(string: "https://example.com"))
        let route = Route("more")

        let nodes: [Node] = [
            node("secure", text: "Password", props: ["name": "pw"]),
            node("editor", text: "Notes", props: ["name": "notes", "height": "nan"]),
            node("editor", text: "Tall", props: ["name": "tall", "height": "-20"]),
            node("search", text: "Search", props: ["name": "q", "value": "mail"]),
            node("context", children: [
                node("content", children: [node("text", text: "Hold me")]),
                node("menu", children: [node("button", text: "Delete", action: "del")]),
            ]),
            node("confirm", text: "Delete", action: "del", props: ["title": "Sure?", "yes": "Yes", "note": "Cannot undo", "role": "destructive"]),
            node("alert", text: "Erase", action: "erase", props: ["title": "Erase all?", "yes": "Erase", "note": "Cannot be undone", "role": "destructive", "cancel": "Keep"]),
            node("alert", text: "Reset", action: "reset", props: ["title": "Reset?", "yes": "Reset"]),
            node("popover", text: "Info", props: ["image": "info.circle"], children: [node("text", text: "Details")]),
            node("popover", text: "Plain", children: [node("text", text: "Details")]),
            node("empty", text: "Nothing here", props: ["image": "inbox", "note": "All caught up"], children: [node("button", text: "Reload", action: "reload")]),
            node("group", text: "Summary", children: [node("text", text: "Body")]),
            node("labeled", text: "Status", props: ["value": "Open"]),
            node("labeled", text: "Custom", children: [node("text", text: "Child")]),
            node("web-link", text: "Docs", props: ["url": "https://example.com/docs"]),
            node("web-link", text: "Bad", props: ["url": "javascript:alert(1)"]),
            node("layers", props: ["align": "topLeading"], children: [node("text", text: "Back"), node("text", text: "Front")]),
            node("shape", props: ["style": "circle", "color": "red", "width": "24", "height": "24"]),
            node("shape", props: ["style": "capsule", "color": "blue", "width": "nan", "height": "-5"]),
            node("shape", props: ["style": "ellipse", "color": "green"]),
            node("shape", props: ["style": "rounded", "color": "#112233"]),
            node("shape", props: ["style": "container", "color": "tint", "width": "48", "height": "48"]),
            node("shape", props: ["style": "concentric", "color": "green", "width": "48", "height": "48"]),
            node("shape", props: ["style": "rectangle"]),
            node("gradient", props: ["colors": "", "style": "linear", "height": "40"]),
            node("gradient", props: ["colors": "red blue", "style": "radial", "height": "40"]),
            node("gradient", props: ["colors": "mint teal", "style": "elliptical", "height": "40"]),
            node("gradient", props: ["colors": "orange purple", "style": "angular", "height": "nan"]),
            node("mesh", props: ["colors": "red orange yellow blue", "columns": "2", "rows": "2", "height": "40"]),
            node("mesh", props: ["colors": "red blue", "columns": "1", "rows": "0", "smooth": "false", "height": "40"]),
            node("clock"),
            node("countdown", props: ["value": "2099-01-01T00:00:00Z"]),
            node("countdown", props: ["value": "2000-01-01T00:00:00Z"]),
            node("countdown", props: ["value": "not-a-date"]),
            node("table", props: ["head": "true"], children: [
                node("line", children: [node("text", text: "Col A"), node("text", text: "Col B")]),
                node("line", children: [node("text", text: "1"), node("text", text: "2")]),
            ]),
            node("days", text: "Dates", props: ["name": "days", "value": "2026-11-28,2026-11-29"]),
            node("paste", props: ["name": "clip"]),
            node("reorder", action: "sort", children: [
                node("text", id: "1", text: "First"),
                node("text", id: "2", text: "Second"),
            ]),
            node("split", children: [
                node("primary", children: [node("text", text: "Left")]),
                node("secondary", children: [node("text", text: "Right")]),
            ]),
            node("fit", children: [node("text", text: "Long version"), node("text", text: "Short")]),
            node("controls", children: [node("button", text: "One", action: "a"), node("button", text: "Two", action: "b")]),
            node("form", children: [node("text", text: "Setting")]),
            node("photo", text: "Choose", props: ["name": "pic"]),
            node("code", text: "https://example.com", props: ["width": "80"]),
            node("code", text: "", props: ["width": "nan"]),
            node("audio", text: "Play", props: ["url": "/clip.mp3"]),
            node("rating", text: "Score", props: ["name": "rate", "value": "99"]),
            node("rating", text: "", props: ["name": "rate2", "value": "bad"]),
            node("avatar", text: "Ada Lovelace", props: ["url": "", "width": "48"]),
            node("avatar", text: "   ", props: ["url": "file:///etc/hosts", "width": "inf"]),
            node("chip", text: "Selected", action: "pick", props: ["selected": "true"]),
            node("chip", text: "Plain", action: "pick"),
            node("banner", text: "Heads up", props: ["image": "info.circle", "color": "orange"]),
            node("skeleton", props: ["lines": "nan"]),
            node("skeleton", props: ["lines": "30"]),
            node("signature", props: ["name": "sig", "height": "120"]),
            node("copy", text: "Copy", props: ["value": "secret"]),
            node("glass", children: [node("text", text: "Pane")]),
            node("edit"),
            node("rename"),
            node("outline", children: [
                node("outline-branch", id: "mail", text: "Mailboxes", props: ["image": "tray"], children: [
                    node("outline-branch", id: "inbox", text: "Inbox", props: ["image": "inbox"]),
                    node("outline-branch", id: "folders", text: "Folders", children: [
                        node("outline-branch", id: "work", text: "Work"),
                    ]),
                    node("text", text: "Direct Leaf"),
                ]),
                node("outline-branch", text: "Archive"),
            ]),
            node("outline"),
            node("outline-branch", text: "Standalone Leaf"),
            node("outline-branch", text: "Standalone Icon Leaf", props: ["image": "folder"]),
            node("unknown-more"),
        ]

        let coveredKinds = Set(nodes.map(\.kind))
        XCTAssertTrue(MoreElementView.kinds.isSubset(of: coveredKinds), "Missing kinds: \(MoreElementView.kinds.subtracting(coveredKinds))")

        for item in nodes {
            let view = MoreElementView(node: item, route: route, host: host).frame(width: 240, height: 120)
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Failed to render more-element kind '\(item.kind)' (\(item.text))")
        }

        func shapePixels(style: String) -> Data? {
            let item = node("shape", props: ["style": style, "color": "blue", "width": "64", "height": "64"])
            let view = MoreElementView(node: item, route: route, host: host)
                .containerShape(Circle())
            return ImageRenderer(content: view).cgImage?.dataProvider?.data as Data?
        }

        let rectPixels = shapePixels(style: "rectangle")
        let containerPixels = shapePixels(style: "container")
        let concentricPixels = shapePixels(style: "concentric")
        XCTAssertNotNil(rectPixels)
        XCTAssertNotNil(containerPixels)
        XCTAssertNotNil(concentricPixels)
        XCTAssertNotEqual(rectPixels, containerPixels)
    }

    // MARK: - AlertButton & MeshSpec

    func testAlertButtonResolvesRoleAndCancelLabel() {
        XCTAssertEqual(AlertButton.cancelLabel(""), "Cancel")
        XCTAssertEqual(AlertButton.cancelLabel("Keep"), "Keep")
        XCTAssertEqual(AlertButton.role("destructive"), .destructive)
        XCTAssertNil(AlertButton.role(""))
        XCTAssertNil(AlertButton.role("cancel"))
    }

    @MainActor
    func testMeshSpecValidatesDimensionsClampsUpperBoundAndNormalizesColors() throws {
        let theme = Theme.system

        let twoByTwo = try XCTUnwrap(MeshSpec.parse(columns: "2", rows: "2", palette: MoreElementView.gradientColors("red blue", theme: theme), smooth: "", fallback: theme.tint))
        XCTAssertEqual(twoByTwo.columns, 2)
        XCTAssertEqual(twoByTwo.rows, 2)
        XCTAssertEqual(twoByTwo.points, [
            SIMD2<Float>(0, 0), SIMD2<Float>(1, 0),
            SIMD2<Float>(0, 1), SIMD2<Float>(1, 1),
        ])
        XCTAssertEqual(twoByTwo.colors, [.red, .blue, .red, .blue])
        XCTAssertTrue(twoByTwo.smooth)

        let threeByTwo = try XCTUnwrap(MeshSpec.parse(columns: " 3 ", rows: " 2 ", palette: MoreElementView.gradientColors("red orange yellow green blue purple pink", theme: theme), smooth: "false", fallback: theme.tint))
        XCTAssertEqual(threeByTwo.columns, 3)
        XCTAssertEqual(threeByTwo.rows, 2)
        XCTAssertEqual(threeByTwo.points.count, 6)
        XCTAssertEqual(threeByTwo.points[1], SIMD2<Float>(0.5, 0))
        XCTAssertEqual(threeByTwo.colors, [.red, .orange, .yellow, .green, .blue, .purple])
        XCTAssertFalse(threeByTwo.smooth)

        let emptyColors = try XCTUnwrap(MeshSpec.parse(columns: "2", rows: "2", palette: [], smooth: "true", fallback: theme.tint))
        XCTAssertEqual(emptyColors.colors, [theme.tint, theme.tint, theme.tint, theme.tint])

        let clamped = try XCTUnwrap(MeshSpec.parse(columns: "99", rows: "40", palette: [.red], smooth: "true", fallback: theme.tint))
        XCTAssertEqual(clamped.columns, MeshSpec.maxDimension)
        XCTAssertEqual(clamped.rows, MeshSpec.maxDimension)
        XCTAssertEqual(clamped.points.count, MeshSpec.maxDimension * MeshSpec.maxDimension)
        XCTAssertEqual(clamped.colors.count, MeshSpec.maxDimension * MeshSpec.maxDimension)

        for (cols, rows) in [("1", "2"), ("2", "1"), ("0", "2"), ("-2", "2"), ("abc", "2"), ("", "2"), ("2", "")] {
            XCTAssertNil(MeshSpec.parse(columns: cols, rows: rows, palette: [.red, .blue], smooth: "true", fallback: theme.tint), "Expected nil for \(cols)x\(rows)")
        }
    }

    // MARK: - OutlineEntry & OutlineGroup

    func testOutlineEntryBuildsRecursiveTreeWithNilChildrenForLeavesAndUniqueIDs() throws {
        XCTAssertEqual(OutlineEntry.build([]), [])

        let tree = OutlineEntry.build([
            node("outline-branch", id: "root", text: "Root", children: [
                node("outline-branch", id: "leaf", text: "Leaf A"),
                node("outline-branch", id: "leaf", text: "Leaf B"),
                node("outline-branch", id: "leaf#1", text: "Explicit Hash Leaf"),
                node("outline-branch", text: "Nested", children: [
                    node("outline-branch", text: "Deep"),
                ]),
                node("text", text: "Plain child", children: [
                    node("text", text: "Ignored by outline keypath"),
                ]),
            ]),
            node("outline-branch", id: "root", text: "Duplicate Root"),
            node("outline-branch", id: "root/leaf", text: "Slash Top-Level Leaf"),
            node("outline-branch", text: "Unnamed Leaf"),
            node("outline-branch", id: "#3", text: "Explicit Position-Shaped ID"),
        ])

        XCTAssertEqual(tree.map(\.id), [
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 1)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root/leaf"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .position(3), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("#3"), occurrence: 0)]),
        ])
        XCTAssertNil(tree[1].children, "Empty outline-branch must have nil children so OutlineGroup draws a leaf")
        XCTAssertNil(tree[2].children)
        XCTAssertNil(tree[3].children)
        XCTAssertNil(tree[4].children)

        let firstChildren = try XCTUnwrap(tree[0].children)
        XCTAssertEqual(firstChildren.map(\.id), [
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .id("leaf"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .id("leaf"), occurrence: 1)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .id("leaf#1"), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .position(3), occurrence: 0)]),
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .position(4), occurrence: 0)]),
        ])
        XCTAssertNil(firstChildren[0].children)
        XCTAssertNil(firstChildren[1].children)
        XCTAssertNil(firstChildren[2].children)
        XCTAssertNil(firstChildren[4].children, "Non-outline-branch nodes must remain leaves in OutlineGroup")

        let deepChildren = try XCTUnwrap(firstChildren[3].children)
        XCTAssertEqual(deepChildren.map(\.id), [
            OutlineEntry.PathID(steps: [.init(key: .id("root"), occurrence: 0), .init(key: .position(3), occurrence: 0), .init(key: .position(0), occurrence: 0)]),
        ])
        XCTAssertNil(deepChildren[0].children)

        // All IDs across the flattened tree are unique even with '/', '#1', duplicates, and unnamed siblings.
        func collect(_ entries: [OutlineEntry]) -> [OutlineEntry.PathID] {
            entries.flatMap { [$0.id] + ($0.children.map(collect) ?? []) }
        }
        let allIDs = collect(tree)
        XCTAssertEqual(Set(allIDs).count, allIDs.count)
    }

    #if os(macOS)
    @MainActor
    func testOutlineGroupRendersStandaloneAndInsideListInWindow() {
        let host = makeHost()
        let route = Route("outline")
        let outlineNode = node("outline", children: [
            node("outline-branch", id: "boxes", text: "Mailboxes", props: ["image": "tray"], children: [
                node("outline-branch", id: "inbox", text: "Inbox", props: ["image": "inbox", "with": "color tint"]),
                node("outline-branch", id: "folders", text: "Folders", children: [
                    node("outline-branch", id: "work", text: "Work"),
                ]),
            ]),
            node("outline-branch", id: "archive", text: "Archive", props: ["image": "archive"]),
        ])

        let (standaloneWindow, standaloneHosting) = hostInWindow(
            MoreElementView(node: outlineNode, route: route, host: host),
            width: 260,
            height: 200,
            fixedHeight: true
        )
        defer { standaloneWindow.orderOut(nil) }
        XCTAssertGreaterThan(standaloneHosting.fittingSize.height, 0)

        let listNode = node("list", children: [outlineNode])
        let (listWindow, listHosting) = hostInWindow(
            NodeView(node: listNode, route: route, host: host),
            width: 260,
            height: 200,
            fixedHeight: true
        )
        defer { listWindow.orderOut(nil) }
        XCTAssertGreaterThan(listHosting.fittingSize.height, 0)
    }
    #endif

    // MARK: - Helpers

    @MainActor
    private func makeHost(server: URL? = nil) -> AppHost {
        let host = AppHost(
            engine: FakeEngine(),
            root: Route("more"),
            views: Screens(),
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
        if let server {
            host.site = HybridSite(server: server, data: .nonPersistent(), outside: { _ in })
        }
        return host
    }

    private func node(
        _ kind: String,
        id: String = "",
        text: String = "",
        action: String = "",
        params: [String: String] = [:],
        args: [String: String] = [:],
        props: [String: String] = [:],
        children: [Node] = []
    ) -> Node {
        Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
    }

    private func makePNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())

        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }
}
