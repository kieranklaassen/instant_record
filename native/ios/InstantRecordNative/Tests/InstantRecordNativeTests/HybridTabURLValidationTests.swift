@testable import InstantRecordNative
import Foundation
import XCTest

final class HybridTabURLValidationTests: XCTestCase {
    private let server = URL(string: "http://localhost:3999")!
    private let remoteWebURL = URL(string: "http://localhost:3999/orders/1")!
    private let localWebURL = URL(string: "instant-record://app/orders")!

    private func makeValidator(server: URL? = nil, allowsLocal: Bool = false) -> HybridTabURLValidator {
        HybridTabURLValidator(server: server ?? self.server, allowsLocal: allowsLocal)
    }

    func testASCIIEdgeTrimmingOnlyTrimsSpaceTabLFCRAndRejectsOtherWhitespaceAndControls() {
        let validator = makeValidator()

        XCTAssertEqual(
            validator.resolve(" \t\n\r/orders/2?tab=open#top\r\n ", webURL: remoteWebURL)?.absoluteString,
            "http://localhost:3999/orders/2?tab=open#top"
        )
        XCTAssertEqual(
            validator.resolve("  https://elsewhere.test/docs  ", webURL: remoteWebURL)?.absoluteString,
            "https://elsewhere.test/docs"
        )
        // Scalar edge trimming strips a leading ASCII space even before a combining mark (unlike grapheme-cluster trimming).
        XCTAssertEqual(
            validator.resolve(" \u{0301}/orders", webURL: remoteWebURL)?.absoluteString,
            "http://localhost:3999/orders/%CC%81/orders"
        )
        XCTAssertEqual(
            validator.resolve("/orders \u{0301}", webURL: remoteWebURL)?.absoluteString,
            "http://localhost:3999/orders%20%CC%81"
        )

        let rejected = [
            "",
            "   \t\n\r  ",
            "\u{000B}/orders",
            "/orders\u{000C}",
            "\u{0085}/orders",
            "/orders\u{0085}",
            "\u{00A0}/orders",
            "/orders\u{00A0}",
            "\u{2028}/orders",
            "/orders\u{2028}",
            "/orders\u{2029}",
            "/orders\u{3000}",
            " \u{00A0}/orders ",
            "\u{0085}",
            "\u{00A0}",
            "\u{2028}",
            "/orders/a\u{0080}b",
            "/orders/a\u{009F}b",
            "/orders/a\u{00A0}b",
            "/orders/a\u{2028}b",
            "/orders/1\n2",
            "/orders/1\r2",
            "/orders/1\t2",
            "java\tscript:alert(1)",
            "https://elsewhere.test\n/orders",
            "/orders/\u{0000}",
            "/orders\u{0000}",
            "/orders\u{001F}",
            "/orders/\u{007F}",
            "/orders\u{007F}",
            "/orders/%00",
            "/orders/%0B",
            "/orders/%7F",
            "/orders/a%C2%80b",
            "/orders/a%C2%85b",
            "/orders/a%C2%A0b",
            "/orders/a%E2%80%A8b",
            "/orders/100%",
            "/orders/%2",
            "/orders/%ZZ",
            "/orders/%FF",
            "/orders/%C3",
            "/orders/%C0%AF",
            "/orders/%ED%A0%80",
        ]
        for candidate in rejected {
            XCTAssertNil(validator.resolve(candidate, webURL: remoteWebURL), "resolve must reject \(candidate.debugDescription)")
            XCTAssertNil(validator.shareableURL(candidate, webURL: remoteWebURL), "shareableURL must reject \(candidate.debugDescription)")
        }
    }

