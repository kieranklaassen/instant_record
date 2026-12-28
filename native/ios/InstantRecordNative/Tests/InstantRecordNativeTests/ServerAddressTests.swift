import InstantRecordNative
import XCTest

final class ServerAddressTests: XCTestCase {
    func testNormalizedAcceptsValidBaseURLsAndPreservesCanonicalForm() {
        let cases: [(input: String, expected: String)] = [
            ("http://localhost:3000", "http://localhost:3000"),
            ("https://example.com", "https://example.com"),
            ("https://example.com/subpath", "https://example.com/subpath"),
            ("https://example.com/a/b/c", "https://example.com/a/b/c"),
            ("http://127.0.0.1:3000", "http://127.0.0.1:3000"),
            ("http://[::1]:3000", "http://[::1]:3000"),
            ("https://[2001:db8::1]", "https://[2001:db8::1]"),
            ("https://[2001:db8::1]:8443/app", "https://[2001:db8::1]:8443/app"),
            ("https://[2001:DB8::1]:8443/App", "https://[2001:db8::1]:8443/App"),
            ("https://example.com:1", "https://example.com:1"),
            ("https://example.com:443", "https://example.com:443"),
            ("https://example.com:65535", "https://example.com:65535"),
            ("HTTP://LOCALHOST:3000", "http://localhost:3000"),
            ("HTTPS://Example.COM/App", "https://example.com/App"),
            ("HTTPS://XN--CAF-DMA.TEST/SubPath", "https://xn--caf-dma.test/SubPath"),
            ("https://xn--caf-dma.test/subpath", "https://xn--caf-dma.test/subpath"),
            ("https://example.com/a%20b/caf%C3%A9", "https://example.com/a%20b/caf%C3%A9"),
            ("https://example.com/café", "https://example.com/caf%C3%A9"),
            ("https://example.com/@team/inbox", "https://example.com/@team/inbox"),
        ]

        for (input, expected) in cases {
            XCTAssertEqual(
                ServerAddress.normalized(input),
                expected,
                "Expected \(expected) for \(input.debugDescription)"
            )
        }
    }

    func testNormalizedTrimsOuterASCIIWhitespaceThenTrailingSlashes() {
        let cases: [(input: String, expected: String)] = [
            ("http://localhost:3000/", "http://localhost:3000"),
            ("http://localhost:3000///", "http://localhost:3000"),
            ("  http://localhost:3000/  ", "http://localhost:3000"),
            ("\t\r\nhttp://localhost:3000/\r\n\t ", "http://localhost:3000"),
            ("  HTTP://Example.COM:8080/App///  ", "http://example.com:8080/App"),
            ("http://[::1]:3000// ", "http://[::1]:3000"),
            ("https://example.com/café/ ", "https://example.com/caf%C3%A9"),
        ]

        for (input, expected) in cases {
            XCTAssertEqual(
                ServerAddress.normalized(input),
                expected,
                "Expected \(expected) for \(input.debugDescription)"
            )
        }
    }

    func testNormalizedRejectsInteriorWhitespaceBeforeOrBetweenTrailingSlashes() {
        let rejected = [
            "http://localhost:3000 / ",
            "http://localhost:3000/ /",
            "  https://example.com/subpath/ / \t\n",
            "http://localhost:3000 /",
            "http://localhost:3000\t/",
            "http://localhost:3000\n/",
            "http://localhost:3000\r/",
            "https://example.com/subpath /",
        ]

        for bad in rejected {
            XCTAssertNil(ServerAddress.normalized(bad), "Expected nil for \(bad.debugDescription)")
        }
    }

    func testNormalizedRejectsNilEmptyInvalidSchemesHostsAndPorts() {
        XCTAssertNil(ServerAddress.normalized(nil))

        let rejected = [
            "",
            "   ",
            "\t\r\n",
            "/",
            "///",
            " / ",
            "ftp://example.com",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,hi",
            "mailto:a@b.com",
            "ws://localhost:3000",
            "instant-record://app",
            "localhost:3000",
            "/subpath",
            "//example.com",
            "http:",
            "https:",
            "http://",
            "https://",
            "http:///",
            "http:///path",
            "http://localhost:",
            "http://localhost:/",
            "https://example.com:",
            "https://example.com:/",
            "http://127.0.0.1:",
            "http://[::1]:",
            "http://[::1]:/",
            "https://[::1]:/app",
            "http://localhost:0",
            "http://localhost:0/",
            "http://localhost:65536",
            "http://localhost:99999",
            "http://localhost:9223372036854775808",
            "http://localhost:bad",
            "http://[::1]:0",
            "http://[::1]:65536",
            "http://[::1]:bad",
            "http://[bad]:3000",
            "http://[127.0.0.1]:3000",
            "https://café.example.com",
            "https://example.com%2F",
            "https://%61pp.test",
            "https://caf%C3%A9.test",
        ]

        for bad in rejected {
            XCTAssertNil(ServerAddress.normalized(bad), "Expected nil for \(bad.debugDescription)")
        }
    }

