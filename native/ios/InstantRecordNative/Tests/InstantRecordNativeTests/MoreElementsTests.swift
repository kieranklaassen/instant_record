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
            node("confirm", text: "Quiet Delete", action: "del", props: ["title": "Sure?", "yes": "Yes", "suppress": "skip_delete", "suppress_label": "Don't ask again"]),
            node("alert", text: "Erase", action: "erase", props: ["title": "Erase all?", "yes": "Erase", "note": "Cannot be undone", "role": "destructive", "cancel": "Keep"]),
            node("alert", text: "Reset", action: "reset", props: ["title": "Reset?", "yes": "Reset", "suppress": "skip_reset"]),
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
            node("split-navigation", props: ["visibility": "all"], children: [
                node("split-sidebar", children: [node("text", text: "Sidebar")]),
                node("split-content", children: [node("text", text: "Middle")]),
                node("split-detail", children: [node("text", text: "Detail")]),
            ]),
            node("split-navigation", children: [
                node("split-sidebar", children: [node("text", text: "Two Sidebar")]),
                node("split-detail", children: [node("text", text: "Two Detail")]),
            ]),
            node("split-navigation"),
            node("split-sidebar", children: [node("text", text: "Standalone Sidebar")]),
            node("split-content", children: [node("text", text: "Standalone Content")]),
            node("split-detail", children: [node("text", text: "Standalone Detail")]),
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

    @MainActor
    func testSplitNavigationAndDialogSuppressionHostSafelyInWindow() {
        let host = makeHost()
        let route = Route("split")
        host.locals.of(route).declare("skip_delete true")

        let split3 = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", props: ["with": "navigation-split-view-column-width - 180 -"], children: [node("text", text: "Sidebar")]),
            node("split-content", children: [node("text", text: "Middle")]),
            node("split-detail", children: [
                node("alert", text: "Erase", action: "erase", props: ["title": "Erase?", "yes": "Erase", "suppress": "skip_delete", "suppress_label": "Don't ask again"]),
                node("confirm", text: "Delete", action: "delete", props: ["title": "Delete?", "yes": "Delete", "suppress": "skip_delete"]),
            ]),
        ])

        let (window, hosting) = hostInWindow(
            MoreElementView(node: split3, route: route, host: host),
            width: 640,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)

        let split2 = node("split-navigation", props: ["visibility": "double"], children: [
            node("split-sidebar", children: [node("text", text: "Sidebar")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        let (window2, hosting2) = hostInWindow(
            MoreElementView(node: split2, route: route, host: host),
            width: 480,
            height: 280,
            fixedHeight: true
        )
        defer { window2.orderOut(nil) }
        XCTAssertGreaterThan(hosting2.fittingSize.width, 0)
    }
    #endif

    // MARK: - SplitNavigation & DialogSuppression Helpers

    @MainActor
    func testSplitNavigationAndDialogSuppressionHelpers() {
        XCTAssertEqual(SplitNavigation.visibility(""), .automatic)
        XCTAssertEqual(SplitNavigation.visibility("automatic"), .automatic)
        XCTAssertEqual(SplitNavigation.visibility("all"), .all)
        XCTAssertEqual(SplitNavigation.visibility("  double  "), .doubleColumn)
        XCTAssertEqual(SplitNavigation.visibility("doubleColumn"), .doubleColumn)
        XCTAssertEqual(SplitNavigation.visibility("detail"), .detailOnly)
        XCTAssertEqual(SplitNavigation.visibility("detailOnly"), .detailOnly)
        XCTAssertEqual(SplitNavigation.visibility("unknown"), .automatic)

        let twoCol = node("split-navigation", children: [
            node("split-sidebar", children: [node("text", text: "Side")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        let threeCol = node("split-navigation", children: [
            node("split-sidebar", children: [node("text", text: "Side")]),
            node("split-content", children: [node("text", text: "Middle")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        XCTAssertFalse(SplitNavigation.hasContentColumn(twoCol))
        XCTAssertTrue(SplitNavigation.hasContentColumn(threeCol))

        XCTAssertEqual(DialogSuppression.key("skip_delete"), "skip_delete")
        XCTAssertEqual(DialogSuppression.key("  skip_delete  "), "skip_delete")
        XCTAssertNil(DialogSuppression.key(""))
        XCTAssertNil(DialogSuppression.key("  \n "))
        XCTAssertEqual(DialogSuppression.label("Don't ask again"), "Don't ask again")
        XCTAssertNil(DialogSuppression.label(""))
        XCTAssertNil(DialogSuppression.label("   "))

        let host = makeHost()
        let route = Route("alerts")
        let unsuppressed = node("alert", text: "Erase", action: "erase", props: ["title": "Erase?", "yes": "Erase"])
        let suppressible = node("alert", text: "Erase", action: "erase", props: ["title": "Erase?", "yes": "Erase", "suppress": "skip_erase"])
        XCTAssertFalse(DialogSuppression.isSuppressed(unsuppressed, on: route, host: host))
        XCTAssertFalse(DialogSuppression.isSuppressed(suppressible, on: route, host: host))

        host.write("true", to: "skip_erase", on: route, moving: false)
        XCTAssertFalse(DialogSuppression.isSuppressed(unsuppressed, on: route, host: host))
        XCTAssertTrue(DialogSuppression.isSuppressed(suppressible, on: route, host: host))

        host.write("false", to: "skip_erase", on: route, moving: false)
        XCTAssertFalse(DialogSuppression.isSuppressed(suppressible, on: route, host: host))

        // F5: single full-bleed column child stays unwrapped; multiple or non-full-bleed children wrap in VStack.
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([]))
        for fullBleedKind in ["list", "scroll", "form", "empty", "navigation", "split", "split-navigation", "swift", "web"] {
            XCTAssertTrue(SplitNavigation.shouldUnwrapColumnChildren([node(fullBleedKind)]), "Single \(fullBleedKind) should remain unwrapped")
        }
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([node("text", text: "Single")]))
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([node("text", text: "One"), node("text", text: "Two")]))
        XCTAssertFalse(SplitNavigation.shouldUnwrapColumnChildren([node("list"), node("text", text: "Footer")]))
    }

    #if os(macOS)
    private final class SplitScreenEngine: Engine {
        private let base = FakeEngine()
        private let lock = NSLock()
        private var screens: [String: String] = [:]

        var calls: [String] {
            get { base.calls }
            set { base.calls = newValue }
        }

        func serve(_ screen: String, json: String) {
            lock.withLock { screens[screen] = json }
        }

        func boot(database: String) -> Bool { base.boot(database: database) }
        func open(database: String) -> Bool { base.open(database: database) }
        func notice() -> String { base.notice() }
        func error() -> String { base.error() }
        func onExchange(_ answer: @escaping (String) -> String) { base.onExchange(answer) }

        func call(_ entry: String, _ input: String) -> String? {
            let fallback = base.call(entry, input)
            guard entry == "render",
                  let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any],
                  let screen = object["screen"] as? String,
                  let custom = lock.withLock({ screens[screen] }) else {
                return fallback
            }
            return custom
        }
    }

    private struct SplitOpensProbe: View {
        @Environment(\.opens) private var opens
        let capture: (Opens) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture(opens) }
                .task { capture(opens) }
        }
    }

    private struct SplitDismissProbe: View {
        @Environment(\.dismiss) private var dismiss
        let capture: (@escaping @MainActor () -> Void) -> Void

        var body: some View {
            Color.clear
                .frame(width: 10, height: 10)
                .onAppear { capture { dismiss() } }
        }
    }

    private static func jsonNode(
        _ kind: String,
        text: String = "",
        props: [String: String] = [:],
        _ children: [String] = []
    ) -> String {
        let encodedProps = String(decoding: (try? JSONSerialization.data(withJSONObject: props, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        let quoted = [kind, text].map {
            String(decoding: (try? JSONSerialization.data(withJSONObject: [$0])) ?? Data(), as: UTF8.self).dropFirst().dropLast()
        }
        return "{\"kind\":\(quoted[0]),\"id\":\"\",\"text\":\(quoted[1]),\"action\":\"\",\"params\":{},\"args\":{},\"props\":\(encodedProps),\"children\":[\(children.joined(separator: ","))]}"
    }

    private static func splitScreenJSON(
        sidebarProbe: String? = nil,
        contentProbe: String? = nil,
        detailProbe: String? = nil
    ) -> String {
        let sidebarChild = sidebarProbe.map { [jsonNode("swift", text: $0)] } ?? [jsonNode("text", text: "Sidebar")]
        let detailChild = detailProbe.map { [jsonNode("swift", text: $0)] } ?? [jsonNode("text", text: "Detail")]
        var columns = [jsonNode("split-sidebar", sidebarChild)]
        if let contentProbe {
            columns.append(jsonNode("split-content", [jsonNode("swift", text: contentProbe)]))
        }
        columns.append(jsonNode("split-detail", detailChild))
        return jsonNode("screen", [
            jsonNode("split-navigation", props: ["visibility": "all"], columns),
        ])
    }

    @MainActor
    private func makeSplitHost(engine: SplitScreenEngine, views: Screens = Screens(), root: Route = Route("home")) -> AppHost {
        AppHost(
            engine: engine,
            root: root,
            views: views,
            store: { route in AppHost.Store(database: "/tmp/\(route.screen).sqlite3", endpoint: "http://example.test/\(route.screen)") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    @MainActor
    private func pump(_ host: AppHost, rounds: Int = 6) {
        for _ in 0..<rounds {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.settle()
        }
    }

    @MainActor
    func testSplitNavigationPushesPopAndDisappearTrackVisitedRoutesAndOpenActions() throws {
        let engine = SplitScreenEngine()
        engine.serve("home", json: Self.splitScreenJSON(sidebarProbe: "SidebarProbe", detailProbe: "DetailProbe"))
        engine.serve("thread", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Thread"], [Self.jsonNode("swift", text: "DismissProbe")]),
        ]))
        engine.serve("other", json: Self.jsonNode("screen", [
            Self.jsonNode("navigation", props: ["title": "Other"], [Self.jsonNode("text", text: "Plain")]),
        ]))

        var sidebarOpens: Opens?
        var detailOpens: Opens?
        var dismissDestination: (@MainActor () -> Void)?
        var views = Screens()
        views.register("SidebarProbe") { _, _ in SplitOpensProbe { sidebarOpens = $0 } }
        views.register("DetailProbe") { _, _ in SplitOpensProbe { detailOpens = $0 } }
        views.register("DismissProbe") { _, _ in SplitDismissProbe { dismissDestination = $0 } }

        let host = makeSplitHost(engine: engine, views: views)
        host.start()
        host.settle()

        let (window, _) = hostInWindow(AppView(host: host), width: 640, height: 420, fixedHeight: true)
        defer { window.orderOut(nil) }
        pump(host)

        let pushedFromDetail = Route("thread", ["id": "1"])
        let detail = try XCTUnwrap(detailOpens, "detail column should expose overridden Opens")
        engine.calls = []
        try XCTUnwrap(detail.push)(pushedFromDetail)
        pump(host)

        XCTAssertNotNil(host.screens[pushedFromDetail], "pushing from detail must register and draw the route")
        XCTAssertTrue(engine.calls.contains("action thread id=1 open"), "pushing must invoke open: \(engine.calls)")
        XCTAssertEqual([], host.path, "SplitNavigation push must stay inside its managed column stack")

        // Sheet opening continues to work through preserved outer Opens.
        let compose = Route("compose")
        try XCTUnwrap(detail.sheet)(compose)
        pump(host)
        XCTAssertEqual(compose, host.sheet)
        host.sheet = nil
        pump(host)

        // Popping via dismiss clears the visited route from AppHost.
        let pop = try XCTUnwrap(dismissDestination, "pushed destination should mount DismissProbe")
        pop()
        pump(host, rounds: 8)
        XCTAssertNil(host.screens[pushedFromDetail], "popping from SplitNavigation must evict visited route")

        // Pushing from sidebar also opens and registers in the detail stack, then clears on disappear.
        let pushedFromSidebar = Route("thread", ["id": "2"])
        let sidebar = try XCTUnwrap(sidebarOpens, "sidebar column should expose overridden Opens")
        engine.calls = []
        try XCTUnwrap(sidebar.push)(pushedFromSidebar)
        pump(host)
        XCTAssertNotNil(host.screens[pushedFromSidebar])
        XCTAssertTrue(engine.calls.contains("action thread id=2 open"), "sidebar push must invoke open: \(engine.calls)")

        host.replace(with: Route("other"))
        pump(host, rounds: 8)
        engine.calls = []
        host.perform("ping", on: host.root)
        pump(host)
        XCTAssertNil(host.screens[pushedFromSidebar], "replacing root split-navigation must clear visited routes on disappear")
        XCTAssertFalse(engine.calls.contains("render thread id=2"), "evicted split route must stop rendering: \(engine.calls)")
    }

    @MainActor
    func testRootSplitNavigationAbsorbsDeepLinksAndInitialHostPath() throws {
        let engine = SplitScreenEngine()
        engine.serve("home", json: Self.splitScreenJSON(detailProbe: "DetailProbe"))

        var views = Screens()
        views.register("DetailProbe") { _, _ in Text("Detail") }

        // Initial non-empty host.path is absorbed on mount.
        let initialHost = makeSplitHost(engine: engine, views: views)
        initialHost.start()
        initialHost.settle()

        let initialLink = Route("thread", ["id": "42"])
        initialHost.go(to: initialLink)
        XCTAssertEqual([initialLink], initialHost.path)

        let (initialWindow, _) = hostInWindow(AppView(host: initialHost), width: 640, height: 420, fixedHeight: true)
        defer { initialWindow.orderOut(nil) }
        pump(initialHost)

        XCTAssertEqual([], initialHost.path, "root split-navigation must absorb initial host.path")
        XCTAssertNotNil(initialHost.screens[initialLink], "absorbed initial deep link must stay drawn")

        // Subsequent deep link while mounted absorbs host.path and fires open with from=link once.
        let liveLink = Route("thread", ["id": "99"])
        engine.calls = []
        initialHost.go(to: liveLink)
        pump(initialHost)

        XCTAssertEqual([], initialHost.path)
        XCTAssertNotNil(initialHost.screens[liveLink])
        XCTAssertNil(initialHost.screens[initialLink], "replacing detail path with deep link evicts previous route")
        XCTAssertEqual(engine.calls.filter { $0.hasPrefix("action thread id=99 open") }, ["action thread id=99 open from=link"])
    }

    @MainActor
    func testSplitTokensAndDestinationTrackerManageLifecycleAndPreserveOuterReplace() {
        let engine = SplitScreenEngine()
        let host = makeSplitHost(engine: engine)
        host.start()
        host.settle()

        let tokens = SplitTokens()
        let first = Route("thread", ["id": "10"])
        let second = Route("thread", ["id": "11"])
        let tracker = tokens.tracker(for: "split-sidebar")
        let instance = UUID()

        engine.calls = []
        tracker.enter(instance, route: first, on: host)
        host.settle()
        XCTAssertNotNil(host.screens[first])
        XCTAssertTrue(engine.calls.contains("action thread id=10 open"), "\(engine.calls)")

        engine.calls = []
        tracker.replace(instance, with: second, on: host)
        host.settle()
        XCTAssertNil(host.screens[first])
        XCTAssertNotNil(host.screens[second])
        XCTAssertTrue(engine.calls.contains("action thread id=11 open"), "\(engine.calls)")

        tracker.leave(instance, on: host)
        host.settle()
        XCTAssertNil(host.screens[second])

        // Re-entering with opening: false restores host.screens without re-firing open.
        engine.calls = []
        tracker.enter(instance, route: second, on: host, opening: false)
        host.settle()
        XCTAssertNotNil(host.screens[second])
        XCTAssertFalse(engine.calls.contains("action thread id=11 open"), "\(engine.calls)")

        tracker.leave(instance, on: host)
        host.settle()
        XCTAssertNil(host.screens[second])

        // Live SplitColumnDestination re-appearing after onDisappear (e.g. tab switch)
        // restores host.screens without re-firing perform("open").
        final class TabDriver: ObservableObject {
            @Published var route: Route
            @Published var tab = 0

            init(route: Route) { self.route = route }
        }
        struct TabbedDestinationHost: View {
            @ObservedObject var driver: TabDriver
            let host: AppHost
            let tracker: SplitTokens.DestinationTracker

            var body: some View {
                TabView(selection: $driver.tab) {
                    SplitColumnDestination(route: driver.route, host: host, tracker: tracker)
                        .tabItem { Text("One") }
                        .tag(0)
                    Text("Other")
                        .tabItem { Text("Two") }
                        .tag(1)
                }
            }
        }
        let reenterRoute = Route("thread", ["id": "13"])
        let reenterTracker = tokens.tracker(for: "split-reenter")
        let driver = TabDriver(route: reenterRoute)
        engine.calls = []
        let (reenterWindow, _) = hostInWindow(
            TabbedDestinationHost(driver: driver, host: host, tracker: reenterTracker),
            width: 320,
            height: 200,
            fixedHeight: true
        )
        defer { reenterWindow.orderOut(nil) }
        pump(host)
        XCTAssertEqual(reenterTracker.routes, [reenterRoute])
        XCTAssertNotNil(host.screens[reenterRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=13 open" }.count, 1)

        // Switch away (triggers onDisappear) then switch back (triggers onAppear on the same destination).
        engine.calls = []
        driver.tab = 1
        pump(host)
        XCTAssertEqual(reenterTracker.routes, [], "switching away must trigger onDisappear")
        driver.tab = 0
        pump(host)
        XCTAssertEqual(reenterTracker.routes, [reenterRoute])
        XCTAssertNotNil(host.screens[reenterRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=13 open" }.count, 0, "\(engine.calls)")

        // Changing route on the same mounted destination still opens the new route once.
        let changedRoute = Route("thread", ["id": "14"])
        engine.calls = []
        driver.route = changedRoute
        pump(host)
        XCTAssertNotNil(host.screens[changedRoute])
        XCTAssertEqual(engine.calls.filter { $0 == "action thread id=14 open" }.count, 1, "\(engine.calls)")

        // Removing a column clears its tracked destinations.
        let contentRoute = Route("thread", ["id": "12"])
        let contentTracker = tokens.tracker(for: "split-content")
        contentTracker.enter(UUID(), route: contentRoute, on: host)
        host.settle()
        XCTAssertNotNil(host.screens[contentRoute])

        tokens.clearColumn("split-content", from: host)
        host.settle()
        XCTAssertNil(host.screens[contentRoute])

        // Preserves outer Opens.sheet and Opens.replace (e.g., inside a sheet).
        var replaced: Route?
        var sheeted: Route?
        var captured: Opens?
        var views = Screens()
        views.register("Probe") { _, _ in SplitOpensProbe { captured = $0 } }
        let sheetHost = makeSplitHost(engine: engine, views: views)
        sheetHost.start()
        sheetHost.settle()

        let splitNode = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", children: [node("swift", text: "Probe")]),
            node("split-detail", children: [node("text", text: "Detail")]),
        ])
        let (window, _) = hostInWindow(
            SplitNavigation(node: splitNode, route: sheetHost.root, host: sheetHost)
                .environment(\.opens, Opens(push: { _ in }, sheet: { sheeted = $0 }, replace: { replaced = $0 })),
            width: 520,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        pump(sheetHost)

        let target = Route("compose")
        captured?.sheet?(target)
        captured?.replace?(target)
        XCTAssertEqual(sheeted, target)
        XCTAssertEqual(replaced, target)
    }

    @MainActor
    func testSplitColumnWrapsMultipleChildrenSoStylesApplyToContainerOnce() throws {
        let host = makeHost()
        let route = Route("split")

        let styledMulti = node("split-detail", props: ["with": "padding 12\nbackground blue"], children: [
            node("text", text: "First"),
            node("text", text: "Second"),
        ])
        let expectedWrapped = VStack(alignment: .leading, spacing: 8) {
            NodeView(node: node("text", text: "First"), route: route, host: host)
            NodeView(node: node("text", text: "Second"), route: route, host: host)
        }
        .padding(12)
        .background(Color.blue)

        func renderColumn<V: View>(_ view: V) -> Data? {
            let canvas = view
                .frame(width: 180, height: 100, alignment: .topLeading)
                .background(Color.white)
                .environment(\.theme, .system)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 1
            return renderer.cgImage?.dataProvider?.data as Data?
        }

        let actualPixels = try XCTUnwrap(renderColumn(NodeView(node: styledMulti, route: route, host: host)))
        let expectedPixels = try XCTUnwrap(renderColumn(expectedWrapped))
        XCTAssertEqual(actualPixels, expectedPixels, "Multi-child split column must wrap children in VStack so column styles apply once to the container")

        // Single full-bleed child (List) renders cleanly unwrapped inside a hosted SplitNavigation.
        let sidebarList = node("split-navigation", props: ["visibility": "all"], children: [
            node("split-sidebar", children: [
                node("list", children: [node("row", id: "r1", children: [node("text", text: "Inbox")])]),
            ]),
            node("split-detail", children: [node("text", text: "Body")]),
        ])
        let (window, hosting) = hostInWindow(
            MoreElementView(node: sidebarList, route: route, host: host),
            width: 520,
            height: 320,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }
        XCTAssertGreaterThan(hosting.fittingSize.width, 0)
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