    func testUTF8DoubleSlashPrefixAndAuthorityStructureValidation() {
        let validator = makeValidator()

        let rejected = [
            "//\u{0301}evil.test",
            "//\u{0301}evil.test/orders",
            "http://\u{0301}evil.test/orders",
            "https://\u{0301}evil.test/orders",
            "instant-record://\u{0301}app/orders",
            "mailto://\u{0301}evil.test",
            "tel://\u{0301}123",
            "sms://\u{0301}123",
            "facetime://\u{0301}evil.test",
            "//",
            "///",
            "http://",
            "https://",
            "http:///orders",
            "https:///orders",
            "http:orders",
            "https:/evil.test",
            "//%6cocalhost:3999/orders",
            "//user@localhost:3999/orders",
            "//app .test/orders",
            "http://localhost:39 99/orders",
            "http://localhost:0/orders",
            "http://localhost:65536/orders",
            "http://localhost:9223372036854775808/orders",
            "http://localhost:bad/orders",
            "http://[bad]/orders",
            "http://[127.0.0.1]/orders",
            "http://::1/orders",
        ]
        for candidate in rejected {
            XCTAssertNil(validator.resolve(candidate, webURL: remoteWebURL), "must reject \(candidate.debugDescription)")
        }
    }

    func testStrictParsingHandlesIDNSpacesAndBracketsWithoutDoubleEncodingAndRejectsMalformedURLs() {
        let validator = makeValidator()

        let accepted: [(input: String, expected: String)] = [
            ("/orders/1?q=café%26tea", "http://localhost:3999/orders/1?q=caf%C3%A9%26tea"),
            ("/orders/1?q=café 2", "http://localhost:3999/orders/1?q=caf%C3%A9%202"),
            ("/orders/1?q=café 2%26tea", "http://localhost:3999/orders/1?q=caf%C3%A9%202%26tea"),
            ("/orders/a[1]", "http://localhost:3999/orders/a%5B1%5D"),
            ("/orders?filter[status]=open&q=a%26b", "http://localhost:3999/orders?filter%5Bstatus%5D=open&q=a%26b"),
            ("/orders/a[1]?filter[status]=open&q=café 2%26tea#sec 1", "http://localhost:3999/orders/a%5B1%5D?filter%5Bstatus%5D=open&q=caf%C3%A9%202%26tea#sec%201"),
            ("orders/2", "http://localhost:3999/orders/orders/2"),
            ("//localhost:3999/orders/3", "http://localhost:3999/orders/3"),
            ("//elsewhere.test/docs", "http://elsewhere.test/docs"),
            ("HTTP://LOCALHOST:3999/orders/4", "HTTP://LOCALHOST:3999/orders/4"),
            ("HTTPS://elsewhere.test/docs", "HTTPS://elsewhere.test/docs"),
            ("https://café.test", "https://xn--caf-dma.test"),
            ("https://café.test?q=1", "https://xn--caf-dma.test?q=1"),
            ("https://café.test#top", "https://xn--caf-dma.test#top"),
            ("https://café.test/orders/1", "https://xn--caf-dma.test/orders/1"),
            ("https://café.test/orders/1?q=café%26tea", "https://xn--caf-dma.test/orders/1?q=caf%C3%A9%26tea"),
            ("https://café.test:8080/a[1]?q=hello world&x=café%26tea", "https://xn--caf-dma.test:8080/a%5B1%5D?q=hello%20world&x=caf%C3%A9%26tea"),
            ("//café.test/orders/1?q=café 2%26tea", "http://xn--caf-dma.test/orders/1?q=caf%C3%A9%202%26tea"),
            ("http://[::1]:3999/orders", "http://[::1]:3999/orders"),
            ("http://[::1]:3999/orders/a[1]?q=a%26b", "http://[::1]:3999/orders/a%5B1%5D?q=a%26b"),
            ("mailto:a@b.c?subject=hello world", "mailto:a@b.c?subject=hello%20world"),
            ("mailto:a@b.c?subject=hello world&body=a%26b", "mailto:a@b.c?subject=hello%20world&body=a%26b"),
            ("mailto:support@example.test?body=hello%0Aworld", "mailto:support@example.test?body=hello%0Aworld"),
            ("mailto:support@example.test?body=hello%09world%0D%0Aline2", "mailto:support@example.test?body=hello%09world%0D%0Aline2"),
            ("tel:+1 555 123 4567", "tel:+1%20555%20123%204567"),
            ("sms:+1 555 123 4567", "sms:+1%20555%20123%204567"),
            ("facetime:user name", "facetime:user%20name"),
            ("?page=4", "http://localhost:3999/orders/1?page=4"),
            ("#details", "http://localhost:3999/orders/1#details"),
        ]
        for item in accepted {
            XCTAssertEqual(
                validator.resolve(item.input, webURL: remoteWebURL)?.absoluteString,
                item.expected,
                "resolve(\(item.input.debugDescription))"
            )
        }

        let rejectedMalformed = [
            "/orders#a#b",
            "/orders?q=<script>",
            "/orders?q=\"quoted\"",
            "/orders/{id}",
            "/orders/a^b",
            "/orders/a`b",
            "/orders#a`b",
            "https://evil[1].test/orders",
            "https://café[1].test/orders",
            "https://café.test:0/orders",
            "https://café.test:65536/orders",
            "https://café.test:bad/orders",
            "https://café.test:80:90/orders",
            "https://evil\u{FF0F}path.test/orders",
            "https://user\u{FF20}evil.test/orders",
            "https://evil\u{FF1A}80.test/orders",
            "https://evil\u{FF1F}q.test/orders",
            "https://evil\u{FF03}f.test/orders",
            "https://café..test/orders",
            "https://-café.test/orders",
            "instant-record://café/orders",
            "http://%6cocalhost:3999/orders",
            "https://%61pp.test/orders",
            "https://app.test%2F/orders",
            "https://caf%C3%A9.test/orders",
            "http://user@localhost:3999/orders",
            "http://user:pass@localhost:3999/orders",
            "http://@localhost:3999/orders",
            "https://app.test@evil.test/",
            "https://app .test/orders",
            "/\\evil.test",
            "\\\\evil.test",
            "http:\\\\evil.test",
            "https://app.test\\evil.test",
            "/orders\\1",
        ]
        for candidate in rejectedMalformed {
            XCTAssertNil(validator.resolve(candidate, webURL: remoteWebURL), "must reject malformed \(candidate.debugDescription)")
        }
    }

