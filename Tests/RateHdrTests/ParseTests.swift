import XCTest

@testable import RateHdr

#if canImport(FoundationEssentials)
    import FoundationEssentials
#endif

let NOW = Date(timeIntervalSince1970: 1_797_905_700) // 2026-12-22T02:15:00Z

func hdr(_ kv: String...) -> [(String, String)] {
    stride(from: 0, to: kv.count, by: 2).map { (kv[$0], kv[$0 + 1]) }
}

func parse(_ kv: String...) -> RateLimitInfo {
    RateLimitInfo.parse(stride(from: 0, to: kv.count, by: 2).map { (kv[$0], kv[$0 + 1]) }, now: NOW)
}

func after(_ d: Duration) -> Date { NOW.addingTimeInterval(seconds(d)) }
func secs(_ n: Int64) -> Duration { .seconds(n) }
func millis(_ n: Int64) -> Duration { .milliseconds(n) }
func minutes(_ n: Int64) -> Duration { .seconds(n * 60) }

func lim(
    _ name: String, _ kind: Kind, _ scheme: Scheme, _ max: Int64?, _ remaining: Int64?, _ reset: Date?,
    _ window: Duration? = nil
) -> Limit {
    Limit(name: name, kind: kind, scheme: scheme, max: max, remaining: remaining, reset: reset, window: window)
}

final class ParseTests: XCTestCase {
    struct Case {
        let name: String
        let headers: [(String, String)]
        let source: Set<Scheme>
        var limits: [Limit] = []
        var retryAfter: Duration? = nil
    }

