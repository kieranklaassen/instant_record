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

    private func route(_ url: String, opens: Set<String>, views: Screens? = nil) throws -> Route? {
        let parsed = try XCTUnwrap(URL(string: url), "malformed test URL: \(url)")
        return DeepLink.route(parsed, scheme: "com.example.shop", opens: opens, views: views ?? self.views, server: server)
    }

    func testListedRejectsEmptyAndUnsafePageBasesInOpens() throws {
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/", opens: ["page:"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:orders"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page://evil.test"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:/bad\\base"]))

        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/1", opens: ["page:/orders"]), .page("/orders/1"))
        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/1", opens: ["page:/orders/"]), .page("/orders/1"))
        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/", opens: ["page:/orders/"]), .page("/orders/"))
        XCTAssertNil(try route("com.example.shop://open?to=page:/orders", opens: ["page:/orders/"]))
        XCTAssertNil(try route("com.example.shop://open?to=page:/ordersx", opens: ["page:/orders"]))
    }

    func testListedBlocksEncodedSlashesBackslashesDotSegmentsAndNullBytes() throws {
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
        ]
        for target in blocked {
            XCTAssertNil(try route("com.example.shop://open?to=" + target, opens: opens), target)
        }

        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/invoice.pdf", opens: opens), .page("/orders/invoice.pdf"))
        XCTAssertEqual(try route("com.example.shop://open?to=page:/orders/v1.2/summary", opens: opens), .page("/orders/v1.2/summary"))
    }

    func testOwnsRejectsUnsafePathsAndInvalidPercentEncoding() throws {
        let opens: Set<String> = ["page:/orders", "page:orders", "page://evil.test", "page:/bad\\base"]
        for target in ["page:orders", "page://evil.test", "page:/bad%5Cbase", "page:/orders/%25FF"] {
            XCTAssertNil(try route("com.example.shop://open?to=" + target, opens: opens), target)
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
}