    func testExternalAndFaceTimeSchemeRules() {
        let validator = makeValidator()

        let accepted = [
            "mailto:test@example.test",
            "mailto:?subject=Hi",
            "MAILTO:test@example.test",
            "tel:+15551234567",
            "sms:12345",
            "facetime:test@example.test",
            "facetime://+15551234567",
            "facetime://test@example.test",
            "FaceTime://test@example.test",
        ]
        for candidate in accepted {
            XCTAssertNotNil(validator.resolve(candidate, webURL: remoteWebURL), "resolve must accept \(candidate)")
            XCTAssertNil(validator.shareableURL(candidate, webURL: remoteWebURL), "external schemes are never shareable: \(candidate)")
        }

        let rejected = [
            "javascript:alert(1)",
            "JAVASCRIPT:alert(1)",
            "  javascript:alert(1)  ",
            "data:text/html,hi",
            "file:///etc/hosts",
            "blob:https://localhost:3999/1",
            "about:blank",
            "about:srcdoc",
            "ftp://example.test/file",
            "other-app://open",
            "instant-record://app/orders",
            "instant-record://evil.test/orders",
            "INSTANT-RECORD://app/orders",
            "mailto:",
            "tel:",
            "sms:",
            "facetime:",
            "mailto:?",
            "tel:?",
            "sms:?",
            "facetime:?",
            "tel: #a",
            "tel:%20",
            "tel:? #a",
            "tel:%0B",
            "tel:+1555%0B",
            "mailto:?%20",
            "sms:?%09",
            "mailto://evil.test/a",
            "mailto://user@example.test",
            "tel://123",
            "sms://123",
            "facetime://",
            "facetime:///a",
            "facetime://user:pass@example.test",
            "facetime://example.test:443",
            "facetime://example.test:",
            "facetime://[::1]",
            "facetime://example.test/path",
            "facetime://example.test?a=1",
            "facetime://example.test#frag",
            "facetime://@example.test",
            "facetime://user@",
            "facetime://a@b@c",
            "facetime://user name@example.test",
            "facetime://user%20@example.test",
            "facetime://café.test",
        ]
        for candidate in rejected {
            XCTAssertNil(validator.resolve(candidate, webURL: remoteWebURL), "must reject \(candidate.debugDescription)")
        }
    }