    func testProviders() {
        let cases: [Case] = [
            // Sample values from https://developers.openai.com/api/docs/guides/rate-limits
            Case(
                name: "openai",
                headers: hdr(
                    "Retry-After", "56",
                    "x-ratelimit-limit-requests", "60",
                    "x-ratelimit-limit-tokens", "150000",
                    "x-ratelimit-remaining-requests", "59",
                    "x-ratelimit-remaining-tokens", "149984",
                    "x-ratelimit-reset-requests", "1s",
                    "x-ratelimit-reset-tokens", "6m0s",
                    "x-ratelimit-limit-project-tokens", "60000",
                    "x-ratelimit-remaining-project-tokens", "57000",
                    "x-ratelimit-reset-project-tokens", "3s",
                    "x-request-id", "req_123"
                ),
                source: [.retryAfter, .openAI],
                limits: [
                    lim("project-tokens", .tokens, .openAI, 60000, 57000, after(secs(3))),
                    lim("requests", .requests, .openAI, 60, 59, after(secs(1))),
                    lim("tokens", .tokens, .openAI, 150_000, 149_984, after(minutes(6))),
                ],
                retryAfter: secs(56)
            ),
            // https://learn.microsoft.com/en-us/azure/ai-foundry/openai/how-to/quota
            Case(
                name: "azure openai",
                headers: hdr(
                    "x-ratelimit-limit-requests", "60",
                    "x-ratelimit-limit-tokens", "150000",
                    "x-ratelimit-remaining-requests", "59",
                    "x-ratelimit-remaining-tokens", "149984",
                    "x-ratelimit-reset-requests", "10",
                    "x-ratelimit-reset-tokens", "300",
                    "retry-after-ms", "2000"
                ),
                source: [.retryAfter, .openAI],
                limits: [
                    lim("requests", .requests, .openAI, 60, 59, after(secs(10))),
                    lim("tokens", .tokens, .openAI, 150_000, 149_984, after(secs(300))),
                ],
                retryAfter: secs(2)
            ),
            // https://console.groq.com/docs/rate-limits
            Case(
                name: "groq",
                headers: hdr(
                    "retry-after", "2",
                    "x-ratelimit-limit-requests", "14400",
                    "x-ratelimit-limit-tokens", "18000",
                    "x-ratelimit-remaining-requests", "14370",
                    "x-ratelimit-remaining-tokens", "17997",
                    "x-ratelimit-reset-requests", "2m59.56s",
                    "x-ratelimit-reset-tokens", "7.66s"
                ),
                source: [.retryAfter, .openAI],
                limits: [
                    lim("requests", .requests, .openAI, 14400, 14370, after(minutes(2) + millis(59560))),
                    lim("tokens", .tokens, .openAI, 18000, 17997, after(millis(7660))),
                ],
                retryAfter: secs(2)
            ),
            // Mistral names carry the window and send no reset.
            // https://docs.mistral.ai/resources/known-limitations
            Case(
                name: "mistral",
                headers: hdr(
                    "x-ratelimit-limit-tokens-minute", "625000",
                    "x-ratelimit-remaining-tokens-minute", "624988",
                    "x-ratelimit-tokens-query-cost", "12",
                    "x-ratelimit-limit-req-minute", "125",
                    "x-ratelimit-limit-ocr-pages-minute", "1000",
                    "x-ratelimit-remaining-ocr-pages-minute", "998"
                ),
                source: [.openAI],
                limits: [
                    lim("ocr-pages-minute", "ocr_pages", .openAI, 1000, 998, nil, minutes(1)),
                    lim("req-minute", .requests, .openAI, 125, nil, nil, minutes(1)),
                    lim("tokens-minute", .tokens, .openAI, 625_000, 624_988, nil, minutes(1)),
                ]
            ),
            // https://platform.claude.com/docs/en/api/rate-limits
            Case(
                name: "anthropic",
                headers: hdr(
                    "retry-after", "30",
                    "anthropic-ratelimit-requests-limit", "50",
                    "anthropic-ratelimit-requests-remaining", "0",
                    "anthropic-ratelimit-requests-reset", "2026-12-22T02:15:30Z",
                    "anthropic-ratelimit-tokens-limit", "120000",
                    "anthropic-ratelimit-tokens-remaining", "90000",
                    "anthropic-ratelimit-tokens-reset", "2026-12-22T02:15:12Z",
                    "anthropic-ratelimit-input-tokens-limit", "100000",
                    "anthropic-ratelimit-input-tokens-remaining", "80000",
                    "anthropic-ratelimit-input-tokens-reset", "2026-12-22T02:15:12Z",
                    "anthropic-ratelimit-output-tokens-limit", "20000",
                    "anthropic-ratelimit-output-tokens-remaining", "10000",
                    "anthropic-ratelimit-output-tokens-reset", "2026-12-22T02:15:06.5Z",
                    "anthropic-priority-input-tokens-limit", "5000",
                    "anthropic-priority-input-tokens-remaining", "5000",
                    "anthropic-priority-input-tokens-reset", "2026-12-22T02:16:00Z",
                    "anthropic-ratelimit-unified-reset", "1790000000",
                    "anthropic-organization-id", "org-1",
                    "request-id", "req_1"
                ),
                source: [.retryAfter, .anthropic],
                limits: [
                    lim("input-tokens", .inputTokens, .anthropic, 100_000, 80000, after(secs(12))),
                    lim("output-tokens", .outputTokens, .anthropic, 20000, 10000, after(millis(6500))),
                    lim("priority-input-tokens", .inputTokens, .anthropic, 5000, 5000, after(minutes(1))),
                    lim("requests", .requests, .anthropic, 50, 0, after(secs(30))),
                    lim("tokens", .tokens, .anthropic, 120_000, 90000, after(secs(12))),
                ],
                retryAfter: secs(30)
            ),
            // https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
            Case(
                name: "github",
                headers: hdr(
                    "X-RateLimit-Limit", "5000",
                    "X-RateLimit-Remaining", "0",
                    "X-RateLimit-Used", "5000",
                    "X-RateLimit-Reset", "1797906600", // 2026-12-22T02:30:00Z
                    "X-RateLimit-Resource", "core"
                ),
                source: [.xRateLimit],
                limits: [
                    Limit(
                        name: "core", kind: .requests, scheme: .xRateLimit, max: 5000, remaining: 0, used: 5000,
                        reset: after(minutes(15))
                    ),
                ]
            ),
            // Reset in Unix milliseconds. https://openrouter.ai/docs/api-reference/limits
            Case(
                name: "openrouter",
                headers: hdr(
                    "X-RateLimit-Limit", "20",
                    "X-RateLimit-Remaining", "0",
                    "X-RateLimit-Reset", "1797905760000" // 2026-12-22T02:16:00Z
                ),
                source: [.xRateLimit],
                limits: [lim("default", .requests, .xRateLimit, 20, 0, after(minutes(1)))]
            ),
            // Drafts 08-11 parameters, as sent by Cloudflare.
            // https://developers.cloudflare.com/fundamentals/api/reference/limits/
            Case(
                name: "cloudflare",
                headers: hdr(
                    "Ratelimit", "\"default\";r=50;t=30",
                    "Ratelimit-Policy", "\"default\";q=100;w=60"
                ),
                source: [.ietf],
                limits: [lim("default", .requests, .ietf, 100, 50, after(secs(30)), minutes(1))]
            ),
            // draft-ietf-httpapi-ratelimit-headers-12 examples.
            Case(
                name: "ietf draft 12",
                headers: hdr(
                    "RateLimit-Policy", "burst;q=100;w=60,\"daily\";q=1000;w=86400",
                    "RateLimit", "default;a=50;w=30, DAILY;a=0;w=3600;c=1"
                ),
                source: [.ietf],
                limits: [
                    lim("burst", .requests, .ietf, 100, nil, nil, minutes(1)),
                    lim("daily", .requests, .ietf, 1000, 0, after(minutes(60)), secs(86400)),
                    lim("default", .requests, .ietf, nil, 50, after(secs(30))),
                ]
            ),
            Case(
                name: "ietf quota unit and partition key",
                headers: hdr(
                    "RateLimit-Policy", "\"bytes\";q=1048576;qu=\"content-bytes\";w=60;pk=:dXNlcjE=:",
                    "RateLimit", "\"bytes\";a=1024;pk=:dXNlcjE=:"
                ),
                source: [.ietf],
                limits: [lim("bytes", "content_bytes", .ietf, 1_048_576, 1024, nil, minutes(1))]
            ),
            // draft-ietf-httpapi-ratelimit-headers-06 example.
            Case(
                name: "ietf legacy trio",
                headers: hdr("RateLimit-Limit", "10", "RateLimit-Remaining", "1", "RateLimit-Reset", "7"),
                source: [.ietfLegacy],
                limits: [lim("default", .requests, .ietfLegacy, 10, 1, after(secs(7)))]
            ),
            Case(
                name: "ietf legacy with policy in limit",
                headers: hdr(
                    "RateLimit-Limit", "100, 100;w=60, 1000;w=3600", "RateLimit-Remaining", "0", "RateLimit-Reset", "42"
                ),
                source: [.ietfLegacy],
                limits: [lim("default", .requests, .ietfLegacy, 100, 0, after(secs(42)), minutes(1))]
            ),
            Case(name: "nothing", headers: hdr("Content-Type", "application/json"), source: []),
        ]
        for c in cases {
            let got = RateLimitInfo.parse(c.headers, now: NOW)
            XCTAssertEqual(got.source, c.source, "\(c.name): source")
            XCTAssertEqual(got.retryAfter, c.retryAfter, "\(c.name): retryAfter")
            XCTAssertEqual(got.limits, c.limits, c.name)
        }
    }

