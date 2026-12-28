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

    func testRejectsMalformedAndUnsafeURLsWithoutInvokingPrepare() {
        var prepared = 0
        let transport = Transport(
            timeout: 1,
            sessionFactory: { configuration in
                configuration.protocolClasses = [FailImmediatelyURLProtocol.self]
                return URLSession(configuration: configuration)
            },
            prepare: {
                prepared += 1
                $0.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
            }
        )

        let rejectedURLs = [
            "https://example.com\\path",
            "https://example.com/a\\b",
            "https://example.com/a\\\u{0301}b",
            "https://example.com/path?q=a\\b",
            "https://example.com/a%ZZb",
            "https://example.com/a%",
            "https://example.com/a%2",
            "https://example.com/a%2Gb",
            "https://example.com/path?q=%ZZ",
            "https://example.com/a%00b",
            "https://example.com/a%09b",
            "https://example.com/a%0Ab",
            "https://example.com/a%0Db",
            "https://example.com/a%1Fb",
            "https://example.com/a%7Fb",
            "https://example.com/a%C2%80b",
            "https://example.com/a%C2%85b",
            "https://example.com/a%C2%9Fb",
            "https://example.com/a%FFb",
            "https://example.com/path?q=%FF",
            "https://example.com/a\u{0080}b",
            "https://example.com/a\u{0085}b",
            "https://example.com/a\u{009F}b",
            "\u{0085}https://example.com/a",
            "\u{00A0}https://example.com/a",
            "https://example.com/a\u{00A0}b",
            "https://example.com/a\u{2028}b",
            "https://example.com/a\u{2029}b",
            "https://example.com/a\u{3000}b",
            "https://example.com:/path",
            "https://example.com:",
            "https://[::1]:/path",
            "https://example.com:0/path",
            "https://example.com:65536/path",
            "https://example.com:bad/path",
            "https://user@example.com/path",
            "https://user:pass@example.com/path",
            "https://@example.com/path",
            "https://:@example.com/path",
            "/relative/path",
            "relative/path",
            "//cdn.example.com/path",
            "?page=2",
            "http:relative/path",
            "https:relative/path",
            "https://café.example.com/path",
            " https://example.com/events",
            "https://example.com/events ",
            "\thttps://example.com/events",
            "https://example.com/events\t",
            "https://example.com/a\u{0600} ",
            "https://example.com/a\u{0600}\t",
        ]

        for url in rejectedURLs {
            XCTAssertNil(transport.request("GET \(url)\n"), "GET request should reject: \(url.debugDescription)")
            XCTAssertNil(transport.request("POST \(url)\n{}"), "POST request should reject: \(url.debugDescription)")
            XCTAssertNil(transport.download(url), "download should reject: \(url.debugDescription)")
        }
        XCTAssertEqual(0, prepared, "prepare must never run for rejected requests or downloads")
        XCTAssertFalse(transport.hasSession, "rejected downloads must not allocate a URLSession")
    }

    func testAcceptsValidWebURLsIncludingPunycodeIDNAndUTF8PathsAndQueries() {
        var prepared = 0
        let transport = Transport(prepare: {
            prepared += 1
            $0.setValue("Bearer ok", forHTTPHeaderField: "Authorization")
        })

        let validCases: [(raw: String, expected: String)] = [
            ("http://example.test/events?after=3", "http://example.test/events?after=3"),
            ("https://example.com:8443/path?q=1#top", "https://example.com:8443/path?q=1#top"),
            ("http://[::1]:3000/api/items", "http://[::1]:3000/api/items"),
            ("https://xn--caf-dma.example.com/path", "https://xn--caf-dma.example.com/path"),
            ("https://xn--bcher-kva.example:8443/café?q=naïve", "https://xn--bcher-kva.example:8443/caf%C3%A9?q=na%C3%AFve"),
            ("https://example.com/café/naïve?q=日本語", "https://example.com/caf%C3%A9/na%C3%AFve?q=%E6%97%A5%E6%9C%AC%E8%AA%9E"),
            ("https://example.com/café?q=a%20b&p=50%25", "https://example.com/caf%C3%A9?q=a%20b&p=50%25"),
        ]

        for (raw, expected) in validCases {
            let get = transport.request("GET \(raw)\n")
            XCTAssertEqual(expected, get?.url?.absoluteString, "GET should accept: \(raw)")
            XCTAssertEqual("Bearer ok", get?.value(forHTTPHeaderField: "Authorization"), raw)

            let post = transport.request("POST \(raw)\n{}")
            XCTAssertEqual(expected, post?.url?.absoluteString, "POST should accept: \(raw)")
            XCTAssertEqual("Bearer ok", post?.value(forHTTPHeaderField: "Authorization"), raw)
        }
        XCTAssertEqual(validCases.count * 2, prepared)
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
            XCTAssertFalse(transport.hasSession)
            XCTAssertEqual(10, transport.session.configuration.timeoutIntervalForRequest, "timeout \(invalid) should fall back to 10")
            XCTAssertTrue(transport.hasSession)
            XCTAssertFalse(transport.session.configuration.waitsForConnectivity)
            XCTAssertTrue(transport.session.delegate is CredentialsStayHome)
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

    func testSessionIsAllocatedLazilyAndSkippedForRequestPreparationCopiesAndInvalidRequests() {
        let factoryCalls = TransportLocked(0)
        let transport = Transport(
            timeout: 4,
            sessionFactory: { configuration in
                factoryCalls.withLock { $0 += 1 }
                return URLSession(configuration: configuration)
            },
            prepare: { $0.setValue("Bearer tok", forHTTPHeaderField: "Authorization") }
        )

        var manual = URLRequest(url: URL(string: "http://example.test/files/1")!)
        transport.prepareRequest(&manual)
        XCTAssertEqual("Bearer tok", manual.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNotNil(transport.request("GET http://example.test/events\n"))
        XCTAssertNotNil(transport.request("POST http://example.test/mutations\n{}"))

        let copy = transport
        let capturedExchange = transport.exchange
        let capturedDownload = transport.download
        XCTAssertEqual(Transport.offline, capturedExchange("nonsense"))
        XCTAssertNil(capturedDownload("not-a-url"))

        XCTAssertFalse(transport.hasSession)
        XCTAssertFalse(copy.hasSession)
        XCTAssertEqual(0, factoryCalls.current)

        let sessionID = ObjectIdentifier(copy.session)
        XCTAssertEqual(1, factoryCalls.current)
        XCTAssertTrue(transport.hasSession)
        XCTAssertTrue(copy.hasSession)
        XCTAssertEqual(sessionID, ObjectIdentifier(transport.session))
        XCTAssertEqual(4, transport.session.configuration.timeoutIntervalForRequest)
        XCTAssertFalse(transport.session.configuration.waitsForConnectivity)
    }

    func testSessionStaysAliveAcrossCopiesAndCapturedExchangeThenInvalidatesOnLastRelease() {
        let host = "transport-lifecycle-\(UUID().uuidString.lowercased()).invalid"
        defer { TransportStubURLProtocol.unregister(host: host) }

        TransportStubURLProtocol.register(host: host) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let auth = request.value(forHTTPHeaderField: "Authorization") ?? ""
            return (response, Data("\(request.url?.path ?? "")|\(auth)".utf8))
        }

        let spy = TransportSessionInvalidationSpy()
        var transport: Transport? = Transport(
            sessionFactory: { configuration in
                configuration.protocolClasses = [TransportStubURLProtocol.self]
                return URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
            },
            prepare: { $0.setValue("Bearer live", forHTTPHeaderField: "Authorization") }
        )
        var copy: Transport? = transport
        var capturedExchange: ((String) -> String)? = transport?.exchange

        XCTAssertFalse(transport!.hasSession)
        let sessionID = ObjectIdentifier(transport!.session)
        XCTAssertTrue(transport!.hasSession)
        XCTAssertTrue(copy!.hasSession)
        XCTAssertEqual(sessionID, ObjectIdentifier(copy!.session))

        // Releasing the original value keeps the shared session alive for the remaining copy and closure.
        transport = nil
        XCTAssertEqual("200\n/from-copy|Bearer live", copy!.exchange("GET http://\(host)/from-copy\n"))

        // Releasing the copy keeps the session alive for the captured `exchange` closure.
        copy = nil
        XCTAssertEqual("200\n/from-closure|Bearer live", capturedExchange!("GET http://\(host)/from-closure\n"))
        XCTAssertTrue(spy.invalidatedIDs.isEmpty)

        let invalidated = expectation(description: "URLSession invalidated after last reference released")
        spy.expectInvalidation(of: [sessionID], fulfilling: invalidated)
        capturedExchange = nil

        wait(for: [invalidated], timeout: 5)
        XCTAssertEqual([sessionID], spy.invalidatedIDs)
        XCTAssertTrue(spy.recordedErrors.allSatisfy { $0 == nil })
    }

    func testDownloadUsesLazySessionAndInvalidatesOnRelease() {
        let host = "transport-download-\(UUID().uuidString.lowercased()).invalid"
        defer { TransportStubURLProtocol.unregister(host: host) }

        let expectedBytes = Data([0x01, 0x02, 0x03, 0xFF])
        TransportStubURLProtocol.register(host: host) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, expectedBytes)
        }

        let spy = TransportSessionInvalidationSpy()
        var transport: Transport? = Transport(sessionFactory: { configuration in
            configuration.protocolClasses = [TransportStubURLProtocol.self]
            return URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
        })

        XCTAssertFalse(transport!.hasSession)
        let downloaded = transport!.download("http://\(host)/shell.sqlite")
        XCTAssertEqual(200, downloaded?.status)
        XCTAssertEqual(expectedBytes, downloaded?.data)
        XCTAssertTrue(transport!.hasSession)

        let sessionID = ObjectIdentifier(transport!.session)
        let invalidated = expectation(description: "Download session invalidated on Transport release")
        spy.expectInvalidation(of: [sessionID], fulfilling: invalidated)
        transport = nil

        wait(for: [invalidated], timeout: 5)
        XCTAssertEqual([sessionID], spy.invalidatedIDs)
    }

    func testDeinitAllowsInFlightTaskToFinishBeforeInvalidating() {
        let host = "transport-inflight-\(UUID().uuidString.lowercased()).invalid"
        defer { TransportStubURLProtocol.unregister(host: host) }

        let taskStarted = expectation(description: "In-flight request entered URLProtocol")
        let releaseResponse = DispatchSemaphore(value: 0)
        defer { releaseResponse.signal() }
        TransportStubURLProtocol.register(host: host) { request in
            taskStarted.fulfill()
            _ = releaseResponse.wait(timeout: .now() + 5)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data("finished".utf8))
        }

        let spy = TransportSessionInvalidationSpy()
        var transport: Transport? = Transport(sessionFactory: { configuration in
            configuration.protocolClasses = [TransportStubURLProtocol.self]
            return URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
        })

        let sessionID = ObjectIdentifier(transport!.session)
        let taskCompleted = expectation(description: "In-flight task finished without cancellation")
        let outcome = TransportLocked<(status: Int?, body: String?, error: Error?)>((nil, nil, nil))

        let request = URLRequest(url: URL(string: "http://\(host)/slow")!)
        transport!.session.dataTask(with: request) { data, response, error in
            outcome.withLock {
                $0 = (
                    (response as? HTTPURLResponse)?.statusCode,
                    data.map { String(decoding: $0, as: UTF8.self) },
                    error
                )
            }
            taskCompleted.fulfill()
        }.resume()

        wait(for: [taskStarted], timeout: 5)

        let invalidated = expectation(description: "Session invalidated after in-flight task finishes")
        spy.expectInvalidation(of: [sessionID], fulfilling: invalidated)

        // Drop the last reference to Transport while the task is still in flight.
        transport = nil
        releaseResponse.signal()

        wait(for: [taskCompleted, invalidated], timeout: 5)
        let result = outcome.current
        XCTAssertEqual(200, result.status)
        XCTAssertEqual("finished", result.body)
        XCTAssertNil(result.error)
        XCTAssertEqual([sessionID], spy.invalidatedIDs)
    }

    func testConcurrentFirstAccessReturnsSameSessionAndInvalidatesLosingRacedSessions() {
        let spy = TransportSessionInvalidationSpy()
        let createdTags = TransportLocked<[String]>([])
        let raceCount = 2
        let arrivedInFactory = DispatchGroup()
        for _ in 0..<raceCount { arrivedInFactory.enter() }
        let factoryEntries = TransportLocked(0)

        var transport: Transport? = Transport(sessionFactory: { configuration in
            let entryIndex = factoryEntries.withLock { count -> Int in
                count += 1
                return count
            }
            if entryIndex <= raceCount {
                arrivedInFactory.leave()
                _ = arrivedInFactory.wait(timeout: .now() + 2)
            }
            let session = URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
            let tag = "session-\(entryIndex)"
            session.sessionDescription = tag
            createdTags.withLock { $0.append(tag) }
            return session
        })

        let workerCount = 4
        let startGate = DispatchGroup()
        startGate.enter()
        let workersDone = DispatchGroup()
        let observedTags = TransportLocked<[String]>([])
        let box = TransportSendableRef(transport!)

        for _ in 0..<workerCount {
            workersDone.enter()
            Thread.detachNewThread {
                startGate.wait()
                let tag = box.transport.session.sessionDescription ?? ""
                observedTags.withLock { $0.append(tag) }
                workersDone.leave()
            }
        }
        startGate.leave()
        XCTAssertEqual(.success, workersDone.wait(timeout: .now() + 5))

        let observed = observedTags.current
        XCTAssertEqual(workerCount, observed.count)
        let uniqueObserved = Set(observed)
        XCTAssertEqual(1, uniqueObserved.count, "All concurrent callers must receive the exact same URLSession")

        let winnerTag = uniqueObserved.first!
        let allCreated = createdTags.current
        XCTAssertGreaterThanOrEqual(allCreated.count, raceCount, "Expected at least \(raceCount) threads to race in sessionFactory")

        let loserTags = Set(allCreated).subtracting([winnerTag])
        XCTAssertFalse(loserTags.isEmpty, "Expected at least one losing raced session")

        let losersInvalidated = expectation(description: "Losing raced sessions invalidated immediately")
        spy.expectInvalidation(ofTags: loserTags, fulfilling: losersInvalidated)
        wait(for: [losersInvalidated], timeout: 5)
        XCTAssertFalse(spy.invalidatedTags.contains(winnerTag), "Winning session must remain valid while Transport is alive")
        XCTAssertEqual(winnerTag, transport!.session.sessionDescription)

        let winnerInvalidated = expectation(description: "Winning session invalidated on final Transport release")
        spy.expectInvalidation(ofTags: [winnerTag], fulfilling: winnerInvalidated)
        // Release both `transport` and the test thread wrapper `box`.
        box.release()
        transport = nil

        wait(for: [winnerInvalidated], timeout: 5)
        XCTAssertEqual(Set(allCreated), Set(spy.invalidatedTags))
        XCTAssertEqual(allCreated.count, spy.invalidatedTags.count)
    }

    func testSessionBoxInjectedSessionInvalidatesAtMostOnceAndRejectsPostInvalidationAccess() {
        let spy = TransportSessionInvalidationSpy()
        let session = URLSession(configuration: .ephemeral, delegate: spy, delegateQueue: nil)
        session.sessionDescription = "injected"
        let sessionID = ObjectIdentifier(session)

        var box: SessionBox? = SessionBox(session: session, invalidation: .cancelTasks)
        XCTAssertTrue(box!.hasSession)
        XCTAssertFalse(box!.isInvalidated)
        XCTAssertEqual(sessionID, box!.activeSession().map(ObjectIdentifier.init))

        let invalidated = expectation(description: "Injected session invalidated once")
        spy.expectInvalidation(of: [sessionID], fulfilling: invalidated)

        box!.invalidate()
        box!.invalidate()
        XCTAssertFalse(box!.hasSession)
        XCTAssertTrue(box!.isInvalidated)
        XCTAssertNil(box!.activeSession())

        box = nil
        wait(for: [invalidated], timeout: 5)
        XCTAssertEqual([sessionID], spy.invalidatedIDs)
        XCTAssertEqual(["injected"], spy.invalidatedTags)
    }

    func testSessionBoxInvalidatedBeforeFirstAccessNeverCallsFactory() {
        let factoryCalls = TransportLocked(0)
        var box: SessionBox? = SessionBox(invalidation: .cancelTasks) {
            factoryCalls.withLock { $0 += 1 }
            return URLSession(configuration: .ephemeral)
        }

        XCTAssertFalse(box!.hasSession)
        XCTAssertFalse(box!.isInvalidated)

        box!.invalidate()
        XCTAssertFalse(box!.hasSession)
        XCTAssertTrue(box!.isInvalidated)
        XCTAssertNil(box!.activeSession())
        XCTAssertEqual(0, factoryCalls.current)

        box = nil
        XCTAssertEqual(0, factoryCalls.current)
    }

    func testSessionBoxInvalidateRacingWithFactoryImmediatelyInvalidatesCreatedSession() {
        let spy = TransportSessionInvalidationSpy()
        let enteredFactory = DispatchSemaphore(value: 0)
        let releaseFactory = DispatchSemaphore(value: 0)
        defer { releaseFactory.signal() }

        let createdID = TransportLocked<ObjectIdentifier?>(nil)
        var box: SessionBox? = SessionBox(invalidation: .cancelTasks) {
            enteredFactory.signal()
            _ = releaseFactory.wait(timeout: .now() + 5)
            let session = URLSession(configuration: .ephemeral, delegate: spy, delegateQueue: nil)
            session.sessionDescription = "raced-during-invalidate"
            createdID.withLock { $0 = ObjectIdentifier(session) }
            return session
        }
        weak let weakBox = box

        let threadBox = TransportLocked<SessionBox?>(box)
        let callerDone = DispatchGroup()
        let returnedSession = TransportLocked<URLSession?>(nil)
        callerDone.enter()
        Thread.detachNewThread {
            defer { callerDone.leave() }
            let result: URLSession? = {
                guard let current = threadBox.current else { return nil }
                return current.activeSession()
            }()
            returnedSession.withLock { $0 = result }
        }

        XCTAssertEqual(.success, enteredFactory.wait(timeout: .now() + 5))
        box!.invalidate()
        XCTAssertTrue(box!.isInvalidated)
        XCTAssertFalse(box!.hasSession)

        let invalidated = expectation(description: "Raced session invalidated immediately")
        spy.expectInvalidation(ofTags: ["raced-during-invalidate"], fulfilling: invalidated)
        releaseFactory.signal()

        XCTAssertEqual(.success, callerDone.wait(timeout: .now() + 5))
        XCTAssertNil(returnedSession.current, "activeSession() must return nil when invalidated mid-factory")
        XCTAssertFalse(box!.hasSession)
        XCTAssertNil(box!.activeSession())

        threadBox.withLock { $0 = nil }
        box = nil
        XCTAssertNil(weakBox, "SessionBox should deallocate once released")
        wait(for: [invalidated], timeout: 5)
        XCTAssertEqual(["raced-during-invalidate"], spy.invalidatedTags)
        XCTAssertEqual([createdID.current!], spy.invalidatedIDs)
    }

    func testExchangeReturnsOfflineWhenErrorFollowsPartialResponse() {
        let host = "transport-exchange-partial-error-\(UUID().uuidString.lowercased()).invalid"
        defer { TransportStubURLProtocol.unregister(host: host) }

        TransportStubURLProtocol.registerAction(host: host) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch request.url?.path {
            case "/truncated":
                return .failAfterResponse(response, Data("{\"partial\":true".utf8), URLError(.networkConnectionLost))
            case "/cancelled":
                return .failAfterResponse(response, Data("{\"partial\":true".utf8), URLError(.cancelled))
            default:
                return .finish(response, Data("{\"ok\":true}".utf8))
            }
        }

        let transport = Transport(sessionFactory: { configuration in
            configuration.protocolClasses = [TransportStubURLProtocol.self]
            return URLSession(configuration: configuration)
        })

        XCTAssertEqual(Transport.offline, transport.exchange("GET http://\(host)/truncated\n"))
        XCTAssertEqual(Transport.offline, transport.exchange("GET http://\(host)/cancelled\n"))
        XCTAssertEqual("200\n{\"ok\":true}", transport.exchange("GET http://\(host)/ok\n"))
    }

    func testDownloadReturnsNilWhenErrorFollowsPartialResponse() {
        let host = "transport-download-partial-error-\(UUID().uuidString.lowercased()).invalid"
        defer { TransportStubURLProtocol.unregister(host: host) }

        let partialBytes = Data([0x53, 0x51, 0x4C, 0x69])
        let fullBytes = Data([0x01, 0x02, 0x03, 0x04])
        TransportStubURLProtocol.registerAction(host: host) { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            switch request.url?.path {
            case "/truncated.sqlite":
                return .failAfterResponse(response, partialBytes, URLError(.networkConnectionLost))
            case "/cancelled.sqlite":
                return .failAfterResponse(response, partialBytes, URLError(.cancelled))
            default:
                return .finish(response, fullBytes)
            }
        }

        let transport = Transport(sessionFactory: { configuration in
            configuration.protocolClasses = [TransportStubURLProtocol.self]
            return URLSession(configuration: configuration)
        })

        XCTAssertNil(transport.download("http://\(host)/truncated.sqlite"))
        XCTAssertNil(transport.download("http://\(host)/cancelled.sqlite"))
        let downloaded = transport.download("http://\(host)/ok.sqlite")
        XCTAssertEqual(200, downloaded?.status)
        XCTAssertEqual(fullBytes, downloaded?.data)
    }
}

