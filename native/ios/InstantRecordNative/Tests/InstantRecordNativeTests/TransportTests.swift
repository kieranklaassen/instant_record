import XCTest
@testable import InstantRecordNative

final class TransportTests: XCTestCase {
    func testEveryRequestPassesThroughWhatTheAppPreparesItWith() {
        let transport = Transport(prepare: { $0.setValue("Bearer abc.def", forHTTPHeaderField: "Authorization") })

        let get = transport.request("GET http://example.test/instant_record/events?after=3\nX-Instant-Record-Partition: mailbox_id:support\n\n")
        let post = transport.request("POST http://example.test/instant_record/mutations\nX-Instant-Record-Partition: mailbox_id:support\n\n{\"mutations\":[]}")

        XCTAssertEqual("Bearer abc.def", get?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual("Bearer abc.def", post?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual("mailbox_id:support", get?.value(forHTTPHeaderField: "X-Instant-Record-Partition"))
        XCTAssertEqual("mailbox_id:support", post?.value(forHTTPHeaderField: "X-Instant-Record-Partition"))
        XCTAssertEqual(["GET", "POST"], [get?.httpMethod, post?.httpMethod])
        XCTAssertEqual("{\"mutations\":[]}", post?.httpBody.map { String(decoding: $0, as: UTF8.self) })
        XCTAssertEqual("application/json", post?.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertNil(get?.httpBody)
    }

    func testADownloadCarriesTheHeadersGivenWithItsAddress() {
        var sent: [URLRequest] = []
        let transport = Transport(timeout: 2, prepare: { sent.append($0) })

        // Nothing listens on port 9. What was about to go is what counts.
        XCTAssertNil(transport.download("http://127.0.0.1:9/shell/file?token=x\nX-Instant-Record-Scope: anna\n\n"))
        XCTAssertNil(transport.download("http://127.0.0.1:9/shell/file?token=y"))
        XCTAssertEqual(["/shell/file", "/shell/file"], sent.map { $0.url?.path })
        XCTAssertEqual(["anna", nil], sent.map { $0.value(forHTTPHeaderField: "X-Instant-Record-Scope") })
    }

    func testARequestNobodyPreparedCarriesNoAuthorization() {
        XCTAssertNil(Transport().request("GET http://example.test/events\n")?.value(forHTTPHeaderField: "Authorization"))
    }

    func testAnAnswerIsReadApartIntoItsStatusAndBody() {
        XCTAssertEqual([200, 204, 401, 0], ["200\n{}", "204\n", "401\nno", Transport.offline].map { Reply($0).status })
        XCTAssertEqual([true, true, false, false], ["200\n{}", "204\n", "401\nno", Transport.offline].map { Reply($0).ok })
        XCTAssertEqual("line one\nline two", Reply("200\nline one\nline two").body)
    }

    func testWithNoNetworkTheAppIsToldSoAndNotKeptWaiting() {
        // Nothing listens on port 9, so the connection is refused at once.
        let transport = Transport(timeout: 2)

        XCTAssertEqual(Transport.offline, transport.exchange("GET http://127.0.0.1:9/events\n"))
        XCTAssertEqual(Transport.offline, transport.exchange("nonsense"))
        XCTAssertNil(transport.download("http://127.0.0.1:9/shell/file?token=x"))
        XCTAssertNil(transport.download("not-a-url"))
    }

    func testTheDevEngineAsksTheServerAndSaysWhenItDoesNotAnswer() {
        let engine = HTTPEngine(server: "http://127.0.0.1:9/instant_record", transport: Transport(timeout: 2))

        XCTAssertTrue(engine.boot(database: "") && engine.open(database: ""))
        XCTAssertNil(engine.call("render", "{\"screen\":\"mailbox\",\"params\":{}}"))
        XCTAssertEqual("The server at http://127.0.0.1:9/instant_record did not answer.", engine.error())
        XCTAssertEqual("", engine.call("sync", "http://example.test"))
        XCTAssertFalse(engine.syncs)
    }

    func testParsesCRLFLineAndHeaderEndingsAndPreservesBodyAndCustomContentType() {
        let transport = Transport(prepare: { $0.setValue("Bearer tok", forHTTPHeaderField: "Authorization") })

        let post = transport.request(
            "POST http://example.test/instant_record/mutations\r\n" +
            "X-Instant-Record-Partition: mailbox_id:support\r\n" +
            "Content-Type: text/plain\r\n" +
            "\r\n" +
            "line1\r\nline2"
        )
        XCTAssertEqual("POST", post?.httpMethod)
        XCTAssertEqual("http://example.test/instant_record/mutations", post?.url?.absoluteString)
        XCTAssertEqual("mailbox_id:support", post?.value(forHTTPHeaderField: "X-Instant-Record-Partition"))
        XCTAssertEqual("text/plain", post?.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertEqual("Bearer tok", post?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual("line1\r\nline2", post?.httpBody.map { String(decoding: $0, as: UTF8.self) })

        let get = transport.request("GET http://example.test/instant_record/events\r\nX-Scope: anna\r\n\r\n")
        XCTAssertEqual("GET", get?.httpMethod)
        XCTAssertEqual("http://example.test/instant_record/events", get?.url?.absoluteString)
        XCTAssertEqual("anna", get?.value(forHTTPHeaderField: "X-Scope"))
        XCTAssertNil(get?.httpBody)
        XCTAssertNil(get?.value(forHTTPHeaderField: "Content-Type"))
    }

    func testGetAndHeadSkipBodyCaseInsensitively() {
        let transport = Transport()

        for (raw, expectedMethod) in [
            ("GET http://example.test/events\n", "GET"),
            ("get http://example.test/events\r\n", "GET"),
            ("HEAD http://example.test/ping\n", "HEAD"),
            ("head http://example.test/ping\r\nX-Check: 1\r\n\r\n", "HEAD"),
        ] {
            let req = transport.request(raw)
            XCTAssertNotNil(req, raw)
            XCTAssertEqual(expectedMethod, req?.httpMethod, raw)
            XCTAssertNil(req?.httpBody, raw)
            XCTAssertNil(req?.value(forHTTPHeaderField: "Content-Type"), raw)
        }
    }

    func testCustomContentTypeIsPreservedAndJsonBodyWithBlankLinesIsNotParsedAsHeaders() {
        let transport = Transport()

        let form = transport.request("POST http://example.test/submit\nContent-Type: application/x-www-form-urlencoded\n\na=1&b=2")
        XCTAssertEqual("application/x-www-form-urlencoded", form?.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertEqual("a=1&b=2", form?.httpBody.map { String(decoding: $0, as: UTF8.self) })

        let jsonWithBlankLine = transport.request("POST http://example.test/m\n{\"key\": \"val\"}\n\ntrailing")
        XCTAssertEqual("application/json", jsonWithBlankLine?.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertEqual("{\"key\": \"val\"}\n\ntrailing", jsonWithBlankLine?.httpBody.map { String(decoding: $0, as: UTF8.self) })
    }

    func testMalformedRequestsReturnNil() {
        let transport = Transport()
        for bad in [
            "",
            "\n",
            "\r\n",
            "GET",
            "GET ",
            " http://example.test/events",
            "GET /relative/path",
            "GET not-a-url",
            "GET http://example.test/events extra",
            "BAD@METHOD http://example.test/events",
        ] {
            XCTAssertNil(transport.request(bad), "should reject: \(bad.debugDescription)")
        }
    }

    func testRejectsNonHTTPSchemesAndHostlessURLsWithoutInvokingPrepare() {
        var prepared = 0
        let transport = Transport(prepare: {
            prepared += 1
            $0.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        })

        let rejectedURLs = [
            "file:///etc/passwd",
            "ftp://example.test/a",
            "data:text/plain,hi",
            "javascript:alert(1)",
            "http:///nohost",
            "https://",
            "http://",
        ]

        for url in rejectedURLs {
            XCTAssertNil(transport.request("GET \(url)\n"), "request should reject: \(url)")
            XCTAssertNil(transport.request("POST \(url)\n{}"), "POST should reject: \(url)")
            XCTAssertNil(transport.download(url), "download should reject: \(url)")
        }
        XCTAssertEqual(0, prepared, "prepare must never run for rejected requests or downloads")
    }

    func testAcceptsUppercaseAndMixedCaseHTTPSchemes() {
        let transport = Transport(prepare: { $0.setValue("Bearer ok", forHTTPHeaderField: "Authorization") })

        for raw in [
            "GET HTTP://example.test/events\n",
            "GET HTTPS://example.test/events\n",
            "POST HtTpS://example.test/mutations\n{}",
        ] {
            let req = transport.request(raw)
            XCTAssertNotNil(req, raw)
            XCTAssertEqual("Bearer ok", req?.value(forHTTPHeaderField: "Authorization"), raw)
        }
    }

    func testRejectsControlCharactersInHeaderValuesWhileAllowingHTABAndUTF8() {
        var prepareCalls = 0
        let transport = Transport(prepare: {
            prepareCalls += 1
            $0.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        })

        for badValue in [
            "bad\u{0000}val",
            "bad\rval",
            "bad\u{007F}val",
            "bad\u{0001}val",
            "bad\u{001F}val",
        ] {
            XCTAssertNil(
                transport.request("GET http://example.test/events\nX-Good: ok\nX-Bad: \(badValue)\n\n"),
                "GET must reject invalid header block: \(badValue.debugDescription)"
            )
            XCTAssertNil(
                transport.request("POST http://example.test/m\nX-Good: ok\nX-Bad: \(badValue)\n\nbody"),
                "POST must reject invalid header block without leaking raw headers into body: \(badValue.debugDescription)"
            )
            XCTAssertNil(
                transport.download("http://127.0.0.1:9/shell/file\nX-Bad: \(badValue)\n\n"),
                "download must reject invalid header block: \(badValue.debugDescription)"
            )
        }

        // GET/HEAD with non-empty trailing text that is not a valid header block must also fail closed.
        for badGet in [
            "GET http://example.test/events\nX-Scope: anna\n",
            "GET http://example.test/events\nnot-a-header\n\n",
            "HEAD http://example.test/ping\nX-Scope: anna",
        ] {
            XCTAssertNil(transport.request(badGet), "should reject malformed GET/HEAD trailing text: \(badGet.debugDescription)")
        }
        XCTAssertEqual(0, prepareCalls, "prepare must not run for rejected header blocks")

        let valid = transport.request("GET http://example.test/events\nX-Tab: a\tb\nX-UTF8: café-🚀\n\n")
        XCTAssertEqual("a\tb", valid?.value(forHTTPHeaderField: "X-Tab"))
        XCTAssertEqual("café-🚀", valid?.value(forHTTPHeaderField: "X-UTF8"))
        XCTAssertEqual("Bearer secret", valid?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(1, prepareCalls)
    }

    func testFailsClosedOnMalformedHeaderBlocksAcrossMutatingMethodsWithoutInvokingPrepare() {
        var prepareCalls = 0
        let transport = Transport(prepare: {
            prepareCalls += 1
            $0.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        })

        let malformedExchanges = [
            // Bad header name after a valid header.
            "POST http://example.test/m\nX-Good: ok\nBad Name: val\n\nbody",
            "PUT http://example.test/m\nX-Good: ok\nBad Name: val\n\nbody",
            "PATCH http://example.test/m\nX-Good: ok\nBad Name: val\n\nbody",
            "DELETE http://example.test/m\nX-Good: ok\nBad Name: val\n\nbody",
            // Bad header name on the first line before a blank line or valid header.
            "POST http://example.test/m\nBad Name: val\n\nbody",
            "POST http://example.test/m\nBad Name: val\nX-Good: ok\n\nbody",
            "POST http://example.test/m\nBad@Name: val\n\nbody",
            "POST http://example.test/m\n: val\n\nbody",
            // Line missing ": " after a header has started.
            "POST http://example.test/m\nX-Good: ok\nnot-a-header\n\nbody",
            "POST http://example.test/m\nX-Good: ok\nX-No-Space:val\n\nbody",
            "PATCH http://example.test/m\nX-Good: ok\nnot-a-header\n\nbody",
            // Missing blank-line terminator after a header.
            "POST http://example.test/m\nX-Good: ok\nbody",
            "POST http://example.test/m\nX-Good: ok\n",
            "POST http://example.test/m\nX-Good: ok",
            "POST http://example.test/m\r\nX-Good: ok\r\n",
            "PUT http://example.test/m\nX-Good: ok\nbody",
            // Invalid header value without a blank-line terminator.
            "POST http://example.test/m\nX-Bad: a\u{0000}b",
            "POST http://example.test/m\nX-Bad: a\u{0000}b\n",
            "POST http://example.test/m\nX-Bad: a\u{0001}b\nbody",
            "POST http://example.test/m\nX-Good: ok\nX-Bad: a\u{007F}b",
            "POST http://example.test/m\nX-Bad: a\rb",
            // Control characters or tabs in request target URL.
            "GET http://example.test/events\u{0001}\n",
            "GET http://example.test/events\u{007F}\n",
            "GET http://example.test/events\tfoo\n",
            // GET/HEAD with valid headers followed by non-empty trailing body text.
            "GET http://example.test/events\nX-Scope: anna\n\nextra",
            "GET http://example.test/events\r\nX-Scope: anna\r\n\r\nextra",
            "HEAD http://example.test/ping\nX-Scope: anna\n\nextra",
        ]

        for raw in malformedExchanges {
            XCTAssertNil(transport.request(raw), "must fail closed: \(raw.debugDescription)")
        }
        XCTAssertEqual(0, prepareCalls, "prepare must not run for rejected requests")
    }

    func testPreservesBodyOnlyPostsAndValidHeadersWithEmptyHTABAndUTF8Values() {
        let transport = Transport(prepare: { $0.setValue("Bearer tok", forHTTPHeaderField: "Authorization") })

        let bodyOnlyCases: [(raw: String, expectedBody: String)] = [
            ("POST http://example.test/m\n{\"key\": \"val\"}\n\ntrailing", "{\"key\": \"val\"}\n\ntrailing"),
            ("POST http://example.test/m\n[{\"key\": \"val\"}]\n\ntrailing", "[{\"key\": \"val\"}]\n\ntrailing"),
            ("POST http://example.test/m\n{\"mutations\":[]}", "{\"mutations\":[]}"),
            ("POST http://example.test/m\na=1&b=2", "a=1&b=2"),
            ("POST http://example.test/m\nplain body", "plain body"),
            ("POST http://example.test/m\nplain line 1\n\nplain line 2", "plain line 1\n\nplain line 2"),
        ]

        for (raw, expectedBody) in bodyOnlyCases {
            let req = transport.request(raw)
            XCTAssertNotNil(req, raw)
            XCTAssertEqual("application/json", req?.value(forHTTPHeaderField: "Content-Type"), raw)
            XCTAssertEqual("Bearer tok", req?.value(forHTTPHeaderField: "Authorization"), raw)
            XCTAssertEqual(expectedBody, req?.httpBody.map { String(decoding: $0, as: UTF8.self) }, raw)
        }

        let withValidHeaders = transport.request(
            "POST http://example.test/m\nX-Empty: \nX-Tab: a\tb\nX-UTF8: café-🚀\n\n{\"ok\":true}"
        )
        XCTAssertEqual("", withValidHeaders?.value(forHTTPHeaderField: "X-Empty"))
        XCTAssertEqual("a\tb", withValidHeaders?.value(forHTTPHeaderField: "X-Tab"))
        XCTAssertEqual("café-🚀", withValidHeaders?.value(forHTTPHeaderField: "X-UTF8"))
        XCTAssertEqual("{\"ok\":true}", withValidHeaders?.httpBody.map { String(decoding: $0, as: UTF8.self) })
    }

    func testInvalidTimeoutsFallBackToDefaultWhilePositiveFiniteValuesArePreserved() {
        for invalid in [0.0, -1.0, -5.0, Double.nan, Double.infinity, -Double.infinity] {
            let transport = Transport(timeout: invalid)
            XCTAssertEqual(10, transport.session.configuration.timeoutIntervalForRequest, "timeout \(invalid) should fall back to 10")
        }

        XCTAssertEqual(2.5, Transport(timeout: 2.5).session.configuration.timeoutIntervalForRequest)
        XCTAssertEqual(10, Transport().session.configuration.timeoutIntervalForRequest)
    }

    func testARedirectToAnotherServerGoesWithoutWhatSaysWhoIsAsking() throws {
        let server = URL(string: "http://localhost:3000/files/1")!
        func followed(_ address: String) -> [String: String] {
            var request = URLRequest(url: URL(string: address)!)
            for name in ["Cookie", "Authorization", "X-Instant-Record-Scope", "Accept"] { request.setValue("kept", forHTTPHeaderField: name) }
            return CredentialsStayHome.follow(request, from: server).allHTTPHeaderFields ?? [:]
        }

        XCTAssertEqual(followed("http://localhost:3000/files/2").count, 4)
        XCTAssertEqual(followed("https://storage.example/files/1"), ["Accept": "kept"])
        XCTAssertEqual(followed("http://localhost:4000/files/1"), ["Accept": "kept"])
    }
}