    func testResetHeuristic() {
        let cases: [(String, Date?)] = [
            ("0", NOW),
            ("30", after(secs(30))),
            ("59.70", after(millis(59700))),
            ("999999999", after(secs(999_999_999))), // just under the epoch threshold
            ("1797906600", Date(timeIntervalSince1970: 1_797_906_600)),
            ("1797906600.5", Date(timeIntervalSince1970: 1_797_906_600.5)),
            ("1797906600000", Date(timeIntervalSince1970: 1_797_906_600)),
            ("20ms", after(millis(20))),
            ("1h2m3.5s", after(minutes(62) + millis(3500))),
            ("2026-12-22T02:15:30Z", after(secs(30))),
            ("2026-12-21T18:15:30-08:00", after(secs(30))),
            ("Tue, 22 Dec 2026 02:16:00 GMT", after(minutes(1))),
            ("Tuesday, 22-Dec-26 02:16:00 GMT", after(minutes(1))),
            ("Tue Dec 22 02:16:00 2026", after(minutes(1))),
            ("-5", nil),
            ("-5s", nil),
            ("1e9", nil),
            ("soon", nil),
            ("", nil),
            ("99999999999999999999", nil),
            ("100000000000000", Date(timeIntervalSince1970: 100_000_000_000)), // upper cap, year 5138
            ("100000000000001", nil),
            ("1797906600000000", nil), // microseconds
            ("1797906600000000000", nil), // nanoseconds
        ]
        for (input, want) in cases {
            XCTAssertEqual(parseReset(input[...], now: NOW), want, "parseReset(\"\(input)\")")
        }
    }

    func testRetryAfter() {
        let cases: [([(String, String)], Duration?)] = [
            (hdr("Retry-After", "120"), secs(120)),
            (hdr("Retry-After", "0"), .zero),
            (hdr("Retry-After", "1.5"), millis(1500)),
            (hdr("Retry-After", "Tue, 22 Dec 2026 02:15:15 GMT"), secs(15)),
            (hdr("Retry-After", "Wed, 21 Oct 2015 07:28:00 GMT"), .zero),
            (hdr("Retry-After", "1", "retry-after-ms", "750"), millis(750)),
            (hdr("Retry-After", "3", "retry-after-ms", "x"), secs(3)),
            (hdr("retry-after", "4"), secs(4)),
            (hdr("Retry-After", "-1"), nil),
            (hdr("Retry-After", "later"), nil),
            (hdr("Retry-After", ""), nil),
            (hdr("Retry-After", "9223372036.854776"), maxWait),
            (hdr("Retry-After", "9223372030"), secs(9_223_372_030)),
            (hdr("Retry-After", String(repeating: "9", count: 400)), maxWait),
            (hdr("retry-after-ms", "9223372036854.776"), maxWait),
            (hdr("retry-after-ms", "1e3"), nil),
        ]
        for (h, want) in cases {
            let info = RateLimitInfo.parse(h, now: NOW)
            XCTAssertEqual(info.retryAfter, want, "\(h)")
            XCTAssertEqual(info.source.contains(.retryAfter), want != nil, "source for \(h)")
        }
    }