private final class TransportLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        value = initial
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&value) }
    }

    var current: Value {
        lock.withLock { value }
    }
}

private final class TransportSendableRef: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Transport?

    init(_ transport: Transport) {
        stored = transport
    }

    var transport: Transport {
        lock.withLock { stored! }
    }

    func release() {
        lock.withLock { stored = nil }
    }
}

private final class TransportSessionInvalidationSpy: NSObject, URLSessionDelegate, @unchecked Sendable {
    private struct Waiter {
        let required: Set<ObjectIdentifier>
        let expectation: XCTestExpectation
    }

    private struct TagWaiter {
        let required: Set<String>
        let expectation: XCTestExpectation
    }

    private let lock = NSLock()
    private var invalidated: [ObjectIdentifier] = []
    private var tags: [String] = []
    private var errors: [Error?] = []
    private var waiters: [Waiter] = []
    private var tagWaiters: [TagWaiter] = []

    var invalidatedIDs: [ObjectIdentifier] {
        lock.withLock { invalidated }
    }

    var invalidatedTags: [String] {
        lock.withLock { tags }
    }

    var recordedErrors: [Error?] {
        lock.withLock { errors }
    }

    func expectInvalidation(of ids: Set<ObjectIdentifier>, fulfilling expectation: XCTestExpectation) {
        let alreadySatisfied: Bool = lock.withLock {
            if ids.isSubset(of: invalidated) {
                return true
            }
            waiters.append(Waiter(required: ids, expectation: expectation))
            return false
        }
        if alreadySatisfied {
            expectation.fulfill()
        }
    }

