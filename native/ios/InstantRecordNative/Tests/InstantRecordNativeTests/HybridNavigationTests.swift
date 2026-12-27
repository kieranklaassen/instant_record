@testable import InstantRecordNative
import XCTest

final class HybridNavigationTests: XCTestCase {
    private let server = URL(string: "https://app.test")!
    private func decide(_ url: String, mainFrame: Bool = true, method: String = "GET") -> HybridNavigation {
        HybridNavigation.decide(URL(string: url)!, server: server, mainFrame: mainFrame, method: method)
    }

    func testTheServersOwnPagesStay() {
        XCTAssertEqual(decide("https://app.test/a"), .stay)
        XCTAssertEqual(decide("https://APP.test:443/a", method: "POST"), .stay)
        XCTAssertEqual(decide("https://elsewhere.test/frame", mainFrame: false), .stay)
    }

    func testAnotherServerIsOpenedOutside() {
        for url in ["http://app.test/", "https://app.test:8443/", "https://app.test.evil.test/", "https://app.test@evil.test/", "mailto:a@b.c", "tel:1"] {
            XCTAssertEqual(decide(url), .outside, url)
        }
        XCTAssertEqual(decide("https://evil.test/", method: "POST"), .refuse)
    }

    func testOtherSchemesAreRefused() {
        for url in ["javascript:alert(1)", "data:text/html,x", "file:///etc/hosts", "other-app://x"] { XCTAssertEqual(decide(url), .refuse, url) }
    }

    func testBackPassesOverForms() {
        XCTAssertEqual(HybridNavigation.back(over: [false, false, true]), 1)
        XCTAssertNil(HybridNavigation.back(over: [true]))
        XCTAssertNil(HybridNavigation.back(over: []))
    }

    func testTheTabBarShowsWhereItIsAskedForAndOnARubyScreen() {
        XCTAssertTrue(tabBarShows(tabs: 2, screen: true, signals: nil))
        XCTAssertFalse(tabBarShows(tabs: 2, screen: false, signals: nil))
        XCTAssertFalse(tabBarShows(tabs: 1, screen: true, signals: nil))
    }

    func testOriginMatchesRejectsNilAndNonHTTPOrigins() {
        XCTAssertFalse(Origin.matches(nil as Origin?, nil as Origin?))
        XCTAssertFalse(Origin.matches(Origin(server), nil))
        XCTAssertFalse(Origin.matches(nil, Origin(server)))
        XCTAssertTrue(Origin.matches(URL(string: "https://APP.test:443/a")!, server))
        XCTAssertFalse(Origin.matches(URL(string: "http://app.test/a")!, server))

        let nonHTTPServer = URL(string: "file:///tmp")!
        for candidate in ["file:///tmp", "file:///etc/hosts", "javascript:alert(1)", "about:blank", "data:text/html,x", "https://app.test/"] {
            XCTAssertFalse(Origin.matches(URL(string: candidate)!, nonHTTPServer), candidate)
        }
        XCTAssertFalse(Origin.matches(Origin(scheme: "file", host: "", port: 0), Origin(nonHTTPServer)))
        XCTAssertFalse(Origin.matches(Origin(scheme: "", host: "", port: 0), Origin(nonHTTPServer)))
        XCTAssertNil(DeepLink.route(URL(string: "com.example.shop://open?to=page:/orders")!, scheme: "com.example.shop", opens: ["page:/orders"], views: Screens(), server: nonHTTPServer))
    }

    @MainActor
    func testHybridSiteOwnsRejectsNilOriginsWhenServerIsNonHTTP() {
        let nonHTTP = URL(string: "file:///tmp")!
        let site = HybridSite(server: nonHTTP, data: .nonPersistent(), outside: { _ in })
        for candidate in ["file:///etc/hosts", "file:///tmp", "javascript:alert(1)", "about:blank", "data:text/html,hi"] {
            XCTAssertFalse(site.owns(URL(string: candidate)!), "HybridSite.owns must reject \(candidate) against non-HTTP server")
        }
    }

    func testMethodAboutBlankAndExternalSchemesAreCaseInsensitive() {
        for method in ["GET", "get", "Get"] {
            XCTAssertEqual(decide("https://elsewhere.test/", method: method), .outside, method)
        }
        for method in ["POST", "post", "Post", "put", "delete"] {
            XCTAssertEqual(decide("https://elsewhere.test/", method: method), .refuse, method)
        }

        for blank in ["about:blank", "ABOUT:BLANK", "About:Blank"] {
            XCTAssertEqual(decide(blank), .stay, blank)
        }
        for nonBlank in ["about:settings", "about:blank?x=1", "about:srcdoc"] {
            XCTAssertEqual(decide(nonBlank), .refuse, nonBlank)
        }

        for external in ["MAILTO:a@b.c", "TEL:123", "SMS:123", "FaceTime:a@b.c"] {
            XCTAssertEqual(decide(external), .outside, external)
        }
    }

    func testOriginPortBoundsAndHostCharacterValidation() {
        XCTAssertEqual(Origin(scheme: "http", host: "app.test", port: 0)?.port, 80)
        XCTAssertEqual(Origin(scheme: "https", host: "app.test", port: 0)?.port, 443)
        XCTAssertEqual(Origin(URL(string: "http://app.test")!)?.port, 80)
        XCTAssertEqual(Origin(URL(string: "https://app.test/path")!)?.port, 443)
        XCTAssertEqual(Origin(URL(string: "https://app.test:/path")!)?.port, 443)
        XCTAssertEqual(Origin(URL(string: "https://[::1]:/path")!)?.port, 443)
        for port in [1, 80, 443, 65535] {
            XCTAssertEqual(Origin(scheme: "https", host: "app.test", port: port)?.port, port)
        }

        XCTAssertNil(Origin(URL(string: "http://localhost:0")!))
        XCTAssertNil(Origin(URL(string: "https://app.test:0/path")!))
        XCTAssertNil(Origin(URL(string: "https://app.test:9223372036854775808/")!))
        XCTAssertEqual(decide("https://app.test:0/"), .refuse)
        XCTAssertEqual(decide("https://app.test:0/", method: "POST"), .refuse)
        XCTAssertEqual(decide("https://app.test:9223372036854775808/", method: "POST"), .refuse)

        let malformedPortURL = URL(dataRepresentation: Data("https://app.test:bad/path".utf8), relativeTo: nil)!
        XCTAssertNil(Origin(malformedPortURL))
        XCTAssertEqual(HybridNavigation.decide(malformedPortURL, server: server), .refuse)
        XCTAssertEqual(HybridNavigation.decide(malformedPortURL, server: server, method: "POST"), .refuse)

        for port in [-1, -80, 65536, Int.max, Int.min] {
            XCTAssertNil(Origin(scheme: "https", host: "app.test", port: port), "port \(port) must be rejected")
            XCTAssertNil(Origin(scheme: "http", host: "app.test", port: port), "port \(port) must be rejected")
        }

        for host in ["", "app test", "app\ntest", "app\rtest", "app\0test", "app\ttest", "app\u{7F}test", "app\u{00A0}test"] {
            XCTAssertNil(Origin(scheme: "https", host: host, port: 443), "host \(host.debugDescription) must be rejected")
        }
    }
}