    func testWaitFor() {
        let cases: [([(String, String)], Duration?)] = [
            (hdr("Retry-After", "5", "x-ratelimit-remaining-requests", "0", "x-ratelimit-reset-requests", "1m"), secs(5)),
            (
                hdr(
                    "x-ratelimit-remaining-requests", "0", "x-ratelimit-reset-requests", "10s",
                    "x-ratelimit-remaining-tokens", "0", "x-ratelimit-reset-tokens", "20s"
                ), secs(20)
            ),
            (
                hdr(
                    "x-ratelimit-remaining-requests", "0", "x-ratelimit-reset-requests", "10s",
                    "x-ratelimit-remaining-tokens", "500", "x-ratelimit-reset-tokens", "5m"
                ), secs(10)
            ),
            (hdr("X-RateLimit-Remaining", "0", "X-RateLimit-Reset", "1797900000"), .zero),
            (hdr("x-ratelimit-remaining-requests", "3", "x-ratelimit-reset-requests", "10s"), nil),
            (hdr("x-ratelimit-remaining-tokens-minute", "0"), nil),
            (
                hdr("X-RateLimit-Remaining", "0", "X-RateLimit-Reset", "1797906600", "X-RateLimit-Reset-After", "2.5"),
                millis(2500)
            ),
            (hdr("RateLimit", "\"x\";a=0;w=9"), secs(9)),
            (hdr(), nil),
        ]
        for (h, want) in cases {
            XCTAssertEqual(RateLimitInfo.parse(h, now: NOW).waitFor(), want, "\(h)")
        }
    }

    func testWaitForRetry() {
        let cases: [([(String, String)], Duration?)] = [
            (hdr("Retry-After", "7", "x-ratelimit-reset-tokens", "2s"), secs(7)),
            (
                hdr(
                    "x-ratelimit-remaining-tokens", "0", "x-ratelimit-reset-tokens", "9s",
                    "x-ratelimit-remaining-requests", "5", "x-ratelimit-reset-requests", "1s"
                ), secs(9)
            ),
            (
                hdr(
                    "x-ratelimit-remaining-tokens", "100", "x-ratelimit-reset-tokens", "6m0s",
                    "x-ratelimit-remaining-requests", "5", "x-ratelimit-reset-requests", "1s"
                ), secs(1)
            ),
            (
                hdr(
                    "anthropic-ratelimit-requests-remaining", "3", "anthropic-ratelimit-requests-reset",
                    "2026-12-22T02:14:00Z"
                ), nil
            ),
            (hdr("Content-Type", "text/plain"), nil),
        ]
        for (h, want) in cases {
            XCTAssertEqual(RateLimitInfo.parse(h, now: NOW).waitForRetry(), want, "\(h)")
        }
    }

    func testHugeWaitsAreClamped() {
        XCTAssertEqual(parse("Retry-After", "Fri, 31 Dec 9999 23:59:59 GMT").retryAfter, maxWait)
        let far = parse(
            "anthropic-ratelimit-requests-remaining", "0",
            "anthropic-ratelimit-requests-reset", "9999-12-31T23:59:59Z"
        )
        XCTAssertEqual(far.waitFor(), maxWait)
        XCTAssertEqual(far.waitForRetry(), maxWait)
    }

    func testIETFMalformedIgnored() {
        for v in [
            "\"a\";r=1,",
            "\"a\";r=1 \"b\";r=2",
            "10;w=1", // draft-06 style policy item, not a token or string
            "\"unterminated;r=1",
            "(inner list);r=1",
            "\"a\";R=1",
        ] {
            XCTAssertEqual(parse("RateLimit", v).limits, [], "RateLimit \(v)")
        }
        // Empty identifiers are skipped.
        XCTAssertEqual(parse("RateLimit-Policy", "\"\";q=0", "RateLimit", "\"\";a=1").limits, [])
        // A missing required parameter skips only that item.
        XCTAssertEqual(parse("RateLimit", "\"a\";w=1, \"b\";a=2").limits.map(\.name), ["b"])
    }

    func testIETFMultipleFieldLines() {
        XCTAssertEqual(parse("RateLimit", "\"a\";a=1", "RateLimit", "\"b\";a=2").limits.count, 2)
    }

    func testIETFConcurrentRequests() {
        let info = parse("RateLimit-Policy", "\"conc\";q=10;qu=\"concurrent-requests\"", "RateLimit", "\"conc\";a=0")
        XCTAssertEqual(info.limits.count, 1)
        XCTAssertEqual(info.limits.first?.kind, .concurrentRequests)
        XCTAssertEqual(info.limits.first?.max, 10)
        XCTAssertNil(info.find(.requests), "concurrent-requests should not count as requests")
    }

