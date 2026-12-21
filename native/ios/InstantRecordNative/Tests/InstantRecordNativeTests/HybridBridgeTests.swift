@testable import InstantRecordNative
import WebKit
import XCTest

/// Exercises `HybridBridge.script` directly in a real `WKWebView` with a
/// recording script message handler and navigation delegate.
@MainActor
final class HybridBridgeTests: XCTestCase {
    private final class DummySchemeHandler: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            let url = urlSchemeTask.request.url ?? URL(string: "instant-record://app/")!
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(Data("<!doctype html><body></body>".utf8))
            urlSchemeTask.didFinish()
        }

        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
    }

    private final class Receiver: NSObject, WKScriptMessageHandler {
        weak var harness: Harness?
        init(_ harness: Harness) { self.harness = harness }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { harness?.receive(message) }
        }
    }

    private final class Harness: NSObject, WKNavigationDelegate {
        let web: WKWebView
        private let schemeHandler = DummySchemeHandler()
        var visits: [String] = []
        var signals: [String] = []
        var navigations: [String] = []
        var interceptNavigations = false

        override init() {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.setURLSchemeHandler(schemeHandler, forURLScheme: LocalPages.scheme)
            configuration.userContentController.addUserScript(
                WKUserScript(source: HybridBridge.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
            )
            web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
            super.init()
            configuration.userContentController.add(Receiver(self), contentWorld: .page, name: HybridBridge.handler)
            web.navigationDelegate = self
        }

        func load(_ html: String, at base: String = "http://localhost:3999/orders/1") {
            let body = """
            <!doctype html>
            <html>
            <head>
            <script>
            window.__errors = [];
            window.addEventListener("error", e => window.__errors.push(String(e.message || e.error || "error")));
            </script>
            </head>
            \(html)
            </html>
            """
            web.loadSimulatedRequest(URLRequest(url: URL(string: base)!), responseHTML: body)
        }

        fileprivate func receive(_ message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "visit":
                if let url = body["url"] as? String { visits.append(url) }
            case "signals":
                if let payload = body["signals"] as? String { signals.append(payload) }
            default:
                break
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if interceptNavigations, let url = navigationAction.request.url?.absoluteString {
                navigations.append(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }

    private func makeHarness(
        html: String = "<body></body>",
        at base: String = "http://localhost:3999/orders/1"
    ) async throws -> Harness {
        let harness = Harness()
        harness.load(html, at: base)
        try await wait("bridge ready") {
            try await self.js(harness, "return !!window.instantRecordHybrid && document.readyState === 'complete'") as? Bool == true
        }
        return harness
    }

    private func wait(_ what: String, _ until: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await until() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Waited in vain: \(what)")
    }

    private func js(_ harness: Harness, _ script: String) async throws -> Any? {
        try await harness.web.callAsyncJavaScript(script, contentWorld: .page)
    }

    private func assertNoPageErrors(in harness: Harness, file: StaticString = #filePath, line: UInt = #line) async throws {
        let recorded = try await js(harness, "return window.__errors") as? [String] ?? []
        XCTAssertEqual(recorded, [], file: file, line: line)
    }

    // MARK: - turbo:before-fetch-response

    func testBeforeFetchResponseRelativeLocationCallsTurboVisit() async throws {
        let harness = try await makeHarness()
        let result = try await js(harness, """
            window.__turboVisits = [];
            window.Turbo = { visit: url => window.__turboVisits.push(url) };
            const event = new CustomEvent("turbo:before-fetch-response", {
                cancelable: true,
                detail: { fetchResponse: { header: name => name === "X-Instant-Record-Location" ? "/orders/2" : null } }
            });
            document.dispatchEvent(event);
            return { prevented: event.defaultPrevented, visits: window.__turboVisits };
        """) as? [String: Any]

        XCTAssertEqual(result?["prevented"] as? Bool, true)
        XCTAssertEqual(result?["visits"] as? [String], ["http://localhost:3999/orders/2"])
        try await assertNoPageErrors(in: harness)
        XCTAssertEqual(harness.visits, [])
    }

    func testBeforeFetchResponseRelativeLocationFallsBackToLocationAssignWithoutTurbo() async throws {
        let harness = try await makeHarness()
        harness.interceptNavigations = true

        let prevented = try await js(harness, """
            delete window.Turbo;
            const event = new CustomEvent("turbo:before-fetch-response", {
                cancelable: true,
                detail: { fetchResponse: { header: name => name === "X-Instant-Record-Location" ? "/orders/2" : null } }
            });
            document.dispatchEvent(event);
            return event.defaultPrevented;
        """) as? Bool

        XCTAssertEqual(prevented, true)
        try await wait("location.assign navigation") {
            harness.navigations == ["http://localhost:3999/orders/2"]
        }
        try await assertNoPageErrors(in: harness)
        XCTAssertEqual(harness.visits, [])
    }

    func testBeforeFetchResponsePostsVisitForNativeCrossingAndCrossOriginTargets() async throws {
        let harness = try await makeHarness()
        let result = try await js(harness, """
            window.__turboVisits = [];
            window.Turbo = { visit: url => window.__turboVisits.push(url) };
            window.instantRecordHybrid.routes(
                [{ pattern: "^/orders/2$", page: true }, { pattern: "^/map$", page: false }],
                ["^/local-only$"]
            );
            const fire = to => {
                const event = new CustomEvent("turbo:before-fetch-response", {
                    cancelable: true,
                    detail: { fetchResponse: { header: name => name === "X-Instant-Record-Location" ? to : null } }
                });
                document.dispatchEvent(event);
                return event.defaultPrevented;
            };
            return {
                nativePrevented: fire("/map"),
                crossingPrevented: fire("/local-only"),
                crossOriginPrevented: fire("https://elsewhere.test/done"),
                pageOverridePrevented: fire("/orders/2"),
                turboVisits: window.__turboVisits
            };
        """) as? [String: Any]

        XCTAssertEqual(result?["nativePrevented"] as? Bool, true)
        XCTAssertEqual(result?["crossingPrevented"] as? Bool, true)
        XCTAssertEqual(result?["crossOriginPrevented"] as? Bool, true)
        XCTAssertEqual(result?["pageOverridePrevented"] as? Bool, true)
        XCTAssertEqual(result?["turboVisits"] as? [String], ["http://localhost:3999/orders/2"])
        try await wait("posted visits") { harness.visits.count == 3 }
        XCTAssertEqual(harness.visits, [
            "http://localhost:3999/map",
            "http://localhost:3999/local-only",
            "https://elsewhere.test/done",
        ])
        try await assertNoPageErrors(in: harness)
    }

    func testBeforeFetchResponseFromLocalPagePostsVisitWhenCrossingToRemote() async throws {
        let harness = try await makeHarness(at: "instant-record://app/orders/1")
        let result = try await js(harness, """
            window.__turboVisits = [];
            window.Turbo = { visit: url => window.__turboVisits.push(url) };
            window.instantRecordHybrid.routes([], ["^/orders/1$"]);
            const event = new CustomEvent("turbo:before-fetch-response", {
                cancelable: true,
                detail: { fetchResponse: { header: name => name === "X-Instant-Record-Location" ? "/orders/2" : null } }
            });
            document.dispatchEvent(event);
            return { prevented: event.defaultPrevented, turboVisits: window.__turboVisits };
        """) as? [String: Any]

        XCTAssertEqual(result?["prevented"] as? Bool, true)
        XCTAssertEqual(result?["turboVisits"] as? [String], [])
        try await wait("local-to-remote visit") { harness.visits == ["instant-record://app/orders/2"] }
        try await assertNoPageErrors(in: harness)
    }

    func testBeforeFetchResponseMalformedHeaderDoesNotPreventDefaultOrThrow() async throws {
        let harness = try await makeHarness()
        let result = try await js(harness, """
            window.__turboVisits = [];
            window.Turbo = { visit: url => window.__turboVisits.push(url) };
            const malformed = new CustomEvent("turbo:before-fetch-response", {
                cancelable: true,
                detail: { fetchResponse: { header: name => name === "X-Instant-Record-Location" ? "http://[invalid" : null } }
            });
            const missingDetail = new CustomEvent("turbo:before-fetch-response", { cancelable: true });
            const blankHeader = new CustomEvent("turbo:before-fetch-response", {
                cancelable: true,
                detail: { fetchResponse: { header: name => name === "X-Instant-Record-Location" ? "   " : null } }
            });
            document.dispatchEvent(malformed);
            document.dispatchEvent(missingDetail);
            document.dispatchEvent(blankHeader);
            return {
                malformedPrevented: malformed.defaultPrevented,
                missingPrevented: missingDetail.defaultPrevented,
                blankPrevented: blankHeader.defaultPrevented,
                turboVisits: window.__turboVisits
            };
        """) as? [String: Any]

        XCTAssertEqual(result?["malformedPrevented"] as? Bool, false)
        XCTAssertEqual(result?["missingPrevented"] as? Bool, false)
        XCTAssertEqual(result?["blankPrevented"] as? Bool, false)
        XCTAssertEqual(result?["turboVisits"] as? [String], [])
        try await assertNoPageErrors(in: harness)
        XCTAssertEqual(harness.visits, [])
    }

    // MARK: - turbo:before-visit

    func testBeforeVisitInterceptsNativeAndCrossingRoutesAndLeavesNormalUntouched() async throws {
        let harness = try await makeHarness()
        let result = try await js(harness, """
            window.instantRecordHybrid.routes([{ pattern: "^/inbox/[^/]+$", page: false }], ["^/local-only$"]);
            const fire = detail => {
                const event = new CustomEvent("turbo:before-visit", { cancelable: true, detail });
                document.dispatchEvent(event);
                return event.defaultPrevented;
            };
            return {
                nativePrevented: fire({ url: "/inbox/42" }),
                crossingPrevented: fire({ url: "/local-only" }),
                normalPrevented: fire({ url: "/orders/2" }),
                missingDetailPrevented: fire(null),
                missingURLPrevented: fire({}),
                malformedPrevented: fire({ url: "http://[invalid" })
            };
        """) as? [String: Any]

        XCTAssertEqual(result?["nativePrevented"] as? Bool, true)
        XCTAssertEqual(result?["crossingPrevented"] as? Bool, true)
        XCTAssertEqual(result?["normalPrevented"] as? Bool, false)
        XCTAssertEqual(result?["missingDetailPrevented"] as? Bool, false)
        XCTAssertEqual(result?["missingURLPrevented"] as? Bool, false)
        XCTAssertEqual(result?["malformedPrevented"] as? Bool, false)
        try await wait("before-visit posts") { harness.visits.count == 2 }
        XCTAssertEqual(harness.visits, [
            "http://localhost:3999/inbox/42",
            "http://localhost:3999/local-only",
        ])
        try await assertNoPageErrors(in: harness)
    }

    // MARK: - Click interception

    func testClickListenerIgnoresModifiedClicksAndInterceptsPlainNativeAndCrossingClicks() async throws {
        let html = """
        <body>
          <a id="native" href="/map">Map</a>
          <a id="cross" href="/local-only">Local</a>
          <a id="normal" href="/orders/2">Normal</a>
        </body>
        """
        let harness = try await makeHarness(html: html)
        let result = try await js(harness, """
            window.instantRecordHybrid.routes([{ pattern: "^/map$", page: false }], ["^/local-only$"]);
            let reachedDocument = 0;
            document.addEventListener("click", event => {
                reachedDocument += 1;
                event.preventDefault();
            });
            const click = (selector, init = {}) => {
                const el = document.querySelector(selector);
                const event = new MouseEvent("click", { bubbles: true, cancelable: true, ...init });
                el.dispatchEvent(event);
                return event.defaultPrevented;
            };
            click("#native", { metaKey: true });
            click("#native", { ctrlKey: true });
            click("#native", { shiftKey: true });
            click("#native", { altKey: true });
            click("#native", { button: 1 });
            click("#cross", { metaKey: true });
            const reachedAfterModified = reachedDocument;

            const nativePrevented = click("#native");
            const crossPrevented = click("#cross");
            const reachedAfterIntercepted = reachedDocument;

            click("#normal");
            return {
                reachedAfterModified,
                reachedAfterIntercepted,
                reachedAfterNormal: reachedDocument,
                nativePrevented,
                crossPrevented
            };
        """) as? [String: Any]

        XCTAssertEqual(result?["reachedAfterModified"] as? Int, 6)
        XCTAssertEqual(result?["reachedAfterIntercepted"] as? Int, 6)
        XCTAssertEqual(result?["reachedAfterNormal"] as? Int, 7)
        XCTAssertEqual(result?["nativePrevented"] as? Bool, true)
        XCTAssertEqual(result?["crossPrevented"] as? Bool, true)
        try await wait("click visits") { harness.visits.count == 2 }
        XCTAssertEqual(harness.visits, [
            "http://localhost:3999/map",
            "http://localhost:3999/local-only",
        ])
        try await assertNoPageErrors(in: harness)
    }

    func testClickListenerHandlesHashAndMalformedHrefsWithoutThrowing() async throws {
        let html = """
        <body>
          <a id="hash" href="#details">Details</a>
          <a id="malformed" href="http://[invalid">Bad</a>
        </body>
        """
        let harness = try await makeHarness(html: html)
        let reached = try await js(harness, """
            window.instantRecordHybrid.routes([{ pattern: "^/map$", page: false }], ["^/local-only$"]);
            let count = 0;
            document.addEventListener("click", event => {
                count += 1;
                event.preventDefault();
            });
            document.querySelector("#hash").dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
            document.querySelector("#malformed").dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
            return count;
        """) as? Int

        XCTAssertEqual(reached, 2)
        try await assertNoPageErrors(in: harness)
        XCTAssertEqual(harness.visits, [])
    }

    // MARK: - routes() & click(selector) & said()/gather()

    func testRoutesToleratesBadRegexWithoutDroppingValidPatterns() async throws {
        let harness = try await makeHarness()
        let result = try await js(harness, """
            window.instantRecordHybrid.routes(
                [{ pattern: "[invalid", page: false }, { pattern: "^/map$", page: false }],
                ["[also-invalid", "^/local-only$"]
            );
            const fire = url => {
                const event = new CustomEvent("turbo:before-visit", { cancelable: true, detail: { url } });
                document.dispatchEvent(event);
                return event.defaultPrevented;
            };
            return {
                nativePrevented: fire("/map"),
                crossingPrevented: fire("/local-only"),
                normalPrevented: fire("/orders/2")
            };
        """) as? [String: Any]

        XCTAssertEqual(result?["nativePrevented"] as? Bool, true)
        XCTAssertEqual(result?["crossingPrevented"] as? Bool, true)
        XCTAssertEqual(result?["normalPrevented"] as? Bool, false)
        try await wait("visits after bad regex") { harness.visits.count == 2 }
        XCTAssertEqual(harness.visits, [
            "http://localhost:3999/map",
            "http://localhost:3999/local-only",
        ])
        try await assertNoPageErrors(in: harness)
    }

    func testClickSelectorToleratesInvalidCSSSelectorAndClicksValidSelector() async throws {
        let html = #"<body><button id="save" onclick="window.__clicked = true">Save</button></body>"#
        let harness = try await makeHarness(html: html)

        let clicked = try await js(harness, """
            window.instantRecordHybrid.click("[invalid");
            window.instantRecordHybrid.click("");
            window.instantRecordHybrid.click(null);
            const before = !!window.__clicked;
            window.instantRecordHybrid.click("#save");
            return { before, after: !!window.__clicked };
        """) as? [String: Any]

        XCTAssertEqual(clicked?["before"] as? Bool, false)
        XCTAssertEqual(clicked?["after"] as? Bool, true)
        try await assertNoPageErrors(in: harness)
    }

    func testSaidAndGatherTolerateNonObjectDataNativeAndMalformedNavbarButtons() async throws {
        let html = #"""
        <title>Edge</title>
        <body>
          <div data-native="null"></div>
          <div data-native="123"></div>
          <div data-native='["not","an","object"]'></div>
          <div data-native='{"badges":"bad","navbar":{"title":"","buttons":"not-an-array"}}'></div>
          <div data-native='{"tabs":true,"badges":{"inbox":"1"}}'></div>
        </body>
        """#
        let harness = try await makeHarness(html: html)
        _ = try await js(harness, "window.instantRecordHybrid.gather()")
        try await wait("signals emitted") { !harness.signals.isEmpty }

        let latest = try XCTUnwrap(harness.signals.last)
        let data = Data(latest.utf8)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["tabs"] as? Bool, true)
        XCTAssertEqual(object["badges"] as? [String: String], ["inbox": "1"])
        let navbar = try XCTUnwrap(object["navbar"] as? [String: Any])
        XCTAssertEqual(navbar["title"] as? String, "Edge")
        try await assertNoPageErrors(in: harness)
    }

    func testInstantRecordCallOptionalChainsWhenMessageHandlerIsAbsent() async throws {
        let harness = try await makeHarness()
        let result = try await js(harness, """
            try {
                const value = window.InstantRecord.call("ping", { ok: true });
                return { threw: false, isUndefined: value === undefined };
            } catch (error) {
                return { threw: true, message: String(error) };
            }
        """) as? [String: Any]

        XCTAssertEqual(result?["threw"] as? Bool, false)
        XCTAssertEqual(result?["isUndefined"] as? Bool, true)
        try await assertNoPageErrors(in: harness)
    }

    func testBeforeFetchResponseSuppressesDisallowedSchemesAndRoutesAllowedSchemes() async throws {
        let harness = try await makeHarness()
        let result = try await js(harness, """
            window.__turboVisits = [];
            window.Turbo = { visit: url => window.__turboVisits.push(url) };
            const fire = to => {
                const event = new CustomEvent("turbo:before-fetch-response", {
                    cancelable: true,
                    detail: { fetchResponse: { header: name => name === "X-Instant-Record-Location" ? to : null } }
                });
                document.dispatchEvent(event);
                return event.defaultPrevented;
            };
            return {
                missingPrevented: fire(null),
                blankPrevented: fire("   "),
                javascriptPrevented: fire("javascript:alert(1)"),
                javascriptUpperPrevented: fire("JAVASCRIPT:void(0)"),
                dataPrevented: fire("data:text/html,<h1>x</h1>"),
                filePrevented: fire("file:///etc/passwd"),
                mailtoPrevented: fire("mailto:test@example.test"),
                localPrevented: fire("instant-record://app/orders/2"),
                httpsPrevented: fire("https://elsewhere.test/ok"),
                relativePrevented: fire("/orders/3"),
                turboVisits: window.__turboVisits
            };
        """) as? [String: Any]

        XCTAssertEqual(result?["missingPrevented"] as? Bool, false)
        XCTAssertEqual(result?["blankPrevented"] as? Bool, false)
        // Any non-blank X-Instant-Record-Location prevents Turbo from rendering the
        // away() 200 stub, while disallowed schemes post no visit.
        XCTAssertEqual(result?["javascriptPrevented"] as? Bool, true)
        XCTAssertEqual(result?["javascriptUpperPrevented"] as? Bool, true)
        XCTAssertEqual(result?["dataPrevented"] as? Bool, true)
        XCTAssertEqual(result?["filePrevented"] as? Bool, true)
        XCTAssertEqual(result?["mailtoPrevented"] as? Bool, true)
        XCTAssertEqual(result?["localPrevented"] as? Bool, true)
        XCTAssertEqual(result?["httpsPrevented"] as? Bool, true)
        XCTAssertEqual(result?["relativePrevented"] as? Bool, true)
        XCTAssertEqual(result?["turboVisits"] as? [String], ["http://localhost:3999/orders/3"])
        try await wait("allowed scheme visits") { harness.visits.count == 3 }
        XCTAssertEqual(harness.visits, [
            "mailto:test@example.test",
            "instant-record://app/orders/2",
            "https://elsewhere.test/ok",
        ])
        try await assertNoPageErrors(in: harness)
    }
}
