import Accessibility
import Foundation
import SceneKit
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class ElementsTests: XCTestCase {
    // MARK: - Day

    func testDayParsesAndFormatsAcrossTimeZones() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let newYork = TimeZone(identifier: "America/New_York")!

        let parsedUTC = Day.date("2026-07-04", zone: utc)
        XCTAssertNotNil(parsedUTC)
        XCTAssertEqual(Day.written(parsedUTC!, zone: utc), "2026-07-04")
        XCTAssertEqual(Day.written(parsedUTC!, zone: newYork), "2026-07-03")
        XCTAssertEqual(Day.written(parsedUTC!, zone: tokyo), "2026-07-04")

        let parsedTokyo = Day.date("2026-07-04", zone: tokyo)
        XCTAssertNotNil(parsedTokyo)
        XCTAssertEqual(Day.written(parsedTokyo!, zone: tokyo), "2026-07-04")
        XCTAssertEqual(Day.written(parsedTokyo!, zone: utc), "2026-07-03")

        XCTAssertEqual(Day.written(parsedUTC!, zone: utc), "2026-07-04")
        XCTAssertEqual(Day.date("2024-02-29", zone: utc).map { Day.written($0, zone: utc) }, "2024-02-29")

        // DST spring-forward days that skip local midnight must still parse and round-trip.
        for (identifier, day) in [
            ("America/Havana", "2026-03-08"),
            ("America/Santiago", "2026-09-06"),
            ("Asia/Beirut", "2026-03-29"),
        ] {
            let zone = TimeZone(identifier: identifier)!
            let parsed = Day.date(day, zone: zone)
            XCTAssertNotNil(parsed, "Expected valid DST midnight-transition date for \(identifier) \(day)")
            if let parsed {
                XCTAssertEqual(Day.written(parsed, zone: zone), day)
            }
        }
    }

    func testDayRejectsInvalidDateStrings() {
        let utc = TimeZone(secondsFromGMT: 0)!
        for bad in ["", "not-a-date", "2026-13-01", "2026-02-30", "2025-02-29", "07/04/2026", "2026-07-04T12:00:00Z"] {
            XCTAssertNil(Day.date(bad, zone: utc), "Expected nil for \(bad)")
        }
    }

    func testDayIsThreadSafeUnderConcurrentTimeZoneSwitches() async {
        let zones = [
            TimeZone(secondsFromGMT: 0)!,
            TimeZone(secondsFromGMT: -5 * 3600)!,
            TimeZone(secondsFromGMT: 9 * 3600)!,
        ]
        await withTaskGroup(of: Bool.self) { group in
            for idx in 0..<60 {
                let zone = zones[idx % zones.count]
                group.addTask {
                    guard let date = Day.date("2026-03-15", zone: zone) else { return false }
                    return Day.written(date, zone: zone) == "2026-03-15"
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }

    // MARK: - Color(hex:) & Color.hex

    func testColorHexRoundtripsAndRejectsInvalidInputs() {
        for hex in ["#000000", "#FFFFFF", "#FF0000", "#00FF00", "#0000FF", "#123456", "#ABCDEF"] {
            let color = Color(hex: hex)
            XCTAssertNotNil(color, "Expected valid color for \(hex)")
            XCTAssertEqual(color?.hex, hex)
        }

        XCTAssertEqual(Color(hex: "#abcdef")?.hex, "#ABCDEF")

        for bad in ["", "123456", "#fff", "#12345", "#1234567", "#12345678", "#GGGGGG", "red"] {
            XCTAssertNil(Color(hex: bad), "Expected nil for \(bad)")
        }
    }

    func testColorHexClampsNonFiniteAndOutOfRangeComponentsSafely() {
        XCTAssertEqual(Color(red: .nan, green: .nan, blue: .nan).hex, "#000000")
        XCTAssertEqual(Color(red: .infinity, green: -.infinity, blue: 0.5).hex, "#FF0080")
        XCTAssertEqual(Color(red: 1.5, green: -0.5, blue: 0.0).hex, "#FF0000")
    }

    // MARK: - URL.web

    func testURLWebAcceptsHTTPAndHTTPSAndRejectsUnsafeSchemes() {
        XCTAssertEqual(URL(string: "http://example.com")?.web?.absoluteString, "http://example.com")
        XCTAssertEqual(URL(string: "https://example.com/path?q=1")?.web?.absoluteString, "https://example.com/path?q=1")
        XCTAssertEqual(URL(string: "HTTPS://example.com/upper")?.web?.absoluteString, "HTTPS://example.com/upper")
        XCTAssertEqual(URL(string: "HTTP://example.com/upper")?.web?.absoluteString, "HTTP://example.com/upper")

        for rejected in [
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,<script>alert(1)</script>",
            "ftp://example.com/file",
            "mailto:test@example.com",
            "tel:12345",
            "instant-record://app/orders",
            "/relative/path",
            "http:",
            "https:",
            "http://",
            "https://",
            "https:///path-only",
        ] {
            XCTAssertNil(URL(string: rejected)?.web, "Expected nil for \(rejected)")
        }
        XCTAssertNil(URL(string: "")?.web)

        let base = URL(string: "https://example.com/app/")!
        XCTAssertEqual(URL.web("  /images/logo.png  ", relativeTo: base)?.absoluteString, "https://example.com/images/logo.png")
        XCTAssertEqual(URL.web("  https://cdn.example.com/a.png\n")?.absoluteString, "https://cdn.example.com/a.png")
        XCTAssertNil(URL.web("   ", relativeTo: base))
        XCTAssertNil(URL.web("/images/logo.png", relativeTo: nil))
        XCTAssertNil(URL.web("/images/logo.png", relativeTo: URL(string: "file:///tmp/")!))
        XCTAssertNil(URL.web("http:///no-host", relativeTo: base))
    }

    func testURLWebAcceptsValidHTTPHTTPSIPv6PortsRelativeAndUTF8() {
        let base = URL(string: "https://example.com/app/")!

        for valid in [
            "http://example.com",
            "https://example.com/path?q=1#top",
            "HTTPS://example.com/upper",
            "HTTP://example.com/upper",
            "HtTpS://example.com/mixed",
            "http://[::1]:3000/path",
            "https://[2001:db8::1]/path",
            "https://[::1]/",
            "http://127.0.0.1:8080/api",
            "https://example.com:1/min-port",
            "https://example.com:80/explicit-http",
            "https://example.com:443/explicit-https",
            "https://example.com:8443/custom",
            "https://example.com:65535/max-port",
            "https://example.com/@team/profile",
            "https://example.com/a:b?c:d#e:f",
            "https://example.com/a%20b?x=1%262&p=50%25#sec%231",
            "https://example.com/caf%C3%A9",
        ] {
            XCTAssertEqual(URL(string: valid)?.web?.absoluteString, valid, "Expected valid URL.web for \(valid)")
            XCTAssertEqual(URL.web(valid)?.absoluteString, valid, "Expected valid URL.web(_:) for \(valid)")
        }

        XCTAssertEqual(
            URL.web(" \t\r\nhttps://cdn.example.com/a.png\r\n\t ")?.absoluteString,
            "https://cdn.example.com/a.png"
        )
        XCTAssertEqual(
            URL.web(" \t/images/logo.png\r\n ", relativeTo: base)?.absoluteString,
            "https://example.com/images/logo.png"
        )
        XCTAssertEqual(
            URL.web("sub/page?q=1#frag", relativeTo: base)?.absoluteString,
            "https://example.com/app/sub/page?q=1#frag"
        )
        XCTAssertEqual(
            URL.web("?page=2", relativeTo: base)?.absoluteString,
            "https://example.com/app/?page=2"
        )
        XCTAssertEqual(
            URL.web("//cdn.example.com/a.png", relativeTo: base)?.absoluteString,
            "https://cdn.example.com/a.png"
        )
        XCTAssertEqual(
            URL.web("https://example.com/café?q=naïve#top")?.absoluteString,
            "https://example.com/caf%C3%A9?q=na%C3%AFve#top"
        )
        XCTAssertEqual(
            URL.web("/café/naïve?q=日本語", relativeTo: base)?.absoluteString,
            "https://example.com/caf%C3%A9/na%C3%AFve?q=%E6%97%A5%E6%9C%AC%E8%AA%9E"
        )
        XCTAssertEqual(
            URL.web("https://example.com/café?q=a%20b")?.absoluteString,
            "https://example.com/caf%C3%A9?q=a%20b"
        )
    }

    func testURLWebRejectsInvalidPortsHostsUserinfoAndBadBases() {
        let base = URL(string: "https://example.com/app/")!

        let rejected = [
            "http://localhost:0",
            "https://example.com:0/path",
            "https://example.com:65536/path",
            "https://example.com:99999/path",
            "https://example.com:9223372036854775808/",
            "https://example.com:/path",
            "https://example.com:",
            "https://[::1]:/path",
            "https://app.test%2F/path",
            "https://app.test%40evil.test/path",
            "https://%61pp.test/path",
            "https://caf%C3%A9.test/path",
            "http://[bad]/path",
            "http://[127.0.0.1]/path",
            "https://user@example.com/path",
            "https://user:pass@example.com/path",
            "https://@example.com/path",
            "https://:@example.com/path",
        ]
        for bad in rejected {
            XCTAssertNil(URL(string: bad)?.web, "Expected URL.web nil for \(bad)")
            XCTAssertNil(URL.web(bad), "Expected URL.web(_:) nil for \(bad)")
            XCTAssertNil(URL.web(bad, relativeTo: base), "Expected URL.web(_:relativeTo:) nil for \(bad)")
        }

        XCTAssertNil(URL.web("https://example.com:bad/path"))
        let malformedPortURL = URL(dataRepresentation: Data("https://example.com:bad/path".utf8), relativeTo: nil)!
        XCTAssertNil(malformedPortURL.web)
        XCTAssertNil(URL.web("https://café.example.com/path"))
        XCTAssertNil(URL.web("//user:pass@cdn.example.com/a.png", relativeTo: base))
        XCTAssertNil(URL.web("//cdn.example.com:0/a.png", relativeTo: base))
        XCTAssertNil(URL.web("//cdn.example.com:/a.png", relativeTo: base))
        XCTAssertNil(URL.web("http:relative/path", relativeTo: base))
        XCTAssertNil(URL.web("https:relative/path", relativeTo: base))
        XCTAssertNil(URL.web("//cdn.example.com/a.png", relativeTo: nil))

        for badBase in [
            URL(string: "file:///tmp/")!,
            URL(string: "https://user:pass@example.com/app/")!,
            URL(string: "https://example.com:0/app/")!,
            URL(string: "https://example.com:/app/")!,
        ] {
            XCTAssertNil(URL.web("/images/logo.png", relativeTo: badBase), "Expected nil for relative path with bad base \(badBase)")
            XCTAssertNil(URL.web("//cdn.example.com/a.png", relativeTo: badBase), "Expected nil for scheme-relative URL with bad base \(badBase)")
        }
    }

    func testURLWebRejectsNonASCIIWhitespaceControlsBackslashesAndInvalidPercentEscapes() {
        let base = URL(string: "https://example.com/app/")!

        let rejectedRaw = [
            "",
            " \t\r\n ",
            "\u{00A0}https://example.com/a",
            "https://example.com/a\u{00A0}",
            "https://example.com/a\u{00A0}b",
            "\u{2028}https://example.com/a",
            "https://example.com/a\u{2028}",
            "https://example.com/a\u{2029}b",
            "https://example.com/a\u{3000}b",
            "\u{0085}https://example.com/a",
            "https://example.com/a\u{0080}b",
            "https://example.com/a\u{009F}b",
            "\u{000B}https://example.com/a",
            "\u{000C}https://example.com/a",
            "https://example.com/a\0b",
            "https://example.com/a\u{0007}b",
            "https://example.com/a\tb",
            "https://example.com/a\nb",
            "https://example.com/a\rb",
            "https://example.com/a\u{001F}b",
            "https://example.com/a\u{007F}b",
            "https://example.com/a b",
            "https://example.com/a \u{0301}",
            "https://example.com\\path",
            "https://example.com/a\\b",
            "https://example.com/a\\\u{0301}b",
            "/a\\b",
            "https://example.com/a%ZZb",
            "https://example.com/a%",
            "https://example.com/a%2",
            "https://example.com/a%2Gb",
        ]
        for bad in rejectedRaw {
            XCTAssertNil(URL.web(bad), "Expected nil for \(bad.debugDescription)")
            XCTAssertNil(URL.web(bad, relativeTo: base), "Expected nil with base for \(bad.debugDescription)")
        }

        let rejectedPercentEscapes = [
            "https://example.com/a%00b",
            "https://example.com/a%09b",
            "https://example.com/a%0Ab",
            "https://example.com/a%0Db",
            "https://example.com/a%1Fb",
            "https://example.com/a%7Fb",
            "https://example.com/a%C2%85b",
            "https://example.com/a%FFb",
        ]
        for bad in rejectedPercentEscapes {
            XCTAssertNil(URL(string: bad)?.web, "Expected URL.web nil for \(bad)")
            XCTAssertNil(URL.web(bad), "Expected URL.web(_:) nil for \(bad)")
            XCTAssertNil(URL.web(bad, relativeTo: base), "Expected URL.web(_:relativeTo:) nil for \(bad)")
        }
    }

    // MARK: - ElementView.written

    func testElementViewWrittenFormatsIntegersFloatsAndLargeNumbers() {
        XCTAssertEqual(ElementView.written(0), "0")
        XCTAssertEqual(ElementView.written(-0.0), "0")
        XCTAssertEqual(ElementView.written(42), "42")
        XCTAssertEqual(ElementView.written(-7), "-7")
        XCTAssertEqual(ElementView.written(3.5), "3.5")
        XCTAssertEqual(ElementView.written(-0.25), "-0.25")
        XCTAssertEqual(ElementView.written(1e15), String(1e15))
        XCTAssertEqual(ElementView.written(-1e15), String(-1e15))
        XCTAssertEqual(ElementView.written(1e18), String(1e18))
        XCTAssertEqual(ElementView.written(.nan), String(Double.nan))
        XCTAssertEqual(ElementView.written(.infinity), String(Double.infinity))
        XCTAssertEqual(ElementView.written(-.infinity), String(-Double.infinity))
    }

    // MARK: - Model.load

    @MainActor
    func testModelLoadRejectsNon2xxAndNonHTTPResponsesAndCleansUpTempFiles() async throws {
        let host = "model-test-\(UUID().uuidString.lowercased()).invalid"
        defer { ModelStubURLProtocol.unregister(host: host) }

        let sampleURL = FileManager.default.temporaryDirectory.appendingPathComponent("sample-\(UUID().uuidString).usdz")
        defer { try? FileManager.default.removeItem(at: sampleURL) }
        let sampleScene = SCNScene()
        let boxNode = SCNNode(geometry: SCNBox(width: 1, height: 1, length: 1, chamferRadius: 0))
        boxNode.name = "unitbox"
        sampleScene.rootNode.addChildNode(boxNode)
        XCTAssertTrue(sampleScene.write(to: sampleURL, options: nil, delegate: nil, progressHandler: nil))
        let validUSDZ = try Data(contentsOf: sampleURL)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ModelStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        ModelStubURLProtocol.register(host: host) { request in
            switch request.url?.path {
            case "/not-found.usdz":
                let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, Data("Not Found".utf8))
            case "/server-error.usdz":
                let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, Data("Error".utf8))
            case "/non-http.usdz":
                let response = URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
                return (response, Data("nope".utf8))
            default:
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (response, validUSDZ)
            }
        }

        let usdzFilesBefore = Set(
            (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?
                .filter { $0.hasSuffix(".usdz") } ?? []
        )

        for path in ["/not-found.usdz", "/server-error.usdz", "/non-http.usdz"] {
            let url = URL(string: "https://\(host)\(path)")!
            do {
                _ = try await Model.load(from: url, session: session)
                XCTFail("Expected URLError.badServerResponse for \(path)")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .badServerResponse, "Wrong URLError code for \(path)")
            } catch {
                XCTFail("Expected URLError.badServerResponse for \(path), got \(error)")
            }
        }

        let okURL = URL(string: "https://\(host)/box.usdz")!
        for _ in 0..<2 {
            let loaded = try await Model.load(from: okURL, session: session)
            XCTAssertNotNil(loaded.rootNode.childNode(withName: "unitbox", recursively: true))
        }

        let usdzFilesAfter = Set(
            (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?
                .filter { $0.hasSuffix(".usdz") } ?? []
        )
        XCTAssertEqual(usdzFilesAfter.subtracting(usdzFilesBefore), [])
    }

    // MARK: - ElementView rendering edge cases

    @MainActor
    func testElementViewRendersControlsChartsAndEdgeCasesSafely() {
        let host = makeHost()
        let route = Route("elements")

        let nodes: [Node] = [
            node("slider", text: "Volume", props: ["name": "vol", "min": "10", "max": "2", "step": "-1", "value": "nan"]),
            node("slider", text: "Bounded", props: ["name": "b", "min": "0", "max": "10", "step": "0", "value": "inf"]),
            node("slider", text: "EqualBounds", props: ["name": "eq", "min": "5", "max": "5", "value": "-inf"]),
            node("slider", text: "ExtremeRange", props: ["name": "ext", "min": "-1e308", "max": "1e308", "step": "1", "value": "0"]),
            node("stepper", text: "Qty", props: ["name": "qty", "min": "10", "max": "3", "step": "nan", "value": "nan"]),
            node("stepper", text: "QtyInf", props: ["name": "qty2", "min": "0", "max": "5", "step": "1", "value": "inf"]),
            node("progress", text: "Indeterminate"),
            node("progress", text: "WhitespaceIndeterminate", props: ["value": "   \n"]),
            node("progress", text: "WhitespacePadded", props: ["value": " 5 ", "total": " 10 "]),
            node("progress", text: "Clamped", props: ["value": "nan", "total": "-5"]),
            node("progress", text: "Over", props: ["value": "99", "total": "10"]),
            node("gauge", text: "Speed", props: ["value": "inf", "total": "0"]),
            node("gauge", text: "Padded", props: ["value": " 3 ", "total": " 10 "]),
            node("video", props: ["url": "file:///etc/passwd"]),
            node("video", props: ["url": "https:///no-host.mp4"]),
            node("picker", text: "Empty"),
            node("picker", text: "Seg", props: ["style": "segmented", "value": "a"], children: [
                node("option", text: "A", props: ["value": "a"]),
                node("option", text: "B", props: ["value": "b"]),
            ]),
            node("picker", text: "Inline", props: ["style": "inline"]),
            node("toggle", text: "Flag", props: ["name": "flag", "value": "true"]),
            node("dates", text: "Day", props: ["name": "day", "value": "invalid-date"]),
            node("dates", text: "Moment", props: ["name": "moment", "time": "true", "value": "bad"]),
            node("colors", text: "Tint", props: ["name": "tint", "value": "not-hex"]),
            node("divider"),
            node("disclosure", text: "More", children: [node("text", text: "Inside")]),
            node("disclosure", text: "Named", props: ["name": "open"], children: [node("text", text: "Inside")]),
            node("label", text: "Star", props: ["image": "star"]),
            node("card", children: [node("text", text: "Card body")]),
            node("scroll", props: ["axis": "horizontal"], children: [node("text", text: "H")]),
            node("scroll", props: ["axis": "horizontal", "to": "h2"], children: [
                node("text", id: "h1", text: "H1"),
                node("text", id: "h2", text: "H2"),
            ]),
            node("scroll", children: [node("text", text: "V")]),
            node("scroll", props: ["to": "v2"], children: [
                node("text", id: "v1", text: "V1"),
                node("text", id: "v2", text: "V2"),
            ]),
            node("scroll", props: ["to": "missing-id"], children: [node("text", id: "v1", text: "Only")]),
            node("scroll", props: ["to": "   "], children: [node("text", id: "v1", text: "BlankTarget")]),
            node("grid", props: ["width": "-20"], children: [node("text", text: "Cell")]),
            node("grid", props: ["axis": "vertical", "width": "120"], children: [node("text", text: "VCell")]),
            node("grid", props: ["axis": "horizontal", "width": "120"], children: [node("text", text: "HCell 1"), node("text", text: "HCell 2")]),
            node("grid", props: ["axis": "horizontal", "width": "-20"], children: [node("text", text: "HMin")]),
            node("grid", props: ["axis": "horizontal", "width": "nan"], children: [node("text", text: "HNaN")]),
            node("pages", props: ["height": "nan"], children: [node("text", text: "Page 1")]),
            node("picture", props: ["url": "file:///etc/passwd", "height": "-10", "label": "Ignored"]),
            node("share", text: "Share", props: ["url": "javascript:alert(1)"]),
            node("share", text: "Web", props: ["url": "https://example.com"]),
            node("chart", children: []),
            node("chart", props: ["style": "bar"], children: [
                node("point", text: "Jan", props: ["value": "10"]),
                node("point", text: "Feb", props: ["value": "nan"]),
                node("point", text: "Mar", props: ["value": "inf"]),
            ]),
            node("chart", props: ["style": "line"], children: [
                node("point", text: "A", props: ["value": "1", "series": "S1"]),
                node("point", text: "B", props: ["value": "2", "series": "S2"]),
            ]),
            node("chart", props: ["style": "area"], children: [node("point", text: "A", props: ["value": "3"])]),
            node("chart", props: ["style": "point"], children: [node("point", text: "A", props: ["value": "-2"])]),
            node("chart", props: ["style": "pie"], children: [
                node("point", text: "Good", props: ["value": "5"]),
                node("point", text: "Negative", props: ["value": "-4"]),
            ]),
            node("unknown-element"),
        ]

        for item in nodes {
            let view = ElementView(node: item, route: route, host: host).frame(width: 240, height: 120)
            let renderer = ImageRenderer(content: view)
            XCTAssertNotNil(renderer.cgImage, "Failed to render element kind '\(item.kind)' (\(item.text))")
        }

        let gridChildren = [
            node("text", text: "One", props: ["with": "background red"]),
            node("text", text: "Two", props: ["with": "background blue"]),
        ]
        let verticalGrid = ElementView(
            node: node("grid", props: ["width": "150"], children: gridChildren),
            route: route,
            host: host
        ).frame(width: 240, height: 120)
        let horizontalGrid = ElementView(
            node: node("grid", props: ["width": "150", "axis": "horizontal"], children: gridChildren),
            route: route,
            host: host
        ).frame(width: 240, height: 120)
        let verticalPixels = ImageRenderer(content: verticalGrid).cgImage?.dataProvider?.data as Data?
        let horizontalPixels = ImageRenderer(content: horizontalGrid).cgImage?.dataProvider?.data as Data?
        XCTAssertNotNil(verticalPixels)
        XCTAssertNotNil(horizontalPixels)
        XCTAssertNotEqual(verticalPixels, horizontalPixels)
    }

    @MainActor
    func testMapElementHandlesValidInvalidAndEmptyPinsWithoutCrashing() {
        let host = makeHost()
        let route = Route("map")

        let mapNode = node("map", props: ["height": "200"], children: [
            node("pin", text: "Valid", props: ["latitude": "37.7749", "longitude": "-122.4194"]),
            node("pin", text: "OutOfRange", props: ["latitude": "95", "longitude": "200"]),
            node("pin", text: "NaN", props: ["latitude": "nan", "longitude": "0"]),
            node("pin", text: "Missing", props: [:]),
        ])
        let emptyMap = node("map", children: [])

        _ = ElementView(node: mapNode, route: route, host: host).body
        _ = ElementView(node: emptyMap, route: route, host: host).body
        XCTAssertTrue(ElementView.kinds.contains("map"))
    }

    func testScrollTargetTrimsWhitespaceAndRejectsBlank() {
        XCTAssertEqual(ElementView.scrollTarget("msg-42"), "msg-42")
        XCTAssertEqual(ElementView.scrollTarget("  section 2  "), "section 2")
        XCTAssertNil(ElementView.scrollTarget(""))
        XCTAssertNil(ElementView.scrollTarget("   \n\t "))
    }

    @MainActor
    func testSliderViewHasValidSpanGuardsExtremeRangesAndInvalidSteps() {
        XCTAssertTrue(SliderView.hasValidSpan(range: 0...10, step: 1))
        XCTAssertTrue(SliderView.hasValidSpan(range: -5...5, step: 0.5))

        XCTAssertFalse(SliderView.hasValidSpan(range: 5...5, step: 1))
        XCTAssertFalse(SliderView.hasValidSpan(range: -1e308...1e308, step: 1))
        XCTAssertFalse(SliderView.hasValidSpan(range: -Double.infinity...0, step: 1))
        XCTAssertFalse(SliderView.hasValidSpan(range: 0...Double.infinity, step: 1))
        XCTAssertFalse(SliderView.hasValidSpan(range: -Double.infinity...Double.infinity, step: 1))

        XCTAssertFalse(SliderView.hasValidSpan(range: 0...10, step: 0))
        XCTAssertFalse(SliderView.hasValidSpan(range: 0...10, step: -1))
        XCTAssertFalse(SliderView.hasValidSpan(range: 0...10, step: .nan))
        XCTAssertFalse(SliderView.hasValidSpan(range: 0...10, step: .infinity))
        XCTAssertFalse(SliderView.hasValidSpan(range: 0...10, step: -.infinity))

        for (range, step) in [
            (-1e308...1e308, 1.0),
            (0.0...10.0, Double.nan),
            (0.0...10.0, Double.infinity),
            (0.0...10.0, 0.0),
            (0.0...10.0, -1.0),
        ] {
            var value = 0.0
            let view = SliderView(
                label: "Unsafe",
                range: range,
                step: step,
                number: Binding(get: { value }, set: { value = $0 })
            ).frame(width: 200, height: 40)
            XCTAssertNotNil(ImageRenderer(content: view).cgImage)
        }
    }

    // MARK: - ChartAccessibilityDescriptor

    func testChartAccessibilityDescriptorBuildsDefaultsCustomLabelsMultiSeriesAndPieClamping() throws {
        // 1. Custom labels and continuous line series
        let customNode = node(
            "chart",
            props: [
                "style": "line",
                "title": "  Weekly Orders  ",
                "summary": "  Orders climbed through Wednesday  ",
                "x_label": "Day",
                "y_label": "Orders",
            ],
            children: [
                node("point", text: "Mon", props: ["value": " 4 ", "series": "Online"]),
                node("point", text: "Tue", props: ["value": "9", "series": "Online"]),
                node("point", text: "Mon", props: ["value": "2", "series": "Store"]),
                node("point", text: "Tue", props: ["value": "6", "series": "Store"]),
            ]
        )
        let customPoints = ChartPoint.points(from: customNode)
        let customDesc = ChartAccessibilityDescriptor(node: customNode, points: customPoints)
        XCTAssertTrue(customDesc.isContinuous)
        XCTAssertEqual(customDesc.categoryOrder, ["Mon", "Tue"])
        XCTAssertEqual(customDesc.valueRange, 2...9)
        XCTAssertEqual(customDesc.seriesGroups.map(\.name), ["Online", "Store"])

        let axCustom = customDesc.makeChartDescriptor()
        XCTAssertEqual(axCustom.title, "Weekly Orders")
        XCTAssertEqual(axCustom.summary, "Orders climbed through Wednesday")
        let xAxis = try XCTUnwrap(axCustom.xAxis as? AXCategoricalDataAxisDescriptor)
        XCTAssertEqual(xAxis.title, "Day")
        XCTAssertEqual(xAxis.categoryOrder, ["Mon", "Tue"])
        let yAxis = try XCTUnwrap(axCustom.yAxis)
        XCTAssertEqual(yAxis.title, "Orders")
        XCTAssertEqual(yAxis.range, 2...9)
        XCTAssertEqual(yAxis.valueDescriptionProvider(7), "7")
        XCTAssertEqual(axCustom.series.count, 2)
        XCTAssertEqual(axCustom.series[0].name, "Online")
        XCTAssertTrue(axCustom.series[0].isContinuous)
        XCTAssertEqual(axCustom.series[0].dataPoints.map { $0.xValue.__category }, ["Mon", "Tue"])
        XCTAssertEqual(axCustom.series[0].dataPoints.map { $0.yValue?.__number }, [4, 9])
        XCTAssertEqual(axCustom.series[1].name, "Store")
        XCTAssertEqual(axCustom.series[1].dataPoints.map { $0.yValue?.__number }, [2, 6])

        // 2. Default labels, auto summary, and pie chart clamping of negative/non-finite values
        let pieNode = node("chart", props: ["style": "pie"], children: [
            node("point", text: "Rent", props: ["value": "900"]),
            node("point", text: "Credit", props: ["value": "-50"]),
            node("point", text: "Bad", props: ["value": "nan"]),
        ])
        let pieDesc = ChartAccessibilityDescriptor(node: pieNode, points: ChartPoint.points(from: pieNode))
        XCTAssertFalse(pieDesc.isContinuous)
        XCTAssertEqual(pieDesc.resolvedXLabel, "Category")
        XCTAssertEqual(pieDesc.resolvedYLabel, "Value")
        XCTAssertEqual(pieDesc.valueRange, 0...900)
        let axPie = pieDesc.makeChartDescriptor()
        XCTAssertEqual(axPie.summary, "3 points, from 0 to 900")
        XCTAssertNil(axPie.title)
        XCTAssertEqual(axPie.series.count, 1)
        XCTAssertEqual(axPie.series[0].name, "Data")
        XCTAssertEqual(axPie.series[0].dataPoints.map { $0.xValue.__category }, ["Rent", "Credit", "Bad"])
        XCTAssertEqual(axPie.series[0].dataPoints.map { $0.yValue?.__number }, [900, 0, 0])
        XCTAssertEqual(pieDesc.effectiveValue(.nan), 0)
        XCTAssertEqual(pieDesc.effectiveValue(.infinity), 0)
        XCTAssertEqual(pieDesc.effectiveValue(-12), 0)
        XCTAssertEqual(customDesc.effectiveValue(-12), -12)

        // 3. Equal-value range expands upper bound cleanly, empty chart, and live updateChartDescriptor
        let flatNode = node("chart", props: ["style": "bar", "title": "Steady"], children: [
            node("point", text: "Only", props: ["value": "5"]),
        ])
        let flatDesc = ChartAccessibilityDescriptor(node: flatNode, points: ChartPoint.points(from: flatNode))
        XCTAssertEqual(flatDesc.valueRange, 5...6)
        let axFlat = flatDesc.makeChartDescriptor()
        XCTAssertEqual(axFlat.summary, "1 point, value 5")
        XCTAssertEqual(axFlat.series[0].name, "Steady")

        // Live updates mutate an existing AXChartDescriptor in place.
        flatDesc.updateChartDescriptor(axCustom)
        XCTAssertEqual(axCustom.title, "Steady")
        XCTAssertEqual(axCustom.summary, "1 point, value 5")
        let updatedX = try XCTUnwrap(axCustom.xAxis as? AXCategoricalDataAxisDescriptor)
        XCTAssertEqual(updatedX.title, "Category")
        XCTAssertEqual(updatedX.categoryOrder, ["Only"])
        XCTAssertEqual(axCustom.yAxis?.range, 5...6)
        XCTAssertEqual(axCustom.series.count, 1)
        XCTAssertEqual(axCustom.series[0].name, "Steady")
        XCTAssertEqual(axCustom.series[0].dataPoints.map { $0.yValue?.__number }, [5])

        // Multi-series auto-summary with mixed named/unnamed series and ChartPoint.points limit boundaries.
        let mixedNode = node("chart", props: ["style": "bar"], children: [
            node("text", text: "ignored sibling"),
            node("point", text: "Q1", props: ["value": "10", "series": "West"]),
            node("point", text: "Q2", props: ["value": "25"]),
            node("point", text: "Q3", props: ["value": "30", "series": "West"]),
        ])
        XCTAssertTrue(ChartPoint.points(from: mixedNode, limit: 0).isEmpty)
        XCTAssertTrue(ChartPoint.points(from: mixedNode, limit: -1).isEmpty)
        let limited = ChartPoint.points(from: mixedNode, limit: 2)
        XCTAssertEqual(limited.map(\.label), ["Q1", "Q2"])
        let mixedDesc = ChartAccessibilityDescriptor(node: mixedNode, points: limited)
        XCTAssertEqual(mixedDesc.seriesGroups.map(\.name), ["West", "Series"])
        XCTAssertEqual(mixedDesc.makeChartDescriptor().summary, "2 series, 2 points, from 10 to 25")

        let emptyNode = node("chart", props: ["style": "area"])
        let emptyDesc = ChartAccessibilityDescriptor(node: emptyNode, points: ChartPoint.points(from: emptyNode))
        XCTAssertTrue(emptyDesc.isContinuous)
        XCTAssertEqual(emptyDesc.valueRange, 0...1)
        let axEmpty = emptyDesc.makeChartDescriptor()
        XCTAssertEqual(axEmpty.summary, "Empty chart")
        XCTAssertEqual(axEmpty.series.count, 1)
        XCTAssertTrue(axEmpty.series[0].dataPoints.isEmpty)
    }

    #if os(macOS)
    @MainActor
    func testScrollViewReaderHandlesInitialAndDynamicTargetsInWindow() {
        let host = makeHost()
        let route = Route("scroll")
        let items = (1...20).map { index in
            node("text", id: "item-\(index)", text: "Row \(index)", props: ["with": "height 32"])
        }

        func makeScrollNode(axis: String = "vertical", to: String) -> Node {
            node("scroll", props: ["axis": axis, "to": to], children: items)
        }

        let (window, hosting) = hostInWindow(
            ElementView(node: makeScrollNode(to: "item-18"), route: route, host: host),
            width: 240,
            height: 160,
            fixedHeight: true
        )
        defer { window.orderOut(nil) }

        for next in ["item-2", "item-15", "missing-item", "", "   "] {
            hosting.rootView = AnyView(
                ElementView(node: makeScrollNode(to: next), route: route, host: host)
                    .frame(width: 240, height: 160)
            )
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }

        hosting.rootView = AnyView(
            ElementView(node: makeScrollNode(axis: "horizontal", to: "item-10"), route: route, host: host)
                .frame(width: 240, height: 160)
        )
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }
    #endif

    // MARK: - Helpers

    private func makeHost() -> AppHost {
        let engine = FakeEngine()
        let host = AppHost(
            engine: engine,
            root: Route("elements"),
            views: Screens(),
            store: { _ in AppHost.Store(database: "/tmp/elements.sqlite3", endpoint: "http://example.test") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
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
}

private final class ModelStubRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: ModelStubURLProtocol.Handler] = [:]

    func register(host: String, handler: @escaping ModelStubURLProtocol.Handler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func hasHandler(for host: String) -> Bool {
        lock.withLock { handlers[host] != nil }
    }

    func handler(for host: String) -> ModelStubURLProtocol.Handler? {
        lock.withLock { handlers[host] }
    }
}

private final class ModelStubURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (URLResponse, Data)

    private static let registry = ModelStubRegistry()

    static func register(host: String, handler: @escaping Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.hasHandler(for: host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let (response, data) = handler(request)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