    func testCountParsing() {
        let cases: [(String, Int64?)] = [("5", 5), (" 7 ", 7), ("100.0", 100), ("1.5", nil), ("-3", nil), ("abc", nil)]
        for (input, want) in cases { XCTAssertEqual(parseCount(input[...]), want, "parseCount(\"\(input)\")") }
    }

    func testKinds() {
        let cases: [(String, Kind)] = [
            ("requests", .requests),
            ("req-minute", .requests),
            ("tokens", .tokens),
            ("tokens_usage_based", .tokens),
            ("project-tokens", .tokens),
            ("input-tokens", .inputTokens),
            ("priority-output-tokens", .outputTokens),
            ("fast-input-tokens", .inputTokens),
            ("content-bytes", "content_bytes"),
            ("images", "images"),
            ("concurrent-requests", .concurrentRequests),
        ]
        for (input, want) in cases { XCTAssertEqual(kindOf(input), want, "kindOf(\"\(input)\")") }
    }

    func testFind() {
        let info = parse("x-ratelimit-remaining-tokens", "9", "x-ratelimit-remaining-requests", "1")
        XCTAssertEqual(info.find(.tokens)?.remaining, 9)
        XCTAssertNil(info.find(.inputTokens))
    }

    func testEmptyValuesSkipped() {
        let info = parse("x-ratelimit-remaining-requests", "", "x-ratelimit-remaining-requests", "4")
        XCTAssertEqual(info.limits.map(\.remaining), [4])
        XCTAssertTrue(parse("x-ratelimit-remaining-requests", "n/a").limits.isEmpty)
    }

    func testDictionaryCanonicalSpellingWins() {
        for _ in 0..<20 {
            let a = RateLimitInfo.parse(["retry-after": "9", "Retry-After": "1", "RETRY-AFTER": "5"], now: NOW)
            XCTAssertEqual(a.retryAfter, secs(1), "canonical key should win")
            let b = RateLimitInfo.parse(["retry-after": "9", "RETRY-AFTER": "5"], now: NOW)
            XCTAssertEqual(b.retryAfter, secs(5), "sorted order should win")
        }
    }

    func testMultiValueDictionary() {
        let info = RateLimitInfo.parse(["Retry-After": [" ", "3"], "RateLimit": ["\"a\";a=1", "\"b\";a=2"]], now: NOW)
        XCTAssertEqual(info.retryAfter, secs(3))
        XCTAssertEqual(info.limits.map(\.name), ["a", "b"])
    }

    func testJoinedValues() {
        // HTTPURLResponse and some proxies join repeated lines with ", ".
        XCTAssertEqual(RateLimitInfo.parse(["Retry-After": "5, 5"], now: NOW).retryAfter, secs(5))
        XCTAssertEqual(RateLimitInfo.parse(["retry-after": " , 7, 9"], now: NOW).retryAfter, secs(7))
        XCTAssertEqual(parse("Retry-After", "5, 5").retryAfter, secs(5))
        XCTAssertEqual(RateLimitInfo.parse(["retry-after-ms": "250, 250"], now: NOW).retryAfter, millis(250))
        let date = "Tue, 22 Dec 2026 02:15:30 GMT"
        XCTAssertEqual(parse("Retry-After", date).retryAfter, secs(30))
        XCTAssertEqual(parse("Retry-After", "\(date), \(date)").retryAfter, secs(30))
        XCTAssertEqual(parse("Retry-After", "\(date), 5").retryAfter, secs(30))
        let rfc850 = "Tuesday, 22-Dec-26 02:15:40 GMT"
        XCTAssertEqual(parse("Retry-After", "\(rfc850), \(rfc850)").retryAfter, secs(40))
        let asctime = "Tue Dec 22 02:15:50 2026"
        XCTAssertEqual(parse("Retry-After", "\(asctime), \(asctime)").retryAfter, secs(50))

        let gh = RateLimitInfo.parse(
            [
                "X-RateLimit-Limit": "60, 60",
                "X-RateLimit-Remaining": "0, 0",
                "X-RateLimit-Reset": "1797905760, 1797905760",
                "X-RateLimit-Resource": "core, core",
            ],
            now: NOW
        )
        XCTAssertEqual(gh.limits, [lim("core", .requests, .xRateLimit, 60, 0, after(secs(60)))])
        let at = "Tue, 22 Dec 2026 02:16:00 GMT"
        let rst = RateLimitInfo.parse(["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": at + ", " + at], now: NOW)
        XCTAssertEqual(rst.limits.map(\.reset), [after(secs(60))])
        let oa = RateLimitInfo.parse(
            ["x-ratelimit-remaining-tokens": "10, 10", "x-ratelimit-reset-tokens": "6m0s, 6m0s"], now: NOW
        )
        XCTAssertEqual(oa.limits.map(\.remaining), [10])
        XCTAssertEqual(oa.limits.map(\.reset), [after(minutes(6))])
        let an = parse(
            "anthropic-ratelimit-requests-remaining", "3, 3",
            "anthropic-ratelimit-requests-reset", "2026-12-22T02:16:00Z, 2026-12-22T02:16:00Z"
        )
        XCTAssertEqual(an.limits.map(\.remaining), [3])
        XCTAssertEqual(an.limits.map(\.reset), [after(secs(60))])

        // Lists are read whole.
        let ietf = RateLimitInfo.parse(
            ["RateLimit": "\"a\";r=1;t=5, \"b\";r=2", "RateLimit-Policy": "\"a\";q=10, \"b\";q=20"], now: NOW
        )
        XCTAssertEqual(ietf.limits.map(\.name), ["a", "b"])
        XCTAssertEqual(ietf.limits.map(\.max), [10, 20])
        let legacy = RateLimitInfo.parse(
            ["RateLimit-Limit": "100, 100;w=60", "RateLimit-Remaining": "40, 40"], now: NOW
        )
        XCTAssertEqual(legacy.limits.map(\.window), [secs(60)])
        XCTAssertEqual(legacy.limits.map(\.remaining), [40])
    }

