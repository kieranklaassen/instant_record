import Foundation
import XCTest
@testable import InstantRecordNative

final class StreamClientTests: XCTestCase {
    private static let second: UInt64 = 1_000_000_000

    func testDeliversMultipleEventsWithLFLineEndings() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/lf.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[(event: String, store: AppHost.Store)]>([])
        let done = expectation(description: "two LF events delivered")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\nevent: change\ndata: {\"n\":1}\n\nid: 2\nevent: change\ndata: {\"n\":2}\n\n")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, eventStore in
                delivered.withLock { $0.append((event, eventStore)) }
            },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let items = delivered.current
        XCTAssertEqual(
            [
                "id: 1\nevent: change\ndata: {\"n\":1}\n\n",
                "id: 2\nevent: change\ndata: {\"n\":2}\n\n",
            ],
            items.map(\.event)
        )
        XCTAssertEqual([store, store], items.map(\.store))
    }

    func testDeliversMultipleEventsWithCRLFLineEndings() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/crlf.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[String]>([])
        let done = expectation(description: "two CRLF events delivered")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\r\nevent: change\r\ndata: {\"n\":1}\r\n\r\nid: 2\r\nevent: change\r\ndata: {\"n\":2}\r\n\r\n")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                "id: 1\nevent: change\ndata: {\"n\":1}\n\n",
                "id: 2\nevent: change\ndata: {\"n\":2}\n\n",
            ],
            delivered.current
        )
    }

    func testHandlesCRLineEndingsIgnoresEmptyFramesAndDiscardsIncompleteTrailingEvent() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/cr.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[String]>([])
        let done = expectation(description: "CR stream finished")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("\r\n\r\n\n\nid: 1\rdata: {\"n\":1}\r\r\r\n\r\nid: 2\r\ndata: {\"n\":2}\n\r\nid: 3\ndata: {\"partial\":")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                "id: 1\ndata: {\"n\":1}\n\n",
                "id: 2\ndata: {\"n\":2}\n\n",
            ],
            delivered.current
        )
    }

    func testForwardsStoreHeadersAndTransportPrepareHeadersOnOutgoingGetRequest() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(
            database: "/tmp/headers.sqlite3",
            endpoint: "http://\(host)/instant_record",
            headers: [
                "X-Instant-Record-Partition": "mailbox_id:support",
                "X-Custom-Tenant": "acme",
            ]
        )
        let captured = Locked<URLRequest?>(nil)
        let done = expectation(description: "request captured")

        StreamStubURLProtocol.register(id: host) { request, stub in
            captured.withLock { $0 = request }
            stub.sendResponse(statusCode: 200)
            stub.finish()
        }

        let transport = Transport(prepare: {
            $0.setValue("Bearer token-123", forHTTPHeaderField: "Authorization")
        })
        let client = StreamClient(
            transport: transport,
            address: { ("\(store.endpoint)/events?after=42", store) },
            feed: { _, _ in },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let request = captured.current
        XCTAssertEqual("GET", request?.httpMethod)
        XCTAssertEqual("http://\(host)/instant_record/events?after=42", request?.url?.absoluteString)
        XCTAssertEqual("mailbox_id:support", request?.value(forHTTPHeaderField: "X-Instant-Record-Partition"))
        XCTAssertEqual("acme", request?.value(forHTTPHeaderField: "X-Custom-Tenant"))
        XCTAssertEqual("Bearer token-123", request?.value(forHTTPHeaderField: "Authorization"))
    }

    func testPassesExactStoreCapturedWithEachRequestToFeed() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let firstStore = AppHost.Store(database: "/tmp/first.sqlite3", endpoint: "http://\(host)/first", headers: ["X-Store": "first"])
        let secondStore = AppHost.Store(database: "/tmp/second.sqlite3", endpoint: "http://\(host)/second", headers: ["X-Store": "second"])
        let currentStore = Locked<AppHost.Store>(firstStore)
        let delivered = Locked<[(event: String, store: AppHost.Store)]>([])
        let done = expectation(description: "two stores delivered")

        StreamStubURLProtocol.register(id: host) { request, stub in
            stub.sendResponse(statusCode: 200)
            if request.url?.path.hasPrefix("/first") == true {
                // Switch the active store before the first request's bytes arrive.
                currentStore.withLock { $0 = secondStore }
                stub.send("id: 1\ndata: {\"from\":\"first\"}\n\n")
            } else {
                stub.send("id: 2\ndata: {\"from\":\"second\"}\n\n")
            }
            stub.finish()
        }

        let sleepCount = Locked(0)
        let client = StreamClient(
            transport: Transport(),
            address: {
                let store = currentStore.current
                return ("\(store.endpoint)/events?after=0", store)
            },
            feed: { event, store in
                delivered.withLock { $0.append((event, store)) }
            },
            session: makeSession(),
            sleep: { _ in
                let count = sleepCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count >= 2 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let items = delivered.current
        XCTAssertEqual(2, items.count)
        XCTAssertEqual("id: 1\ndata: {\"from\":\"first\"}\n\n", items[0].event)
        XCTAssertEqual(firstStore, items[0].store)
        XCTAssertEqual("id: 2\ndata: {\"from\":\"second\"}\n\n", items[1].event)
        XCTAssertEqual(secondStore, items[1].store)
    }

    func testBackoffResetsToFiveSecondsAfterAcceptedConnectionDropsMidStream() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/reset.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let sleeps = Locked<[UInt64]>([])
        let delivered = Locked<[String]>([])
        let dropGate = Locked<(@Sendable () -> Void)?>(nil)
        let done = expectation(description: "backoff reset observed after mid-stream drop")

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            switch attempt {
            case 1, 2:
                // Build backoff up to 20s (sleeps 5s then 10s).
                stub.fail(URLError(.cannotConnectToHost))
            case 3:
                // Accept 200, deliver one event, then drop mid-stream once feed has run.
                stub.sendResponse(statusCode: 200)
                dropGate.withLock { $0 = { stub.fail(URLError(.networkConnectionLost)) } }
                stub.send("id: 7\ndata: {\"live\":true}\n\n")
            default:
                stub.fail(URLError(.cannotConnectToHost))
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
                let trigger = dropGate.withLock { gate -> (@Sendable () -> Void)? in
                    let action = gate
                    gate = nil
                    return action
                }
                trigger?()
            },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 4 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(["id: 7\ndata: {\"live\":true}\n\n"], delivered.current)
        XCTAssertEqual(
            [5 * Self.second, 10 * Self.second, 5 * Self.second, 10 * Self.second],
            sleeps.current
        )
    }

    func testExponentialBackoffCapsAtSixtySecondsOnRepeatedFailures() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/backoff.sqlite3", endpoint: "http://\(host)/instant_record")
        let sleeps = Locked<[UInt64]>([])
        let done = expectation(description: "six backoff sleeps recorded")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.fail(URLError(.timedOut))
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { _, _ in XCTFail("failed requests must not feed events") },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 6 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                5 * Self.second,
                10 * Self.second,
                20 * Self.second,
                40 * Self.second,
                60 * Self.second,
                60 * Self.second,
            ],
            sleeps.current
        )
    }

    func testNon2xxStatusTriggersBackoffWithoutFeedingBody() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/non2xx.sqlite3", endpoint: "http://\(host)/instant_record")
        let sleeps = Locked<[UInt64]>([])
        let fed = Locked<[String]>([])
        let done = expectation(description: "non-2xx backoff recorded")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 503)
            stub.send("id: 99\ndata: {\"should_not_feed\":true}\n\n")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                fed.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 2 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertTrue(fed.current.isEmpty)
        XCTAssertEqual([5 * Self.second, 10 * Self.second], sleeps.current)
    }

    func testStartIsIdempotentAndStopCancelsCleanlyWithoutFurtherDeliveries() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/lifecycle.sqlite3", endpoint: "http://\(host)/instant_record")
        let requestCount = Locked(0)
        let delivered = Locked<[String]>([])
        let activeStub = Locked<StreamStubHandle?>(nil)
        let firstDelivered = expectation(description: "first live event delivered")
        let cancelled = expectation(description: "in-flight stream cancelled by stop")

        StreamStubURLProtocol.register(id: host) { _, stub in
            requestCount.withLock { $0 += 1 }
            activeStub.withLock { $0 = stub }
            stub.whenStopped { cancelled.fulfill() }
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"first\":true}\n\n")
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                let count = delivered.withLock { list -> Int in
                    list.append(event)
                    return list.count
                }
                if count == 1 {
                    firstDelivered.fulfill()
                }
            },
            session: makeSession(),
            sleep: { _ in try await Self.waitForCancellation() }
        )

        client.start()
        client.start()
        client.start()

        await fulfillment(of: [firstDelivered], timeout: 5)
        XCTAssertEqual(1, requestCount.current)

        client.stop()
        await fulfillment(of: [cancelled], timeout: 5)

        // Any bytes arriving after stop must never be delivered.
        activeStub.current?.send("id: 2\ndata: {\"after_stop\":true}\n\n")
        activeStub.current?.finish()
        await Task.yield()

        XCTAssertEqual(["id: 1\ndata: {\"first\":true}\n\n"], delivered.current)
        XCTAssertEqual(1, requestCount.current)
    }

    func testDeinitInvalidatesSessionWhileStopKeepsSessionReusable() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/deinit.sqlite3", endpoint: "http://\(host)/instant_record")
        let invalidated = Locked(false)
        let invalidatedExpectation = expectation(description: "URLSession invalidated on deinit")
        let firstRun = expectation(description: "first start delivered")
        let secondRun = expectation(description: "second start after stop delivered")
        let delivered = Locked<[String]>([])

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"ok\":true}\n\n")
            stub.finish()
        }

        let spy = SessionInvalidationSpy {
            invalidated.withLock { $0 = true }
            invalidatedExpectation.fulfill()
        }
        let session = makeSession(delegate: spy)

        let holder = LifetimeBox(
            StreamClient(
                transport: Transport(),
                address: { ("\(store.endpoint)/events?after=0", store) },
                feed: { event, _ in
                    let count = delivered.withLock { list -> Int in
                        list.append(event)
                        return list.count
                    }
                    if count == 1 { firstRun.fulfill() }
                    if count == 2 { secondRun.fulfill() }
                },
                session: session,
                sleep: { _ in try await Self.waitForCancellation() }
            )
        )

        holder.value?.start()
        await fulfillment(of: [firstRun], timeout: 5)
        holder.value?.stop()
        XCTAssertNotNil(holder.weakValue)
        XCTAssertFalse(invalidated.current, "stop() must keep the URLSession alive for a later start()")

        holder.value?.start()
        await fulfillment(of: [secondRun], timeout: 5)
        holder.value?.stop()
        XCTAssertNotNil(holder.weakValue)
        XCTAssertFalse(invalidated.current)

        holder.release()
        XCTAssertNil(holder.weakValue, "StreamClient should deallocate immediately once released")
        await fulfillment(of: [invalidatedExpectation], timeout: 5)
        XCTAssertTrue(invalidated.current)
    }

    func testDeinitWhileRunningCancelsInFlightStreamAndInvalidatesSession() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/deinit-running.sqlite3", endpoint: "http://\(host)/instant_record")
        let liveEventDelivered = expectation(description: "live stream delivered initial event and stayed open")
        let cancelled = expectation(description: "in-flight stream cancelled on deinit")
        let invalidated = expectation(description: "URLSession invalidated on deinit")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.whenStopped { cancelled.fulfill() }
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"live\":true}\n\n")
        }

        let spy = SessionInvalidationSpy { invalidated.fulfill() }
        let delivered = Locked(0)
        let holder = LifetimeBox(
            StreamClient(
                transport: Transport(),
                address: { ("\(store.endpoint)/events?after=0", store) },
                feed: { _, _ in
                    let count = delivered.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 { liveEventDelivered.fulfill() }
                },
                session: makeSession(delegate: spy),
                sleep: { _ in try await Self.waitForCancellation() }
            )
        )

        holder.value?.start()
        await fulfillment(of: [liveEventDelivered], timeout: 5)
        XCTAssertNotNil(holder.weakValue, "StreamClient must remain alive until explicitly released")

        holder.release()
        XCTAssertNil(holder.weakValue, "StreamClient should deallocate immediately once released")
        await fulfillment(of: [cancelled, invalidated], timeout: 5)
    }

    func testExchangeFailsClosedOnInvalidAddressesAndHeadersWhileAllowingValidHeaders() async {
        for badAddress in [
            "",
            "http://example.test/events\nX-Evil: 1",
            "http://example.test/events\rX-Evil: 1",
            "http://example.test/events\r\nAuthorization: Bearer evil",
            "http://example.test/events\0tail",
            "http://example.test/events\u{0001}tail",
            "http://example.test/events\u{001F}tail",
            "http://example.test/events\u{007F}tail",
            "http://example.test/events extra",
            "http://example.test/events\tfoo",
        ] {
            XCTAssertNil(StreamClient.exchange(address: badAddress, headers: [:]), "must reject address: \(badAddress.debugDescription)")
        }

        let invalidHeaderSets: [[String: String]] = [
            ["X-Instant-Record-Partition": "team:1", "X-CRLF": "ok\r\nAuthorization: Bearer evil"],
            ["X-Instant-Record-Partition": "team:1", "X-LF": "line1\nline2"],
            ["X-Instant-Record-Partition": "team:1", "X-CR": "a\rb"],
            ["X-Instant-Record-Partition": "team:1", "X-NUL": "a\0b"],
            ["X-Instant-Record-Partition": "team:1", "X-C0": "a\u{0001}b"],
            ["X-Instant-Record-Partition": "team:1", "X-US": "a\u{001F}b"],
            ["X-Instant-Record-Partition": "team:1", "X-DEL": "a\u{007F}b"],
            ["X-Instant-Record-Partition": "team:1", "Bad Name": "value"],
            ["X-Instant-Record-Partition": "team:1", "Bad@Name": "value"],
            ["X-Instant-Record-Partition": "team:1", "": "value"],
        ]
        for badHeaders in invalidHeaderSets {
            XCTAssertNil(
                StreamClient.exchange(address: "http://example.test/events?after=0", headers: badHeaders),
                "must fail closed for invalid headers: \(badHeaders)"
            )
        }

        XCTAssertEqual(
            StreamClient.exchange(
                address: "http://example.test/events?after=0",
                headers: [
                    "X-Instant-Record-Partition": "team:1",
                    "X-Empty": "",
                    "X-Tab": "a\tb",
                    "X-UTF8": "café-🚀",
                ]
            ),
            "GET http://example.test/events?after=0\nX-Empty: \nX-Instant-Record-Partition: team:1\nX-Tab: a\tb\nX-UTF8: café-🚀\n\n"
        )

        // Follow loop must send zero requests and skip prepare when any store header is invalid.
        let badHost = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: badHost) }

        let invalidStore = AppHost.Store(
            database: "/tmp/invalid-headers.sqlite3",
            endpoint: "http://\(badHost)/instant_record",
            headers: [
                "X-Instant-Record-Partition": "mailbox:ops",
                "X-C0": "bad\u{0001}value",
            ]
        )
        let badRequests = Locked(0)
        let prepareCalls = Locked(0)
        let sleptOnInvalid = expectation(description: "follow loop slept without sending request")

        StreamStubURLProtocol.register(id: badHost) { _, stub in
            badRequests.withLock { $0 += 1 }
            stub.sendResponse(statusCode: 200)
            stub.finish()
        }

        let badClient = StreamClient(
            transport: Transport(prepare: { _ in
                prepareCalls.withLock { $0 += 1 }
            }),
            address: { ("\(invalidStore.endpoint)/events?after=0", invalidStore) },
            feed: { _, _ in },
            session: makeSession(),
            sleep: { _ in
                sleptOnInvalid.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { badClient.stop() }

        badClient.start()
        await fulfillment(of: [sleptOnInvalid], timeout: 5)
        badClient.stop()

        XCTAssertEqual(0, badRequests.current, "follow loop must not send requests with invalid headers")
        XCTAssertEqual(0, prepareCalls.current, "transport prepare must not run when headers are invalid")

        // Valid headers including empty string, HTAB, and UTF-8 values still connect.
        let validHost = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: validHost) }

        let validStore = AppHost.Store(
            database: "/tmp/valid-headers.sqlite3",
            endpoint: "http://\(validHost)/instant_record",
            headers: [
                "X-Instant-Record-Partition": "mailbox:ops",
                "X-Empty": "",
                "X-Tab": "a\tb",
                "X-UTF8": "café-🚀",
            ]
        )
        let captured = Locked<URLRequest?>(nil)
        let done = expectation(description: "valid request captured")

        StreamStubURLProtocol.register(id: validHost) { request, stub in
            captured.withLock { $0 = request }
            stub.sendResponse(statusCode: 200)
            stub.finish()
        }

        let validClient = StreamClient(
            transport: Transport(),
            address: { ("\(validStore.endpoint)/events?after=0", validStore) },
            feed: { _, _ in },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { validClient.stop() }

        validClient.start()
        await fulfillment(of: [done], timeout: 5)
        validClient.stop()

        let request = captured.current
        XCTAssertEqual("mailbox:ops", request?.value(forHTTPHeaderField: "X-Instant-Record-Partition"))
        XCTAssertEqual("", request?.value(forHTTPHeaderField: "X-Empty"))
        XCTAssertEqual("a\tb", request?.value(forHTTPHeaderField: "X-Tab"))
        XCTAssertEqual("café-🚀", request?.value(forHTTPHeaderField: "X-UTF8"))
    }

    func testStopCalledInsideFeedPreventsFurtherEventsAndPostStreamSleep() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/reentrant-stop.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[String]>([])
        let sleepCalls = Locked(0)
        let firstFed = expectation(description: "first event fed and stop invoked")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"n\":1}\n\nid: 2\ndata: {\"n\":2}\n\n")
            stub.finish()
        }

        let clientBox = Locked<StreamClient?>(nil)
        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
                clientBox.current?.stop()
                firstFed.fulfill()
            },
            session: makeSession(),
            sleep: { _ in
                sleepCalls.withLock { $0 += 1 }
                try await Self.waitForCancellation()
            }
        )
        clientBox.withLock { $0 = client }
        defer {
            client.stop()
            clientBox.withLock { $0 = nil }
        }

        client.start()
        await fulfillment(of: [firstFed], timeout: 5)
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(["id: 1\ndata: {\"n\":1}\n\n"], delivered.current)
        XCTAssertEqual(0, sleepCalls.current)
    }

    func testConcurrentStartAndStopCallsAreThreadSafe() async {
        let client = StreamClient(
            transport: Transport(),
            address: { nil },
            feed: { _, _ in },
            session: makeSession(),
            sleep: { _ in try await Self.waitForCancellation() }
        )
        defer { client.stop() }

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask {
                    if i.isMultiple(of: 2) {
                        client.start()
                    } else {
                        client.stop()
                    }
                }
            }
        }
        client.stop()
    }

    func testStripsSingleLeadingUTF8BOMOnLiveStream() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/bom-live.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[String]>([])
        let done = expectation(description: "BOM-prefixed stream delivered")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("\u{FEFF}id: 1\ndata: {\"ok\":true}\n\n\u{FEFF}id: 2\ndata: {\"keep\":true}\n\n")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                "id: 1\ndata: {\"ok\":true}\n\n",
                "\u{FEFF}id: 2\ndata: {\"keep\":true}\n\n",
            ],
            delivered.current
        )
    }

    func testFrameDecoderEnforcesMaxFrameBytesAndReleasesStorageOnOverflow() throws {
        // Exact limit: "data: 01234567\n\n" is 16 normalized bytes.
        var exactDecoder = StreamClient.FrameDecoder(maxFrameBytes: 16)
        let exactLF = Array("data: 01234567\n\n".utf8)
        XCTAssertEqual(16, exactLF.count)
        XCTAssertEqual(["data: 01234567\n\n"], try decodeAll(exactLF, with: &exactDecoder))

        // CRLF normalizes to 16 bytes even though wire length is 18 bytes.
        let exactCRLF = Array("data: 01234567\r\n\r\n".utf8)
        XCTAssertEqual(["data: 01234567\n\n"], try decodeAll(exactCRLF, with: &exactDecoder))

        // Leading/inter-frame empty lines do not consume budget or grow capacity.
        var blankDecoder = StreamClient.FrameDecoder(maxFrameBytes: 16)
        let leadingBlanks = Array(repeating: UInt8(10), count: 64) + Array("\r\n\r\n\r\r".utf8)
        XCTAssertEqual([], try decodeAll(leadingBlanks, with: &blankDecoder))
        XCTAssertEqual(0, blankDecoder.bufferCapacity)
        XCTAssertEqual(["data: 01234567\n\n"], try decodeAll(exactLF, with: &blankDecoder))

        // One byte over on the closing newline fails cleanly and releases storage.
        var newlineOverflow = StreamClient.FrameDecoder(maxFrameBytes: 16)
        let overByNewline = Array("data: 012345678\n\n".utf8)
        XCTAssertThrowsError(try decodeAll(overByNewline, with: &newlineOverflow)) { error in
            XCTAssertEqual(error as? StreamClient.StreamError, .frameTooLarge(limit: 16))
        }
        XCTAssertEqual(0, newlineOverflow.bufferCapacity)

        // One byte over on a payload byte (stalled/unterminated frame) fails immediately.
        var payloadOverflow = StreamClient.FrameDecoder(maxFrameBytes: 16)
        let stalled = Array(repeating: UInt8(ascii: "x"), count: 17)
        XCTAssertThrowsError(try decodeAll(stalled, with: &payloadOverflow)) { error in
            XCTAssertEqual(error as? StreamClient.StreamError, .frameTooLarge(limit: 16))
        }
        XCTAssertEqual(0, payloadOverflow.bufferCapacity)

        // Non-positive limits fall back safely to defaultMaxFrameBytes.
        XCTAssertEqual(StreamClient.defaultMaxFrameBytes, StreamClient.FrameDecoder(maxFrameBytes: 0).maxFrameBytes)
        XCTAssertEqual(StreamClient.defaultMaxFrameBytes, StreamClient.FrameDecoder(maxFrameBytes: -128).maxFrameBytes)
        XCTAssertEqual(0, StreamClient.FrameDecoder(retainedCapacityLimit: -1).retainedCapacityLimit)
    }

    func testFrameDecoderShrinksBackingCapacityAfterOversizedNormalFrame() throws {
        var decoder = StreamClient.FrameDecoder(
            maxFrameBytes: 64 * 1024,
            retainedCapacityLimit: StreamClient.retainedBufferCapacityLimit
        )

        // A small frame retains its modest backing capacity for reuse.
        let small = Array("id: 1\ndata: {\"ok\":true}\n\n".utf8)
        XCTAssertEqual(["id: 1\ndata: {\"ok\":true}\n\n"], try decodeAll(small, with: &decoder))
        let smallCapacity = decoder.bufferCapacity
        XCTAssertGreaterThan(smallCapacity, 0)
        XCTAssertLessThanOrEqual(smallCapacity, StreamClient.retainedBufferCapacityLimit)

        // A large valid frame (> 16 KiB) emits cleanly and releases its excess allocation.
        let largePayload = String(repeating: "a", count: 32 * 1024)
        let largeFrame = "id: 2\ndata: \(largePayload)\n\n"
        XCTAssertEqual([largeFrame], try decodeAll(Array(largeFrame.utf8), with: &decoder))
        XCTAssertEqual(0, decoder.bufferCapacity, "backing storage exceeding retainedBufferCapacityLimit must be released")

        // A subsequent small frame re-allocates only a modest buffer.
        XCTAssertEqual(["id: 1\ndata: {\"ok\":true}\n\n"], try decodeAll(small, with: &decoder))
        XCTAssertLessThanOrEqual(decoder.bufferCapacity, StreamClient.retainedBufferCapacityLimit)
    }

    func testFrameDecoderStripsSingleLeadingUTF8BOMAndPreservesNonBOMSequences() throws {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]

        // Leading BOM is stripped and does not count against maxFrameBytes.
        let body = "id: 1\ndata: {}\n\n"
        var bomDecoder = StreamClient.FrameDecoder(maxFrameBytes: body.utf8.count)
        XCTAssertEqual([body], try decodeAll(bom + Array(body.utf8), with: &bomDecoder))

        // Only one leading BOM is stripped; a second BOM and a BOM on frame 2 are preserved.
        var doubleBOMDecoder = StreamClient.FrameDecoder()
        let secondFrame = "\u{FEFF}id: 2\ndata: {}\n\n"
        let doubleBOMStream = bom + bom + Array(body.utf8) + Array(secondFrame.utf8)
        XCTAssertEqual(
            ["\u{FEFF}" + body, secondFrame],
            try decodeAll(doubleBOMStream, with: &doubleBOMDecoder)
        )

        // A BOM after a leading blank line is not at byte 0 and must be preserved.
        var afterBlankDecoder = StreamClient.FrameDecoder()
        XCTAssertEqual(
            ["\u{FEFF}" + body],
            try decodeAll(Array("\n".utf8) + bom + Array(body.utf8), with: &afterBlankDecoder)
        )

        // Non-BOM UTF-8 starting with 0xEF (U+FFFD = EF BF BD) and 0xEF 0xBB (U+FEFE = EF BB BE) stay intact.
        var nonBOM1 = StreamClient.FrameDecoder()
        let replacementCharFrame = "\u{FFFD}\n\n"
        XCTAssertEqual([replacementCharFrame], try decodeAll(Array(replacementCharFrame.utf8), with: &nonBOM1))

        var nonBOM2 = StreamClient.FrameDecoder()
        let fefeFrame = "\u{FEFE}\r\n\r\n"
        XCTAssertEqual(["\u{FEFE}\n\n"], try decodeAll(Array(fefeFrame.utf8), with: &nonBOM2))

        // Partial BOM prefix followed immediately by CRLF preserves prefix and normalizes CRLF.
        var partialCRLF = StreamClient.FrameDecoder()
        let partialBytes: [UInt8] = [0xEF, 0xBB, 0x0D, 0x0A, 0x0D, 0x0A]
        let expectedPartial = String(decoding: [0xEF, 0xBB, 0x0A, 0x0A], as: UTF8.self)
        XCTAssertEqual([expectedPartial], try decodeAll(partialBytes, with: &partialCRLF))

        // Non-BOM prefix still respects maxFrameBytes when flushed.
        var tinyDecoder = StreamClient.FrameDecoder(maxFrameBytes: 2)
        XCTAssertThrowsError(try decodeAll([0xEF, 0xBB, 0xBE], with: &tinyDecoder)) { error in
            XCTAssertEqual(error as? StreamClient.StreamError, .frameTooLarge(limit: 2))
        }
        XCTAssertEqual(0, tinyDecoder.bufferCapacity)
    }

    func testOversizedFrameCancelsStreamBacksOffExponentiallyAndRecoversOnReconnect() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/oversized.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let sleeps = Locked<[UInt64]>([])
        let delivered = Locked<[String]>([])
        let firstCancelled = expectation(description: "first oversized stream cancelled")
        let secondCancelled = expectation(description: "second oversized stream cancelled")
        let recovered = expectation(description: "recovered after reconnect with valid event")

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            stub.sendResponse(statusCode: 200)
            switch attempt {
            case 1:
                stub.whenStopped { firstCancelled.fulfill() }
                // Exceeds maxFrameBytes (64) without closing the stream.
                stub.send("id: 1\ndata: \(String(repeating: "x", count: 80))\n\n")
            case 2:
                stub.whenStopped { secondCancelled.fulfill() }
                // Stalled frame missing blank-line delimiter also trips the bound.
                stub.send("id: 2\ndata: \(String(repeating: "y", count: 80))")
            default:
                // Valid BOM-prefixed event after reconnect must deliver cleanly.
                stub.send("\u{FEFF}id: 3\ndata: {\"ok\":true}\n\n")
                stub.finish()
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            maxFrameBytes: 64,
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 3 {
                    recovered.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [firstCancelled, secondCancelled, recovered], timeout: 5)
        client.stop()

        XCTAssertEqual(["id: 3\ndata: {\"ok\":true}\n\n"], delivered.current)
        XCTAssertEqual(
            [5 * Self.second, 10 * Self.second, 1 * Self.second],
            sleeps.current,
            "repeated oversized frames must back off exponentially, then return to 1s after clean recovery"
        )
    }

    func testValidEventFollowedByOversizedFrameDeliversOnlyValidEventAndReconnects() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/partial-oversized.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let sleeps = Locked<[UInt64]>([])
        let delivered = Locked<[String]>([])
        let done = expectation(description: "reconnected after mid-stream oversized frame")

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            stub.sendResponse(statusCode: 200)
            if attempt == 1 {
                stub.send("id: 1\ndata: {\"n\":1}\n\nid: 2\ndata: \(String(repeating: "z", count: 80))\n\n")
            } else {
                stub.send("id: 3\ndata: {\"n\":3}\n\n")
                stub.finish()
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            maxFrameBytes: 64,
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 2 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                "id: 1\ndata: {\"n\":1}\n\n",
                "id: 3\ndata: {\"n\":3}\n\n",
            ],
            delivered.current
        )
        XCTAssertEqual([5 * Self.second, 1 * Self.second], sleeps.current)
    }

    func testCleanEmptyEOFResetsBackoffForSubsequentFailure() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/clean-eof-reset.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let sleeps = Locked<[UInt64]>([])
        let done = expectation(description: "clean empty EOF reset backoff")

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            switch attempt {
            case 1, 2:
                stub.fail(URLError(.cannotConnectToHost))
            case 3:
                // Clean 200 EOF with zero frames resets backoff and sleeps 1s.
                stub.sendResponse(statusCode: 200)
                stub.finish()
            default:
                stub.fail(URLError(.cannotConnectToHost))
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { _, _ in XCTFail("no frames should be fed") },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 4 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [5 * Self.second, 10 * Self.second, 1 * Self.second, 5 * Self.second],
            sleeps.current
        )
    }

    func testRestartImmediatelyAfterStopCancelsFirstStreamAndDeliversSecondStream() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/restart.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let firstStub = Locked<StreamStubHandle?>(nil)
        let delivered = Locked<[String]>([])
        let firstEvent = expectation(description: "first stream delivered")
        let firstCancelled = expectation(description: "first stream cancelled")
        let secondEvent = expectation(description: "second stream delivered")

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            stub.sendResponse(statusCode: 200)
            if attempt == 1 {
                firstStub.withLock { $0 = stub }
                stub.whenStopped { firstCancelled.fulfill() }
                stub.send("id: 1\ndata: {\"stream\":1}\n\n")
            } else {
                stub.send("id: 2\ndata: {\"stream\":2}\n\n")
                stub.finish()
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
                if event.contains("\"stream\":1") { firstEvent.fulfill() }
                if event.contains("\"stream\":2") { secondEvent.fulfill() }
            },
            session: makeSession(),
            sleep: { _ in try await Self.waitForCancellation() }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [firstEvent], timeout: 5)

        client.stop()
        client.start()

        await fulfillment(of: [firstCancelled, secondEvent], timeout: 5)
        firstStub.current?.send("id: 99\ndata: {\"stale\":true}\n\n")
        firstStub.current?.finish()
        client.stop()

        XCTAssertEqual(
            [
                "id: 1\ndata: {\"stream\":1}\n\n",
                "id: 2\ndata: {\"stream\":2}\n\n",
            ],
            delivered.current
        )
    }

    func testPassesExactSyncEpochCapturedWithEachRequestToFeed() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/epoch.sqlite3", endpoint: "http://\(host)/instant_record")
        let currentEpoch = Locked<UInt64>(1)
        let delivered = Locked<[(event: String, store: AppHost.Store, epoch: UInt64)]>([])
        let done = expectation(description: "two epochs delivered on same store")

        StreamStubURLProtocol.register(id: host) { request, stub in
            stub.sendResponse(statusCode: 200)
            if request.url?.query?.contains("epoch=1") == true {
                // Advance the epoch before the first request's bytes arrive.
                currentEpoch.withLock { $0 = 2 }
                stub.send("id: 1\ndata: {\"from\":\"epoch1\"}\n\n")
            } else {
                stub.send("id: 2\ndata: {\"from\":\"epoch2\"}\n\n")
            }
            stub.finish()
        }

        let sleepCount = Locked(0)
        let client = StreamClient(
            transport: Transport(),
            address: {
                let epoch = currentEpoch.current
                return ("\(store.endpoint)/events?after=0&epoch=\(epoch)", store, epoch)
            },
            feed: { event, eventStore, epoch in
                delivered.withLock { $0.append((event, eventStore, epoch)) }
            },
            session: makeSession(),
            sleep: { _ in
                let count = sleepCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count >= 2 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let items = delivered.current
        XCTAssertEqual(2, items.count)
        XCTAssertEqual("id: 1\ndata: {\"from\":\"epoch1\"}\n\n", items[0].event)
        XCTAssertEqual(store, items[0].store)
        XCTAssertEqual(1, items[0].epoch)
        XCTAssertEqual("id: 2\ndata: {\"from\":\"epoch2\"}\n\n", items[1].event)
        XCTAssertEqual(store, items[1].store)
        XCTAssertEqual(2, items[1].epoch)
    }

    @MainActor
    func testStreamClientEpochFencesStaleEventDeliveredToAppHostAfterAskerChanged() async {
        let hostName = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: hostName) }

        let endpoint = "http://\(hostName)/instant_record"
        let store = AppHost.Store(database: "/tmp/stream-asker.sqlite3", endpoint: endpoint)
        let engine = FakeEngine()
        let clock = ManualClock()
        let reachability = ManualReachability()
        let appHost = AppHost(
            engine: engine,
            root: Route("mailbox", ["member": "maya", "inbox": "support"]),
            store: { _ in store },
            follows: false,
            exchange: { _ in "200\n" },
            clock: clock,
            reachability: reachability
        )
        appHost.start()
        appHost.settle()
        clock.fire()
        appHost.settle()
        engine.calls = []

        let attempts = Locked(0)
        let firstConnected = expectation(description: "first stream connected")
        let firstStub = Locked<StreamStubHandle?>(nil)
        let done = expectation(description: "second stream finished")

        StreamStubURLProtocol.register(id: hostName) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            stub.sendResponse(statusCode: 200)
            if attempt == 1 {
                firstStub.withLock { $0 = stub }
                firstConnected.fulfill()
            } else {
                stub.send("id: 2\nevent: change\ndata: {\"fresh\":true}\n\n")
                stub.finish()
            }
        }

        let sleepCount = Locked(0)
        let client = StreamClient(
            transport: Transport(),
            address: { await appHost.streamAddress() },
            feed: { event, eventStore, epoch in
                await appHost.feed(event, from: eventStore, epoch: epoch)
            },
            session: makeSession(),
            sleep: { _ in
                let count = sleepCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count >= 2 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [firstConnected], timeout: 5)

        // Asker changes on main while the first SSE stream is still open on the same Store.
        appHost.askerChanged()
        firstStub.current?.send("id: 1\nevent: change\ndata: {\"stale\":true}\n\n")
        firstStub.current?.finish()

        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let streamCalls = engine.calls.filter { $0.hasPrefix("stream") }
        XCTAssertEqual(["stream id: 2\nevent: change\ndata: {\"fresh\":true}\n\n"], streamCalls)
    }

    func testDefaultSessionIsNotAllocatedOnInitDeinitNilAddressOrInvalidExchange() async {
        let factoryCalls = Locked(0)

        // 1. Unused StreamClient allocates nothing on init or deinit.
        do {
            let unused = StreamClient(
                transport: Transport(),
                address: { nil },
                feed: { _, _ in },
                sessionFactory: { configuration in
                    factoryCalls.withLock { $0 += 1 }
                    return URLSession(configuration: configuration)
                }
            )
            XCTAssertFalse(unused.hasSession)
        }
        XCTAssertEqual(0, factoryCalls.current)

        // 2. start() seeing address() == nil sleeps without allocating a URLSession.
        let nilAddressSlept = expectation(description: "slept on nil address without creating session")
        let nilClient = StreamClient(
            transport: Transport(),
            address: { nil },
            feed: { _, _ in },
            sessionFactory: { configuration in
                factoryCalls.withLock { $0 += 1 }
                return URLSession(configuration: configuration)
            },
            sleep: { _ in
                nilAddressSlept.fulfill()
                try await Self.waitForCancellation()
            }
        )
        nilClient.start()
        await fulfillment(of: [nilAddressSlept], timeout: 5)
        nilClient.stop()
        XCTAssertFalse(nilClient.hasSession)
        XCTAssertEqual(0, factoryCalls.current)

        // 3. start() seeing an invalid address/header exchange sleeps without allocating a URLSession.
        let invalidStore = AppHost.Store(
            database: "/tmp/lazy-invalid.sqlite3",
            endpoint: "http://example.test/instant_record",
            headers: ["Bad Name": "value"]
        )
        let invalidSlept = expectation(description: "slept on invalid exchange without creating session")
        let invalidClient = StreamClient(
            transport: Transport(),
            address: { ("\(invalidStore.endpoint)/events?after=0", invalidStore) },
            feed: { _, _ in },
            sessionFactory: { configuration in
                factoryCalls.withLock { $0 += 1 }
                return URLSession(configuration: configuration)
            },
            sleep: { _ in
                invalidSlept.fulfill()
                try await Self.waitForCancellation()
            }
        )
        invalidClient.start()
        await fulfillment(of: [invalidSlept], timeout: 5)
        invalidClient.stop()
        XCTAssertFalse(invalidClient.hasSession)
        XCTAssertEqual(0, factoryCalls.current)

        // 4. Default initializer uses ephemeral 90s configuration with CredentialsStayHome lazily.
        let defaultClient = StreamClient(
            transport: Transport(),
            address: { nil },
            feed: { _, _ in }
        )
        XCTAssertFalse(defaultClient.hasSession)
        let defaultSession = defaultClient.session
        XCTAssertNotNil(defaultSession)
        XCTAssertTrue(defaultClient.hasSession)
        XCTAssertEqual(90, defaultSession?.configuration.timeoutIntervalForRequest)
        XCTAssertTrue(defaultSession?.delegate is CredentialsStayHome)
    }

    func testLazySessionAllocatesOnceReusesAcrossReconnectsAndInvalidatesOnceOnDeinit() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/lazy-reuse.sqlite3", endpoint: "http://\(host)/instant_record")
        let requestCount = Locked(0)
        let factoryCalls = Locked(0)
        let observedTimeout = Locked<TimeInterval?>(nil)
        let invalidationCount = Locked(0)
        let invalidated = expectation(description: "lazy StreamClient URLSession invalidated on deinit")
        let reconnected = expectation(description: "stream reconnected across stop/start and reconnect")
        let delivered = Locked<[String]>([])

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = requestCount.withLock { count -> Int in
                count += 1
                return count
            }
            stub.sendResponse(statusCode: 200)
            stub.send("id: \(attempt)\ndata: {\"n\":\(attempt)}\n\n")
            stub.finish()
        }

        let spy = SessionInvalidationSpy {
            let count = invalidationCount.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                invalidated.fulfill()
            }
        }

        let sleepCount = Locked(0)
        let firstStopReady = expectation(description: "two reconnects completed before stop")
        let holder = LifetimeBox(
            StreamClient(
                transport: Transport(),
                address: { ("\(store.endpoint)/events?after=0", store) },
                feed: { event, _ in
                    delivered.withLock { $0.append(event) }
                },
                sessionFactory: { configuration in
                    factoryCalls.withLock { $0 += 1 }
                    observedTimeout.withLock { $0 = configuration.timeoutIntervalForRequest }
                    configuration.protocolClasses = [StreamStubURLProtocol.self]
                    return URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
                },
                sleep: { _ in
                    let count = sleepCount.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 2 {
                        firstStopReady.fulfill()
                        try await Self.waitForCancellation()
                    }
                    if count >= 3 {
                        reconnected.fulfill()
                        try await Self.waitForCancellation()
                    }
                }
            )
        )

        XCTAssertFalse(holder.value!.hasSession)
        XCTAssertEqual(0, factoryCalls.current)

        holder.value?.start()
        await fulfillment(of: [firstStopReady], timeout: 5)
        XCTAssertTrue(holder.value!.hasSession)
        XCTAssertEqual(1, factoryCalls.current)
        XCTAssertEqual(90, observedTimeout.current)
        XCTAssertEqual(0, invalidationCount.current)

        holder.value?.stop()
        holder.value?.start()
        await fulfillment(of: [reconnected], timeout: 5)
        holder.value?.stop()

        XCTAssertEqual(1, factoryCalls.current, "Session must be allocated at most once across reconnects and restarts")
        XCTAssertEqual(3, requestCount.current)
        XCTAssertEqual(3, delivered.current.count)
        XCTAssertEqual(0, invalidationCount.current)

        holder.release()
        XCTAssertNil(holder.weakValue, "StreamClient should deallocate immediately once released")
        await fulfillment(of: [invalidated], timeout: 5)
        // Give any erroneous second invalidation callback a chance to fire.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(1, invalidationCount.current)
    }

    func testDeinitWhileRunningLazySessionCancelsInFlightStreamAndInvalidatesOnce() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/lazy-deinit-running.sqlite3", endpoint: "http://\(host)/instant_record")
        let factoryCalls = Locked(0)
        let invalidationCount = Locked(0)
        let liveEventDelivered = expectation(description: "lazy live stream delivered first event")
        let cancelled = expectation(description: "in-flight lazy stream cancelled on deinit")
        let invalidated = expectation(description: "lazy URLSession invalidated on deinit")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.whenStopped { cancelled.fulfill() }
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"live\":true}\n\n")
        }

        let spy = SessionInvalidationSpy {
            let count = invalidationCount.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                invalidated.fulfill()
            }
        }
        let delivered = Locked(0)
        let holder = LifetimeBox(
            StreamClient(
                transport: Transport(),
                address: { ("\(store.endpoint)/events?after=0", store) },
                feed: { _, _ in
                    let count = delivered.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 { liveEventDelivered.fulfill() }
                },
                sessionFactory: { configuration in
                    factoryCalls.withLock { $0 += 1 }
                    configuration.protocolClasses = [StreamStubURLProtocol.self]
                    return URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
                },
                sleep: { _ in try await Self.waitForCancellation() }
            )
        )

        XCTAssertFalse(holder.value!.hasSession)
        holder.value?.start()
        await fulfillment(of: [liveEventDelivered], timeout: 5)
        XCTAssertEqual(1, factoryCalls.current)
        XCTAssertNotNil(holder.weakValue)

        holder.release()
        XCTAssertNil(holder.weakValue, "StreamClient should deallocate immediately once released")
        await fulfillment(of: [cancelled, invalidated], timeout: 5)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(1, invalidationCount.current)
    }

    func testDeinitRacingWithLazySessionFactoryInvalidatesCreatedSessionWithoutStartingRequest() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/lazy-deinit-race.sqlite3", endpoint: "http://\(host)/instant_record")
        let enteredFactory = expectation(description: "follow entered lazy session factory")
        let invalidated = expectation(description: "raced lazy session invalidated immediately")
        let releaseFactory = DispatchSemaphore(value: 0)
        defer { releaseFactory.signal() }

        let requestCount = Locked(0)
        let invalidationCount = Locked(0)
        StreamStubURLProtocol.register(id: host) { _, stub in
            requestCount.withLock { $0 += 1 }
            stub.sendResponse(statusCode: 200)
            stub.finish()
        }

        let spy = SessionInvalidationSpy {
            let count = invalidationCount.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                invalidated.fulfill()
            }
        }

        let holder = LifetimeBox(
            StreamClient(
                transport: Transport(),
                address: { ("\(store.endpoint)/events?after=0", store) },
                feed: { _, _ in },
                sessionFactory: { configuration in
                    enteredFactory.fulfill()
                    _ = releaseFactory.wait(timeout: .now() + 5)
                    configuration.protocolClasses = [StreamStubURLProtocol.self]
                    return URLSession(configuration: configuration, delegate: spy, delegateQueue: nil)
                },
                sleep: { _ in try await Self.waitForCancellation() }
            )
        )

        holder.value?.start()
        await fulfillment(of: [enteredFactory], timeout: 5)

        // Deallocate StreamClient while follow() is still constructing the lazy URLSession.
        holder.release()
        XCTAssertNil(holder.weakValue)
        releaseFactory.signal()

        await fulfillment(of: [invalidated], timeout: 5)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(0, requestCount.current, "Must not send request on a session created after deinit")
        XCTAssertEqual(1, invalidationCount.current)
    }

    func testStopCancelsUnderlyingTaskImmediatelyOnOpenIdleStream() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/idle-stop.sqlite3", endpoint: "http://\(host)/instant_record")
        let opened = expectation(description: "open idle stream sent 200 response")
        let taskCancelled = expectation(description: "underlying task cancelled on stop while stream is idle")
        let sleepCalls = Locked(0)
        let delivered = Locked<[String]>([])

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.whenStopped { taskCancelled.fulfill() }
            stub.sendResponse(statusCode: 200)
            opened.fulfill()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { _ in
                sleepCalls.withLock { $0 += 1 }
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [opened], timeout: 5)

        client.stop()
        await fulfillment(of: [taskCancelled], timeout: 5)

        XCTAssertEqual(0, sleepCalls.current, "stopped stream must exit without sleeping or backing off")
        XCTAssertTrue(delivered.current.isEmpty)
    }

    func testStopCancelsUnderlyingTaskImmediatelyWhileSuspendedInFeed() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/feed-cancel.sqlite3", endpoint: "http://\(host)/instant_record")
        let feedEntered = expectation(description: "feed entered while stream remains open")
        let taskCancelled = expectation(description: "underlying task cancelled immediately before feed returns")
        let releaseFeed = AsyncGate()
        let sleepCalls = Locked(0)

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.whenStopped { taskCancelled.fulfill() }
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"live\":true}\n\n")
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { _, _ in
                feedEntered.fulfill()
                await releaseFeed.wait()
            },
            session: makeSession(),
            sleep: { _ in
                sleepCalls.withLock { $0 += 1 }
                try await Self.waitForCancellation()
            }
        )
        defer {
            releaseFeed.open()
            client.stop()
        }

        client.start()
        await fulfillment(of: [feedEntered], timeout: 5)

        client.stop()
        await fulfillment(of: [taskCancelled], timeout: 5)
        releaseFeed.open()

        XCTAssertEqual(0, sleepCalls.current)
    }

    func testNon2xxResponseCancelsUnderlyingTaskImmediatelyBeforeBackoff() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/non2xx-cancel.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let sleeps = Locked<[UInt64]>([])
        let delivered = Locked<[String]>([])
        let firstCancelled = expectation(description: "first non-2xx response task cancelled immediately")
        let firstBackoffEntered = expectation(description: "first backoff sleep entered")
        let secondCancelled = expectation(description: "second non-2xx response task cancelled immediately")
        let secondBackoffEntered = expectation(description: "second backoff sleep entered")
        let recovered = expectation(description: "reconnected and delivered valid event after non-2xx backoff")
        let firstBackoffGate = AsyncGate()
        let secondBackoffGate = AsyncGate()

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            switch attempt {
            case 1:
                stub.whenStopped { firstCancelled.fulfill() }
                stub.sendResponse(statusCode: 503)
            case 2:
                stub.whenStopped { secondCancelled.fulfill() }
                stub.sendResponse(statusCode: 500)
            default:
                stub.sendResponse(statusCode: 200)
                stub.send("id: 3\ndata: {\"recovered\":true}\n\n")
                stub.finish()
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                switch count {
                case 1:
                    firstBackoffEntered.fulfill()
                    await firstBackoffGate.wait()
                case 2:
                    secondBackoffEntered.fulfill()
                    await secondBackoffGate.wait()
                default:
                    recovered.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer {
            firstBackoffGate.open()
            secondBackoffGate.open()
            client.stop()
        }

        client.start()
        await fulfillment(of: [firstBackoffEntered, firstCancelled], timeout: 5)
        firstBackoffGate.open()

        await fulfillment(of: [secondBackoffEntered, secondCancelled], timeout: 5)
        secondBackoffGate.open()

        await fulfillment(of: [recovered], timeout: 5)
        client.stop()

        XCTAssertEqual(["id: 3\ndata: {\"recovered\":true}\n\n"], delivered.current)
        XCTAssertEqual([5 * Self.second, 10 * Self.second, 1 * Self.second], sleeps.current)
    }

    func testOversizedFrameCancelsUnderlyingTaskImmediatelyBeforeBackoff() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/oversized-cancel.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let sleeps = Locked<[UInt64]>([])
        let delivered = Locked<[String]>([])
        let oversizedCancelled = expectation(description: "oversized stream task cancelled immediately before backoff ends")
        let backoffEntered = expectation(description: "backoff sleep entered after frameTooLarge")
        let recovered = expectation(description: "recovered after reconnect with valid event")
        let backoffGate = AsyncGate()

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            stub.sendResponse(statusCode: 200)
            if attempt == 1 {
                stub.whenStopped { oversizedCancelled.fulfill() }
                stub.send("id: 1\ndata: \(String(repeating: "x", count: 80))\n\n")
            } else {
                stub.send("id: 2\ndata: {\"ok\":true}\n\n")
                stub.finish()
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            maxFrameBytes: 64,
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count == 1 {
                    backoffEntered.fulfill()
                    await backoffGate.wait()
                } else {
                    recovered.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer {
            backoffGate.open()
            client.stop()
        }

        client.start()
        await fulfillment(of: [backoffEntered, oversizedCancelled], timeout: 5)
        backoffGate.open()

        await fulfillment(of: [recovered], timeout: 5)
        client.stop()

        XCTAssertEqual(["id: 2\ndata: {\"ok\":true}\n\n"], delivered.current)
        XCTAssertEqual([5 * Self.second, 1 * Self.second], sleeps.current)
    }

    // MARK: - Helpers

    private func decodeAll(_ bytes: [UInt8], with decoder: inout StreamClient.FrameDecoder) throws -> [String] {
        try bytes.compactMap { try decoder.append($0) }
    }

    private func uniqueHost() -> String {
        "stream-\(UUID().uuidString.lowercased()).example"
    }

    private func makeSession(delegate: URLSessionDelegate? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamStubURLProtocol.self]
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private static func waitForCancellation() async throws {
        try await Task.sleep(nanoseconds: 10 * second)
    }
}

private final class LifetimeBox<Value: AnyObject> {
    var value: Value?
    weak var weakValue: Value?

    init(_ value: Value) {
        self.value = value
        self.weakValue = value
    }

    func release() {
        value = nil
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&value) }
    }

    var current: Value {
        lock.withLock { value }
    }
}

