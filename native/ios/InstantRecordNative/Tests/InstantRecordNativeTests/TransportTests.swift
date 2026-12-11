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
}