    func testLegacyResetHTTPDate() {
        let info = parse("RateLimit-Remaining", "0", "RateLimit-Reset", "Tue, 22 Dec 2026 02:16:00 GMT")
        XCTAssertEqual(info.limits.map(\.reset), [after(secs(60))])
    }

    func testSplitJoined() {
        XCTAssertEqual(splitJoined("retry-after", "5"), ["5"])
        XCTAssertEqual(splitJoined("retry-after", "5, 6"), ["5", " 6"])
        XCTAssertEqual(splitJoined("retry-after", "5, Wed"), ["5", " Wed"])
        XCTAssertEqual(splitJoined("retry-after", "Wed"), ["Wed"])
        XCTAssertEqual(splitJoined("retry-after", "Wed,"), ["Wed,"])
        XCTAssertEqual(splitJoined("ratelimit-limit", "1, 1;w=1"), ["1, 1;w=1"])
        XCTAssertEqual(splitJoined("ratelimit-policy", "a, b"), ["a, b"])
        XCTAssertEqual(splitJoined("link", "<a>, <b>"), ["<a>, <b>"])
    }

    func testLinesFirstNonEmptyWins() {
        XCTAssertEqual(parse("retry-after", " ", "Retry-After", "2", "RETRY-AFTER", "8").retryAfter, secs(2))
    }

    func testExhaustedAndEmpty() {
        XCTAssertTrue(Limit(name: "x", kind: .requests, scheme: .openAI, remaining: 0).isExhausted)
        XCTAssertFalse(Limit(name: "x", kind: .requests, scheme: .openAI).isExhausted)
        XCTAssertTrue(parse().isEmpty)
        XCTAssertFalse(parse("Retry-After", "1").isEmpty)
    }

    func testGoDurations() {
        XCTAssertEqual(GoDuration.parse("1.5us"), .nanoseconds(1500))
        XCTAssertEqual(GoDuration.parse("2\u{00B5}s"), .nanoseconds(2000))
        XCTAssertEqual(GoDuration.parse("0"), .zero)
        XCTAssertEqual(GoDuration.parse(".5s"), millis(500))
        XCTAssertEqual(GoDuration.parse("+1s"), secs(1))
        XCTAssertNil(GoDuration.parse("5"))
        XCTAssertNil(GoDuration.parse("1 s"))
        XCTAssertNil(GoDuration.parse("3d"))
        XCTAssertNil(GoDuration.parse("."))
        XCTAssertNil(GoDuration.parse("9999999999h"))
        XCTAssertNil(GoDuration.parse("9223372036854775808ns9223372036854775808ns"))
        XCTAssertNil(GoDuration.parse("9223372036854775808ns1ns"))
        XCTAssertNil(GoDuration.parse("9223372036854775807ns1ns"))
        XCTAssertEqual(GoDuration.parse("9223372036854775806ns1ns"), .nanoseconds(Int64.max))
        XCTAssertNil(GoDuration.parse("1" + String(repeating: "0", count: 400) + "h"))
    }