private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            let shouldResume: Bool = lock.withLock {
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func open() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            let pending = waiters
            waiters.removeAll()
            return pending
        }
        for continuation in toResume {
            continuation.resume()
        }
    }
}

private final class SessionInvalidationSpy: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let onInvalidate: @Sendable () -> Void

    init(onInvalidate: @escaping @Sendable () -> Void) {
        self.onInvalidate = onInvalidate
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        onInvalidate()
    }
}

private final class StreamStubHandle: @unchecked Sendable {
    private let lock = NSLock()
    private weak var proto: StreamStubURLProtocol?
    private var stopped = false
    private var onStop: (@Sendable () -> Void)?

    func attach(_ proto: StreamStubURLProtocol) {
        lock.withLock { self.proto = proto }
    }

    private var activeProtocol: StreamStubURLProtocol? {
        lock.withLock { stopped ? nil : proto }
    }

    func whenStopped(_ action: @escaping @Sendable () -> Void) {
        let alreadyStopped: Bool = lock.withLock {
            if stopped { return true }
            onStop = action
            return false
        }
        if alreadyStopped { action() }
    }

    func sendResponse(statusCode: Int, headers: [String: String] = ["Content-Type": "text/event-stream"]) {
        guard let proto = activeProtocol, let url = proto.request.url,
              let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func send(_ text: String) {
        guard let proto = activeProtocol else { return }
        proto.client?.urlProtocol(proto, didLoad: Data(text.utf8))
    }

    func finish() {
        guard let proto = activeProtocol else { return }
        proto.client?.urlProtocolDidFinishLoading(proto)
    }

    func fail(_ error: Error = URLError(.networkConnectionLost)) {
        guard let proto = activeProtocol else { return }
        proto.client?.urlProtocol(proto, didFailWithError: error)
    }

    func stop() {
        let callback: (@Sendable () -> Void)? = lock.withLock {
            stopped = true
            proto = nil
            let cb = onStop
            onStop = nil
            return cb
        }
        callback?()
    }
}

private final class StreamStubURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest, StreamStubHandle) -> Void

    private static let handlers = Locked<[String: Handler]>([:])

    static func register(id: String, handler: @escaping Handler) {
        handlers.withLock { $0[id] = handler }
    }

    static func unregister(id: String) {
        handlers.withLock { _ = $0.removeValue(forKey: id) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    private let handle = StreamStubHandle()

    override func startLoading() {
        handle.attach(self)
        guard let host = request.url?.host else {
            handle.fail(URLError(.badURL))
            return
        }
        guard let handler = Self.handlers.withLock({ $0[host] }) else {
            handle.fail(URLError(.cannotFindHost))
            return
        }
        handler(request, handle)
    }

    override func stopLoading() {
        handle.stop()
    }
}