    func testShareableAndSharedURLRespectOwnershipLocalMappingAndUntrustedWebURLs() {
        let remoteValidator = makeValidator(allowsLocal: false)
        XCTAssertEqual(remoteValidator.sharedURL(nil, webURL: remoteWebURL).absoluteString, "http://localhost:3999/orders/1")
        XCTAssertEqual(remoteValidator.sharedURL("/orders/2", webURL: remoteWebURL).absoluteString, "http://localhost:3999/orders/2")
        let uppercaseHostShared = remoteValidator.sharedURL("http://LOCALHOST:3999/orders/4", webURL: remoteWebURL)
        XCTAssertEqual(uppercaseHostShared.scheme?.lowercased(), "http")
        XCTAssertEqual(uppercaseHostShared.host?.lowercased(), "localhost")
        XCTAssertEqual(uppercaseHostShared.port, 3999)
        XCTAssertEqual(uppercaseHostShared.path, "/orders/4")
        XCTAssertEqual(remoteValidator.sharedURL("https://evil.test/phish", webURL: remoteWebURL).absoluteString, "http://localhost:3999/orders/1")
        XCTAssertEqual(remoteValidator.shareableURL("/orders/2", webURL: remoteWebURL)?.absoluteString, "http://localhost:3999/orders/2")
        let uppercaseHostShareable = remoteValidator.shareableURL("http://LOCALHOST:3999/orders/4", webURL: remoteWebURL)
        XCTAssertEqual(uppercaseHostShareable?.scheme?.lowercased(), "http")
        XCTAssertEqual(uppercaseHostShareable?.host?.lowercased(), "localhost")
        XCTAssertEqual(uppercaseHostShareable?.port, 3999)
        XCTAssertEqual(uppercaseHostShareable?.path, "/orders/4")
        XCTAssertNil(remoteValidator.shareableURL("instant-record://app/orders", webURL: remoteWebURL))
        XCTAssertNil(remoteValidator.shareableURL("https://evil.test/phish", webURL: remoteWebURL))

        let untrustedWebURLs = [
            URL(string: "http://evil.test/orders/1")!,
            URL(string: "file:///tmp/page.html")!,
            URL(string: "about:blank")!,
            URL(string: "mailto:test@example.test")!,
            URL(string: "facetime://test@example.test")!,
            localWebURL,
            URL(string: "http://user:pass@localhost:3999/orders/1")!,
            URL(string: "http://user@localhost:3999/orders/1")!,
            URL(string: "http://localhost:3999/orders/%00")!,
            URL(string: "http://localhost:3999/orders/a%C2%A0b")!,
            URL(string: "http://localhost:3999/orders/%FF")!,
        ]
        for badWeb in untrustedWebURLs {
            XCTAssertEqual(remoteValidator.sharedURL(nil, webURL: badWeb).absoluteString, server.absoluteString, badWeb.absoluteString)
            XCTAssertEqual(remoteValidator.sharedURL("javascript:alert(1)", webURL: badWeb).absoluteString, server.absoluteString, badWeb.absoluteString)
            XCTAssertEqual(remoteValidator.sharedURL("?page=2", webURL: badWeb).absoluteString, "http://localhost:3999?page=2", badWeb.absoluteString)
            XCTAssertEqual(remoteValidator.shareableURL("?page=2", webURL: badWeb)?.absoluteString, "http://localhost:3999?page=2", badWeb.absoluteString)
            XCTAssertEqual(remoteValidator.resolve("?page=2", webURL: badWeb)?.absoluteString, "http://localhost:3999?page=2", badWeb.absoluteString)
        }

        let localValidator = makeValidator(allowsLocal: true)
        XCTAssertEqual(localValidator.resolve("/orders/2", webURL: localWebURL)?.absoluteString, "instant-record://app/orders/2")
        XCTAssertEqual(localValidator.resolve("//app/orders/3", webURL: localWebURL)?.absoluteString, "instant-record://app/orders/3")
        XCTAssertEqual(localValidator.resolve("instant-record://app/orders/4", webURL: localWebURL)?.absoluteString, "instant-record://app/orders/4")
        XCTAssertEqual(localValidator.resolve("https://elsewhere.test/docs", webURL: localWebURL)?.absoluteString, "https://elsewhere.test/docs")

        // Local pages reject foreign, case-mismatched, explicit IDN, and scheme-relative IDN/fullwidth/ZWSP hosts.
        let rejectedLocalTargets = [
            "//evil.test/phish",
            "//APP/orders",
            "//\u{FF21}pp/orders",
            "//\u{FF41}pp/orders",
            "//\u{200B}app/orders",
            "//café.test/orders",
            "instant-record://evil.test/phish",
            "instant-record://café/orders",
            "instant-record://\u{FF41}\u{FF50}\u{FF50}/orders",
            "INSTANT-RECORD://app/orders/9",
            "instant-record://app:80/orders/9",
            "instant-record://app:/orders/9",
            "instant-record://user@app/orders/9",
        ]
        for candidate in rejectedLocalTargets {
            XCTAssertNil(localValidator.resolve(candidate, webURL: localWebURL), "local resolve must reject \(candidate.debugDescription)")
            XCTAssertNil(localValidator.shareableURL(candidate, webURL: localWebURL), "local shareableURL must reject \(candidate.debugDescription)")
            XCTAssertEqual(
                localValidator.sharedURL(candidate, webURL: localWebURL).absoluteString,
                "http://localhost:3999/orders",
                "local sharedURL must fall back for \(candidate.debugDescription)"
            )
        }

        XCTAssertEqual(localValidator.shareableURL("/orders/2", webURL: localWebURL)?.absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(localValidator.shareableURL("//app/orders/3", webURL: localWebURL)?.absoluteString, "http://localhost:3999/orders/3")
        XCTAssertEqual(localValidator.shareableURL("instant-record://app/orders/4", webURL: localWebURL)?.absoluteString, "http://localhost:3999/orders/4")
        XCTAssertEqual(localValidator.sharedURL(nil, webURL: localWebURL).absoluteString, "http://localhost:3999/orders")
        XCTAssertEqual(localValidator.sharedURL("/orders/2", webURL: localWebURL).absoluteString, "http://localhost:3999/orders/2")
        XCTAssertEqual(localValidator.sharedURL("//app/orders/3", webURL: localWebURL).absoluteString, "http://localhost:3999/orders/3")
        XCTAssertEqual(localValidator.sharedURL("instant-record://app/orders/4", webURL: localWebURL).absoluteString, "http://localhost:3999/orders/4")

        // Untrusted or tainted local webURLs fall back to server.
        for badLocalWeb in [
            URL(string: "instant-record://evil.test/orders")!,
            URL(string: "instant-record://app/orders/%00")!,
        ] {
            XCTAssertEqual(localValidator.resolve("?page=2", webURL: badLocalWeb)?.absoluteString, "http://localhost:3999?page=2", badLocalWeb.absoluteString)
            XCTAssertEqual(localValidator.shareableURL("?page=2", webURL: badLocalWeb)?.absoluteString, "http://localhost:3999?page=2", badLocalWeb.absoluteString)
            XCTAssertEqual(localValidator.sharedURL(nil, webURL: badLocalWeb).absoluteString, server.absoluteString, badLocalWeb.absoluteString)
        }

        let nonHTTPServer = URL(string: "file:///tmp")!
        let nonHTTPValidator = makeValidator(server: nonHTTPServer, allowsLocal: true)
        XCTAssertNil(nonHTTPValidator.shareableURL("instant-record://app/orders", webURL: localWebURL))
        XCTAssertEqual(nonHTTPValidator.sharedURL(nil, webURL: localWebURL), nonHTTPServer)
    }

    func testValidatorIsSendableAcrossConcurrentTasksAndHandlesSharedFallbacks() async {
        let validator = makeValidator(allowsLocal: true)
        XCTAssertEqual(validator.sharedURL("http://localhost:3999/orders/9", webURL: remoteWebURL).absoluteString, "http://localhost:3999/orders/9")
        XCTAssertEqual(validator.sharedURL("//evil.test/phish", webURL: localWebURL).absoluteString, "http://localhost:3999/orders")
        XCTAssertEqual(validator.sharedURL("javascript:alert(1)", webURL: remoteWebURL).absoluteString, "http://localhost:3999/orders/1")

        let crossTaskResult = await Task.detached {
            validator.resolve("/orders/5?q=café 2%26tea", webURL: URL(string: "http://localhost:3999/orders/1"))?.absoluteString
        }.value
        XCTAssertEqual(crossTaskResult, "http://localhost:3999/orders/5?q=caf%C3%A9%202%26tea")
    }

    func testComponentAwareWHATWGPreEncodingAcrossPathQueryFragmentAndExternalSchemes() {
        let remoteValidator = makeValidator(allowsLocal: false)
        let localValidator = makeValidator(allowsLocal: true)

        let acceptedRemote: [(input: String, expected: String, shareable: Bool)] = [
            ("/orders/a|b", "http://localhost:3999/orders/a%7Cb", true),
            ("/orders/a|b[1]/café%26tea", "http://localhost:3999/orders/a%7Cb%5B1%5D/caf%C3%A9%26tea", true),
            ("/orders?a=1|2", "http://localhost:3999/orders?a=1%7C2", true),
            ("/orders?b={x}", "http://localhost:3999/orders?b=%7Bx%7D", true),
            ("/orders?a=1^2", "http://localhost:3999/orders?a=1%5E2", true),
            ("/orders?a=`x`", "http://localhost:3999/orders?a=%60x%60", true),
            (
                "/orders/a|b?a=1|2&b={x}&c=1^2&d=`x`&e=%26&f=café#sec|1{a}^b%26c",
                "http://localhost:3999/orders/a%7Cb?a=1%7C2&b=%7Bx%7D&c=1%5E2&d=%60x%60&e=%26&f=caf%C3%A9#sec%7C1%7Ba%7D%5Eb%26c",
                true
            ),
            (
                "?a=1|2&b={x}&c=1^2&d=`x`&keep=%26",
                "http://localhost:3999/orders/1?a=1%7C2&b=%7Bx%7D&c=1%5E2&d=%60x%60&keep=%26",
                true
            ),
            ("/orders?next=/a?b={x}|1", "http://localhost:3999/orders?next=/a?b=%7Bx%7D%7C1", true),
            ("#sec|1{a}^b%26c", "http://localhost:3999/orders/1#sec%7C1%7Ba%7D%5Eb%26c", true),
            ("http://localhost:3999?a=1|2&b={x}&c=1^2&d=`x`", "http://localhost:3999?a=1%7C2&b=%7Bx%7D&c=1%5E2&d=%60x%60", true),
            ("http://localhost:3999#sec|1{a}^b", "http://localhost:3999#sec%7C1%7Ba%7D%5Eb", true),
            ("//localhost:3999?a=1|2&b={x}#sec|1{a}^b", "http://localhost:3999?a=1%7C2&b=%7Bx%7D#sec%7C1%7Ba%7D%5Eb", true),
            (
                "https://café.test/a|b?q={x}^2`y`&k=%26#s|1{z}^3",
                "https://xn--caf-dma.test/a%7Cb?q=%7Bx%7D%5E2%60y%60&k=%26#s%7C1%7Bz%7D%5E3",
                false
            ),
            ("mailto:a@b.c?subject=a|b&body={x}^2`z`&k=%26", "mailto:a@b.c?subject=a%7Cb&body=%7Bx%7D%5E2%60z%60&k=%26", false),
            ("mailto:?subject=a|b&body={x}^2`z`", "mailto:?subject=a%7Cb&body=%7Bx%7D%5E2%60z%60", false),
            ("mailto:a@b.c?subject=hi#sec|1{a}^b", "mailto:a@b.c?subject=hi#sec%7C1%7Ba%7D%5Eb", false),
            ("sms:+15551234567?body=a|b{c}^d`e`%26f", "sms:+15551234567?body=a%7Cb%7Bc%7D%5Ed%60e%60%26f", false),
            ("tel:+15551234567;ext=1|2", "tel:+15551234567;ext=1%7C2", false),
            ("facetime:a@b.c?k={x}|1", "facetime:a@b.c?k=%7Bx%7D%7C1", false),
        ]
        for item in acceptedRemote {
            XCTAssertEqual(
                remoteValidator.resolve(item.input, webURL: remoteWebURL)?.absoluteString,
                item.expected,
                "resolve(\(item.input.debugDescription))"
            )
            if item.shareable {
                XCTAssertEqual(
                    remoteValidator.shareableURL(item.input, webURL: remoteWebURL)?.absoluteString,
                    item.expected,
                    "shareableURL(\(item.input.debugDescription))"
                )
                XCTAssertEqual(
                    remoteValidator.sharedURL(item.input, webURL: remoteWebURL).absoluteString,
                    item.expected,
                    "sharedURL(\(item.input.debugDescription))"
                )
            } else {
                XCTAssertNil(remoteValidator.shareableURL(item.input, webURL: remoteWebURL), "shareableURL must reject \(item.input.debugDescription)")
            }
        }

        let localInput = "instant-record://app/orders/a|b?a=1|2&b={x}&c=1^2&d=`x`&keep=%26#sec|1{a}^b"
        XCTAssertEqual(
            localValidator.resolve(localInput, webURL: localWebURL)?.absoluteString,
            "instant-record://app/orders/a%7Cb?a=1%7C2&b=%7Bx%7D&c=1%5E2&d=%60x%60&keep=%26#sec%7C1%7Ba%7D%5Eb"
        )
        XCTAssertEqual(
            localValidator.shareableURL(localInput, webURL: localWebURL)?.absoluteString,
            "http://localhost:3999/orders/a%7Cb?a=1%7C2&b=%7Bx%7D&c=1%5E2&d=%60x%60&keep=%26#sec%7C1%7Ba%7D%5Eb"
        )
        XCTAssertEqual(
            localValidator.sharedURL(localInput, webURL: localWebURL).absoluteString,
            "http://localhost:3999/orders/a%7Cb?a=1%7C2&b=%7Bx%7D&c=1%5E2&d=%60x%60&keep=%26#sec%7C1%7Ba%7D%5Eb"
        )

        let rejected = [
            "/orders/{id}",
            "/orders/a{b}c",
            "/orders/a}b",
            "/orders/a`b",
            "/orders/a^b",
            "http://localhost:3999/orders/{id}?a=1",
            "instant-record://app/orders/{id}",
            "/orders#a`b",
            "/orders?a=`ok`#bad`frag",
            "/orders#frag?`still-in-fragment`",
            "mailto:a@b.c?body=`ok`#bad`frag",
            "/orders/<x>",
            "/orders?q=<script>",
            "/orders#a<b",
            "/orders?q=>1",
            "/orders#a\"b",
            "/orders?q=\"quoted\"",
            "/orders?a=1\\2",
            "/orders#a\\b",
            "/orders#a#b",
            "/orders?a=1|2#x|1#y",
            "http://evil|host.test/orders",
            "http://evil{host}.test/orders",
            "https://café|host.test/orders",
            "facetime://user|bad@example.test",
            "facetime://user{bad}@example.test",
            "mailto:{bad}@example.test",
            "mailto:a`b@example.test",
            "tel:{bad}",
            "tel:1^2",
            "sms:{bad}",
            "facetime:{bad}",
        ]
        for candidate in rejected {
            XCTAssertNil(localValidator.resolve(candidate, webURL: remoteWebURL), "must reject \(candidate.debugDescription)")
            XCTAssertNil(localValidator.shareableURL(candidate, webURL: remoteWebURL), "shareableURL must reject \(candidate.debugDescription)")
        }
    }
}