    func testDates() {
        XCTAssertNil(HTTPDate.parse("Tue, 30 Feb 2026 02:16:00 GMT", now: NOW))
        XCTAssertNil(HTTPDate.parse("Tue, 22 Dec 2026 02:16:00 UTC", now: NOW))
        XCTAssertNil(HTTPDate.parse("Tue, 22 Dec 2026 24:00:00 GMT", now: NOW))
        XCTAssertNil(HTTPDate.parse("Xyz, 06 Nov 1994 08:49:37 GMT", now: NOW))
        XCTAssertNil(HTTPDate.parse("Sunnyday, 06-Nov-94 08:49:37 GMT", now: NOW))
        XCTAssertEqual(HTTPDate.parse("Sun Nov  6 08:49:37 1994", now: NOW), Date(timeIntervalSince1970: 784_111_777))
        XCTAssertEqual(HTTPDate.parse("Sun, 06 Nov 1994 08:49:37 GMT", now: NOW), Date(timeIntervalSince1970: 784_111_777))
        XCTAssertEqual(HTTPDate.parse("Wed, 29 Feb 2000 00:00:00 GMT", now: NOW), Date(timeIntervalSince1970: 951_782_400))
        XCTAssertNil(RFC3339.parse("2026-12-22 02:15:30Z"))
        XCTAssertNil(RFC3339.parse("2026-12-22T02:15:30"))
        XCTAssertNil(RFC3339.parse("2026-13-22T02:15:30Z"))
        XCTAssertEqual(RFC3339.parse("1970-01-01T00:00:00.123456789Z")?.timeIntervalSince1970 ?? 0, 0.123456789, accuracy: 1e-6)
        XCTAssertEqual(RFC3339.parse("2026-12-22T11:15:30+09:00"), after(secs(30)))
    }

    func utc(_ s: String) -> Date { RFC3339.parse(Substring(s))! }

    func testRFC850TwoDigitYear() {
        let cases: [(String, String?)] = [
            ("Tuesday, 22-Dec-26 02:16:00 GMT", "2026-12-22T02:16:00Z"),
            ("Sunday, 06-Nov-94 08:49:37 GMT", "1994-11-06T08:49:37Z"),
            ("Friday, 01-Jan-27 00:00:00 GMT", "2027-01-01T00:00:00Z"),
            ("Wednesday, 01-Jan-70 00:00:00 GMT", "2070-01-01T00:00:00Z"), // the old 1969 pivot said 1970
            ("Tuesday, 22-Dec-76 02:15:00 GMT", "2076-12-22T02:15:00Z"), // exactly 50 years ahead
            ("Wednesday, 22-Dec-76 02:15:01 GMT", "1976-12-22T02:15:01Z"), // one second past that
            ("Saturday, 01-Jan-77 00:00:00 GMT", "1977-01-01T00:00:00Z"),
            ("Tuesday, 29-Feb-00 00:00:00 GMT", "2000-02-29T00:00:00Z"),
            ("Wednesday, 30-Feb-00 00:00:00 GMT", nil),
        ]
        for (input, want) in cases {
            XCTAssertEqual(HTTPDate.parse(Substring(input), now: NOW), want.map(utc), input)
        }

        // Across a century: in 2099, "01" is 2101 and "50" is 2050.
        let late = utc("2099-06-01T00:00:00Z")
        let lateCases: [(String, String)] = [
            ("Saturday, 01-Jan-01 00:00:00 GMT", "2101-01-01T00:00:00Z"),
            ("Saturday, 01-Jan-50 00:00:00 GMT", "2050-01-01T00:00:00Z"),
            // 2048 is more than 50 years back, so "48" is 2148.
            ("Thursday, 29-Feb-48 00:00:00 GMT", "2148-02-29T00:00:00Z"),
            // The other two forms keep their four-digit year whatever now is.
            ("Sun, 06 Nov 1994 08:49:37 GMT", "1994-11-06T08:49:37Z"),
            ("Sun Nov  6 08:49:37 1994", "1994-11-06T08:49:37Z"),
        ]
        for (input, want) in lateCases {
            XCTAssertEqual(HTTPDate.parse(Substring(input), now: late), utc(want), input)
        }
    }

    func testRFC850LeapDayAndExtremeNow() {
        let leap = utc("2028-02-29T12:00:00Z")
        XCTAssertNil(HTTPDate.parse("Tuesday, 29-Feb-78 12:00:00 GMT", now: leap)) // 2078 has no 29 Feb
        // now is 29 Feb, so the window ends on 28 Feb 2078 at the same time of day.
        XCTAssertEqual(HTTPDate.parse("Monday, 28-Feb-78 12:00:00 GMT", now: leap), utc("2078-02-28T12:00:00Z"))
        XCTAssertEqual(HTTPDate.parse("Tuesday, 28-Feb-78 12:00:01 GMT", now: leap), utc("1978-02-28T12:00:01Z"))

        // A now before 1970 and one with a fraction of a second.
        XCTAssertEqual(
            HTTPDate.parse("Tuesday, 06-Nov-94 08:49:37 GMT", now: utc("1940-01-01T00:00:00Z")),
            utc("1894-11-06T08:49:37Z")
        )
        // Half a second before NOW, so 02:15:00 in 2076 is just past the window. Rounding the clock
        // to the nearest or next second would wrongly keep it.
        let frac = Date(timeIntervalSince1970: NOW.timeIntervalSince1970 - 0.5)
        XCTAssertEqual(HTTPDate.parse("Tuesday, 22-Dec-76 02:15:00 GMT", now: frac), utc("1976-12-22T02:15:00Z"))

        // A now far outside any real clock skips the date instead of misbehaving.
        for t in [1e15, -1e15, Double.infinity, -Double.infinity, Double.nan] {
            let now = Date(timeIntervalSince1970: t)
            XCTAssertNil(HTTPDate.parse("Sunday, 06-Nov-94 08:49:37 GMT", now: now), "\(t)")
            let info = RateLimitInfo.parse([("Retry-After", "Sunday, 06-Nov-94 08:49:37 GMT")], now: now)
            XCTAssertNil(info.retryAfter, "\(t)")
        }
    }

