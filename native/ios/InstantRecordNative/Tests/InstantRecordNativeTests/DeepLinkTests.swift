import Foundation
import SwiftUI
import XCTest
@testable import InstantRecordNative

final class DeepLinkTests: XCTestCase {
    private let server = URL(string: "https://app.test")!

    private var views: Screens {
        var screens = Screens()
        screens.register("MapView") { _, _ in EmptyView() }
        return screens
    }

    private func route(_ url: String, opens: Set<String>, views: Screens? = nil, scheme: String = "com.example.shop", server: URL? = nil) throws -> Route? {
        let parsed = try rawURL(url)
        return DeepLink.route(parsed, scheme: scheme, opens: opens, views: views ?? self.views, server: server ?? self.server)
    }

    private func rawURL(_ url: String) throws -> URL {
        if let parsed = URL(string: url, encodingInvalidCharacters: false) {
            return parsed
        }
        return try XCTUnwrap(URL(dataRepresentation: Data(url.utf8), relativeTo: nil), "malformed test URL: \(url)")
    }

    func testListedRejectsEmptyAndUnsafePageBasesInOpens() throws {
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/", opens: ["page:"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:orders"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page://evil.test"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:/bad\\base"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders?tab=1", opens: ["page:/orders?tab=1"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders%23section", opens: ["page:/orders#section"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders//1", opens: ["page:/orders//"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders/../admin", opens: ["page:/orders/../admin"]))

        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/1", opens: ["page:/orders"]), .page("/orders/1"))
        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/1", opens: ["page:/orders/"]), .page("/orders/1"))
        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/", opens: ["page:/orders/"]), .page("/orders/"))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:/orders/"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/ordersx", opens: ["page:/orders"]))
    }

    func testListedBlocksEncodedSlashesBackslashesDotSegmentsDoubleSlashesAndControlBytes() throws {
        let opens: Set<String> = ["page:/orders"]
        let blocked = [
            "page:/orders/%252f..%252faccount",
            "page:/orders/%252F1",
            "page:/orders/%255caccount",
            "page:/orders/%255Caccount",
            "page:/orders/.",
            "page:/orders/./1",
            "page:/orders/..",
            "page:/orders/../account",
            "page:/orders/%252e/1",
            "page:/orders/%252E/1",
            "page:/orders/%2500",
            "page:/orders?next=%2500",
            "page:/orders//1",
            "page:/orders//",
            "page:/orders//1?a=1",
            "page:/orders/%250d%250aX:1",
            "page:/orders/%25091",
            "page:/orders/%257f",
            "page:/orders?next=%250a",
            "page:/orders%23frag%250d",
        ]
        for target in blocked {
            XCTAssertNil(try route("com.example.shop://open?to=" + target, opens: opens), target)
        }

        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/invoice.pdf", opens: opens), .page("/orders/invoice.pdf"))
        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/v1.2/summary", opens: opens), .page("/orders/v1.2/summary"))
    }

    func testOwnsRejectsUnsafePathsUnencodedCharactersInvalidPercentEncodingAndUserinfo() throws {
        let opens: Set<String> = ["page:/orders", "page:orders", "page://evil.test", "page:/bad\\base"]
        let blocked = [
            "page:orders",
            "page://evil.test",
            "page:/bad%5Cbase",
            "page:/orders/%25FF",
            "page:/orders/1?q=%25FF",
            "page:/orders/1%23%25FF",
            "page:/orders/%5B1%5D",
            "page:/orders/%7B1%7D",
            "page:/orders/a%7Cb",
            "page:/orders/a%20b",
            "page:/orders/a%22b",
            "page:/orders/a%3Cb",
            "page:/orders/a%3Eb",
            "page:/orders/a%60b",
            "page:/orders/a%5Eb",
            "page:/orders/100%25",
            "page:/orders/%252",
            "page:/orders/%25ZZ",
            "page:/orders/%25C0%25AF",
            "page:/orders/%25ED%25A0%2580",
            "page:/orders/a%C2%80b",
            "page:/orders/a%C2%85b",
            "page:/orders/a%C2%9Fb",
            "page:/orders/1?q=a%C2%80b",
            "page:/orders/1%23a%C2%9Fb",
            "page:/orders/a%C2%A0b",
            "page:/orders/a%E2%80%80b",
            "page:/orders/a%E2%80%A8b",
            "page:/orders/a%E3%80%80b",
            "page:/orders/1?q=a%C2%A0b",
            "page:/orders/1%23a%E2%80%80b",
            "page:/orders/a%25C2%2580b",
            "page:/orders/a%25C2%25A0b",
        ]
        for target in blocked {
            XCTAssertNil(try route("com.example.shop://open?to=" + target, opens: opens), target)
        }

        for badServer in ["https://user@app.test", "https://%FF@app.test", "https://user:%FF@app.test"] {
            let serverWithUserinfo = try rawURL(badServer)
            XCTAssertNil(try route("com.example.shop://open?to=page:/orders/1", opens: ["page:/orders"], server: serverWithUserinfo), badServer)
        }
    }

    func testRouteHandlesHostCaseInsensitivityAndRejectsEmptyTargets() throws {
        var screensWithEmptyName = views
        screensWithEmptyName.register("") { _, _ in EmptyView() }

        let opens: Set<String> = ["product", "swift:MapView", "", "swift:"]
        XCTAssertEqual(try route("com.example.shop://OPEN?to=product&p.id=7", opens: opens), Route("product", ["id": "7"]))
        XCTAssertEqual(try route("com.example.shop://Open/?to=product", opens: opens), Route("product"))
        XCTAssertNil(try route("com.example.shop://PERFORM?to=product", opens: opens))

        XCTAssertNil(try route("com.example.shop://open?to=", opens: opens, views: screensWithEmptyName))
        XCTAssertNil(try route("com.example.shop://open?to=swift:", opens: opens, views: screensWithEmptyName))
    }