    func expectInvalidation(ofTags requiredTags: Set<String>, fulfilling expectation: XCTestExpectation) {
        let alreadySatisfied: Bool = lock.withLock {
            if requiredTags.isSubset(of: tags) {
                return true
            }
            tagWaiters.append(TagWaiter(required: requiredTags, expectation: expectation))
            return false
        }
        if alreadySatisfied {
            expectation.fulfill()
        }
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        let id = ObjectIdentifier(session)
        let tag = session.sessionDescription
        let ready: [XCTestExpectation] = lock.withLock {
            invalidated.append(id)
            if let tag, !tag.isEmpty {
                tags.append(tag)
            }
            errors.append(error)
            var matched: [XCTestExpectation] = []
            waiters.removeAll { waiter in
                if waiter.required.isSubset(of: invalidated) {
                    matched.append(waiter.expectation)
                    return true
                }
                return false
            }
            tagWaiters.removeAll { waiter in
                if waiter.required.isSubset(of: tags) {
                    matched.append(waiter.expectation)
                    return true
                }
                return false
            }
            return matched
        }
        for expectation in ready {
            expectation.fulfill()
        }
    }
}

private final class TransportStubRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [String: TransportStubURLProtocol.ActionHandler] = [:]

    func register(host: String, handler: @escaping TransportStubURLProtocol.ActionHandler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func handler(for host: String) -> TransportStubURLProtocol.ActionHandler? {
        lock.withLock { handlers[host] }
    }
}

private final class TransportStubURLProtocol: URLProtocol {
    enum Action: Sendable {
        case finish(URLResponse, Data)
        case failAfterResponse(URLResponse, Data, Error)
    }

    typealias Handler = @Sendable (URLRequest) -> (URLResponse, Data)
    typealias ActionHandler = @Sendable (URLRequest) -> Action

    private static let registry = TransportStubRegistry()

    static func register(host: String, handler: @escaping Handler) {
        registerAction(host: host) { request in
            let (response, data) = handler(request)
            return .finish(response, data)
        }
    }

    static func registerAction(host: String, handler: @escaping ActionHandler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host, let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        switch handler(request) {
        case .finish(let response, let data):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .failAfterResponse(let response, let data, let error):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class FailImmediatelyURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }
    override func stopLoading() {}
}