    func testRFC850UsesNow() {
        // The 1969 pivot read this as 1970, a date in the past, so the wait came out as zero.
        XCTAssertEqual(parse("Retry-After", "Wednesday, 01-Jan-70 00:00:00 GMT").retryAfter, secs(1_357_854_300))
        XCTAssertEqual(parseReset("Wednesday, 01-Jan-70 00:00:00 GMT", now: NOW), utc("2070-01-01T00:00:00Z"))
        let info = parse("RateLimit-Remaining", "0", "RateLimit-Reset", "Wednesday, 01-Jan-70 00:00:00 GMT")
        XCTAssertEqual(info.limits.map(\.reset), [utc("2070-01-01T00:00:00Z")])
    }

    func testCivilFromDays() {
        for days in [-1_000_000, -719_468, -1, 0, 1, 10_957, 11_016, 20_809, 2_932_896] {
            let (y, m, d) = civilFromDays(days)
            XCTAssertEqual(daysFromCivil(y, m, d), days, "\(days)")
        }
        let leap = civilFromDays(11_016)
        XCTAssertEqual([leap.year, leap.month, leap.day], [2000, 2, 29])
        let before = civilFromDays(-1)
        XCTAssertEqual([before.year, before.month, before.day], [1969, 12, 31])
    }

    func testPublicInit() {
        let l = Limit(name: "requests", kind: .requests, scheme: .openAI, remaining: 0, reset: after(secs(4)))
        let info = RateLimitInfo(at: NOW, source: [.openAI], limits: [l], retryAfter: nil)
        XCTAssertEqual(info.waitFor(), secs(4))
    }

    func testDescriptionIsReadable() {
        let s = parse("Retry-After", "1", "x-ratelimit-remaining-requests", "0").description
        XCTAssertTrue(s.contains("source: retry-after|openai"), s)
    }

    func testCanonicalHeaderKey() {
        XCTAssertEqual(canonicalHeaderKey("x-ratelimit-LIMIT"), "X-Ratelimit-Limit")
        XCTAssertEqual(canonicalHeaderKey("retry after"), "retry after")
    }
}

final class FuzzTests: XCTestCase {
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testRandomValuesNeverCrash() {
        var rnd = SplitMix(state: 94)
        let names = [
            "retry-after", "retry-after-ms", "ratelimit", "ratelimit-policy", "ratelimit-limit",
            "ratelimit-remaining", "ratelimit-reset", "x-ratelimit-limit", "x-ratelimit-reset",
            "x-ratelimit-reset-after", "x-ratelimit-remaining-tokens", "x-ratelimit-reset-requests",
            "anthropic-ratelimit-tokens-reset", "x-ratelimit-used", "x-ratelimit-requests-reset",
            "x-rate-limit-reset", "x-user-limit-24hour-remaining", "x-hubspot-ratelimit-interval-milliseconds",
            "x-hubspot-ratelimit-max", "x-shopify-shop-api-call-limit", "x-ratelimit-bucket", "x-rate-limit",
            "x-rate-limit-interval", "zendesk-ratelimit-tickets-index",
        ]
        let alphabet = Array("0123456789.;=,\"-:*?aqwrtcAZ ()\\/eEsmhnu\u{00B5}\t")
        for _ in 0..<20000 {
            var h = [(String, String)]()
            for _ in 0...Int.random(in: 0..<4, using: &rnd) {
                let len = Int.random(in: 0..<40, using: &rnd)
                let v = String((0..<len).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rnd)] })
                h.append((names[Int.random(in: 0..<names.count, using: &rnd)], v))
            }
            let info = RateLimitInfo.parse(h, now: NOW)
            _ = info.waitFor()
            _ = info.waitForRetry()
        }
        for v in [
            String(repeating: "9", count: 5000), "1" + String(repeating: "0", count: 400) + "h",
            "\"a\";a=999999999999999", "\"a\";w=9223372036",
            "9223372036854775808ns9223372036854775808ns", "9223372036854775808ns1ns",
        ] {
            for n in names { _ = RateLimitInfo.parse([(n, v)], now: NOW).waitForRetry() }
        }
    }
}