    func testRouteRejectsInvalidPercentEncodingInUserPasswordHostPathQueryAndFragment() throws {
        let opens: Set<String> = ["product"]
        let blocked = [
            "com.example.shop://%FF@open?to=product",
            "com.example.shop://u:%FF@open?to=product",
            "com.example.shop://:%FF@open?to=product",
            "com.example.shop://@open?to=product",
            "com.example.shop://%6fpen?to=product",
            "com.example.shop://open%FF?to=product",
            "com.example.shop://open/%FF?to=product",
            "com.example.shop://open/%2F?to=product",
            "com.example.shop://open?to=product#%FF",
            "com.example.shop://open?to=product#",
            "com.example.shop://open?to=%FF",
            "com.example.shop://open?to=product&p.id=%FF",
            "com.example.shop://open?to=product&p.%FF=1",
            "com.example.shop://open?%FF=1&to=product",
            "com.example.shop://open?to=product&p.id=%C3",
            "com.example.shop://open?to=product&p.id=%C0%AF",
            "com.example.shop://open?to=product&p.id=%ED%A0%80",
            "com.example.shop://open?to=product&p.a=%C3&p.b=%A9",
        ]
        for candidate in blocked {
            let parsed = try XCTUnwrap(URL(string: candidate, encodingInvalidCharacters: false), "expected strict URL for \(candidate)")
            XCTAssertNil(DeepLink.route(parsed, scheme: "com.example.shop", opens: opens, views: views, server: server), candidate)
        }
    }

    func testRouteRejectsRelativeURLWithBaseURL() throws {
        let base = try XCTUnwrap(URL(string: "com.example.shop://open"))
        let relative = try XCTUnwrap(URL(string: "?to=product", relativeTo: base))
        XCTAssertNil(DeepLink.route(relative, scheme: "com.example.shop", opens: ["product"], views: views, server: server))
    }

    func testRouteRejectsExplicitEmptyAndOverflowingPorts() throws {
        let opens: Set<String> = ["product"]
        let blocked = [
            "com.example.shop://open:0?to=product",
            "com.example.shop://open:443?to=product",
            "com.example.shop://open:?to=product",
            "com.example.shop://open:/?to=product",
            "com.example.shop://open:9223372036854775808?to=product",
            "com.example.shop://open:bad?to=product",
        ]
        for candidate in blocked {
            XCTAssertNil(try route(candidate, opens: opens), candidate)
        }
    }

    func testInvalidSchemesRejectedInURLAndRoute() throws {
        let opens: Set<String> = ["product"]
        let validURL = try rawURL("com.example.shop://open?to=product")
        let invalidSchemes = [
            "",
            " ",
            " com.example.shop",
            "com.example.shop ",
            "com example",
            "1app",
            "0.shop",
            "+app",
            "-app",
            ".app",
            "com:shop",
            "com/shop",
            "com_shop",
            "app@1",
            "app\n",
            "café",
        ]
        for badScheme in invalidSchemes {
            XCTAssertNil(DeepLink.url(Route("product"), scheme: badScheme), "url should reject \(badScheme.debugDescription)")
            XCTAssertNil(DeepLink.route(validURL, scheme: badScheme, opens: opens, views: views, server: server), "route should reject \(badScheme.debugDescription)")
            if let sameSchemeURL = URL(dataRepresentation: Data("\(badScheme)://open?to=product".utf8), relativeTo: nil) {
                XCTAssertNil(DeepLink.route(sameSchemeURL, scheme: badScheme, opens: opens, views: views, server: server), "route should reject matching \(badScheme.debugDescription)")
            }
        }

        for goodScheme in ["s", "com.example.shop", "COM.example.shop", "my-app+1.0"] {
            let built = try XCTUnwrap(DeepLink.url(Route("product", ["id": "7"]), scheme: goodScheme), goodScheme)
            XCTAssertEqual(DeepLink.route(built, scheme: goodScheme, opens: opens, views: views, server: server), Route("product", ["id": "7"]), goodScheme)
        }
    }

    func testValidUTF8PercentEncodedPathsAndPlusQueryValuesRoundTrip() throws {
        let opens: Set<String> = ["product", "swift:MapView", "page:/orders", "page:/café"]
        let cafeURL = try XCTUnwrap(DeepLink.url(.page("/orders/café"), scheme: "com.example.shop"))
        XCTAssertEqual(cafeURL.absoluteString, "com.example.shop://open?to=page:/orders/caf%C3%A9")
        XCTAssertEqual(DeepLink.route(cafeURL, scheme: "com.example.shop", opens: opens, views: views, server: server), .page("/orders/café"))

        let routes = [
            Route("product", ["q": "a+b", "tag": "café & tea", "pct": "%41", "raw": "%2"]),
            Route("product", ["café": "1+2=3"]),
            .view("MapView", ["q": "a+b", "label": "über"]),
            .page("/orders/café"),
            .page("/orders/café?q=naïve#top"),
            .page("/orders/café?q=naïve&lang=日本語#séction"),
            .page("/orders/1?q=café%26tea"),
            .page("/orders/café/1%202"),
            .page("/orders/1#café%20top"),
            .page("/café/menu"),
            .page("/orders/caf%C3%A9?q=a+b&next=https://app.test/ok#top"),
            .page("/orders/1?a=1+2&b=caf%C3%A9"),
        ]
        for expected in routes {
            let built = try XCTUnwrap(DeepLink.url(expected, scheme: "com.example.shop"), "\(expected)")
            XCTAssertEqual(DeepLink.route(built, scheme: "com.example.shop", opens: opens, views: views, server: server), expected, "\(expected)")
        }
    }
}