    func testNormalizedRejectsUserinfoQueryFragmentDotSegmentsAndEmptySegments() {
        let rejected = [
            "http://user@localhost:3000",
            "http://user:pass@localhost:3000",
            "http://@localhost:3000",
            "http://:@localhost:3000",
            "http://localhost:3000?a=1",
            "http://localhost:3000/?a=1",
            "http://localhost:3000/?a=1/",
            "http://localhost:3000?",
            "http://localhost:3000?/",
            "http://localhost:3000#frag",
            "http://localhost:3000/#frag",
            "http://localhost:3000/#frag/",
            "http://localhost:3000#",
            "http://localhost:3000#/",
            "https://example.com/subpath?x=1",
            "https://example.com/subpath#top",
            "http://localhost:3000/.",
            "http://localhost:3000/./",
            "http://localhost:3000/..",
            "http://localhost:3000/../",
            "http://localhost:3000/a/./b",
            "http://localhost:3000/a/../b",
            "http://localhost:3000/%2e",
            "http://localhost:3000/%2E/",
            "http://localhost:3000/%2e%2e",
            "http://localhost:3000/a/%2e%2e/b",
            "http://localhost:3000/a//b",
            "http://localhost:3000//a",
            "http://localhost:3000/a%2Fb",
            "http://localhost:3000/%2F",
            "http://localhost:3000/a%5Cb",
            "http://localhost:3000/a%3Fb",
            "http://localhost:3000/a%23b",
        ]

        for bad in rejected {
            XCTAssertNil(ServerAddress.normalized(bad), "Expected nil for \(bad.debugDescription)")
        }
    }

    func testNormalizedRejectsBackslashesControlsNonASCIIWhitespaceAndInvalidPercentEscapes() {
        let rejected = [
            "http://localhost:3000\\app",
            "http://localhost:3000/a\\b",
            "http://localhost:3000/a\\\u{0301}b",
            "http://localhost:3000/a b",
            "http://localhost:3000/a\tb",
            "http://localhost:3000/a\nb",
            "http://localhost:3000/a\rb",
            "http://localhost:3000/a\0b",
            "http://localhost:3000/a\u{0007}b",
            "http://localhost:3000/a\u{001F}b",
            "http://localhost:3000/a\u{007F}b",
            "\u{000B}http://localhost:3000",
            "\u{000C}http://localhost:3000",
            "http://localhost:3000/\u{000B}/",
            "http://localhost:3000/ \u{0301}",
            "\u{00A0}http://localhost:3000",
            "http://localhost:3000\u{00A0}",
            "http://localhost:3000/\u{00A0}/",
            "http://localhost:3000/a\u{00A0}b",
            "\u{0085}http://localhost:3000",
            "http://localhost:3000/a\u{0080}b",
            "http://localhost:3000/a\u{009F}b",
            "\u{2028}http://localhost:3000",
            "http://localhost:3000\u{2028}",
            "http://localhost:3000/a\u{2029}b",
            "http://localhost:3000/a\u{3000}b",
            "http://localhost:3000/a%",
            "http://localhost:3000/a%2",
            "http://localhost:3000/a%ZZ",
            "http://localhost:3000/a%2G",
            "http://localhost:3000/a%00b",
            "http://localhost:3000/a%09b",
            "http://localhost:3000/a%0Ab",
            "http://localhost:3000/a%0Db",
            "http://localhost:3000/a%1Fb",
            "http://localhost:3000/a%7Fb",
            "http://localhost:3000/a%C2%85b",
            "http://localhost:3000/a%FFb",
            "http://localhost:3000/%FF",
            "http://localhost:3000/%80",
            "http://localhost:3000/%C0%AF",
        ]

        for bad in rejected {
            XCTAssertNil(ServerAddress.normalized(bad), "Expected nil for \(bad.debugDescription)")
        }
    }
}
