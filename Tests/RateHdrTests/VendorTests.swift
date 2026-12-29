import XCTest

@testable import RateHdr

#if canImport(FoundationEssentials)
    import FoundationEssentials
#endif

private func unixS(_ d: Duration) -> String { String(Int64(after(d).timeIntervalSince1970)) }
private func unixMs(_ d: Duration) -> String { String(Int64(after(d).timeIntervalSince1970 * 1000)) }

final class VendorTests: XCTestCase {
    func testLinear() {
        // Header names from https://linear.app/developers/rate-limiting; resets are Unix milliseconds.
        let info = parse(
            "X-RateLimit-Requests-Limit", "2500",
            "X-RateLimit-Requests-Remaining", "2499",
            "X-RateLimit-Requests-Reset", unixMs(.seconds(3600)),
            "X-Complexity", "66",
            "X-RateLimit-Complexity-Limit", "3000000",
            "X-RateLimit-Complexity-Remaining", "2999934",
            "X-RateLimit-Complexity-Reset", unixMs(.seconds(3600))
        )
        XCTAssertEqual(info.source, [.xRateLimitNamed])
        XCTAssertEqual(info.limits, [
            lim("complexity", Kind("complexity"), .xRateLimitNamed, 3_000_000, 2_999_934, after(.seconds(3600))),
            lim("requests", .requests, .xRateLimitNamed, 2500, 2499, after(.seconds(3600))),
        ])
    }

    func testLinearEndpointLimit() {
        let info = parse(
            "Retry-After", "30",
            "X-RateLimit-Requests-Limit", "2500",
            "X-RateLimit-Requests-Remaining", "2400",
            "X-RateLimit-Requests-Reset", unixMs(.seconds(3600)),
            "X-RateLimit-Endpoint-Requests-Limit", "10",
            "X-RateLimit-Endpoint-Requests-Remaining", "0",
            "X-RateLimit-Endpoint-Requests-Reset", unixMs(.seconds(30)),
            "X-RateLimit-Endpoint-Name", "issueCreate"
        )
        XCTAssertEqual(info.source, [.retryAfter, .xRateLimitNamed])
        XCTAssertEqual(info.limits, [
            lim("endpoint-requests", .requests, .xRateLimitNamed, 10, 0, after(.seconds(30))),
            lim("requests", .requests, .xRateLimitNamed, 2500, 2400, after(.seconds(3600))),
        ])
        XCTAssertEqual(info.waitFor(), .seconds(30))
    }

    func testNamedLeavesOtherFormsAlone() {
        // OpenAI, Mistral, Cerebras, GitHub, Discord and Fireworks keys all start with x-ratelimit-
        // and none of them may show up as a name-first bucket.
        let base = [
            "x-ratelimit-limit-requests", "60",
            "x-ratelimit-remaining-requests", "59",
            "x-ratelimit-reset-requests", "1s",
            "x-ratelimit-reset-requests-day", "1h",
            "x-ratelimit-limit-ocr-pages-minute", "100",
            "x-ratelimit-remaining-ocr-pages-minute", "90",
            "x-ratelimit-limit", "5000",
            "x-ratelimit-remaining", "4999",
            "x-ratelimit-used", "1",
            "x-ratelimit-reset-after", "12",
            "x-ratelimit-resource", "core",
        ]
        let extra = [
            "x-ratelimit-bucket", "abc",
            "x-ratelimit-global", "true",
            "x-ratelimit-scope", "user",
            "x-ratelimit-over-limit", "1",
            "x-ratelimit-", "1",
            "x-ratelimit--limit", "1",
        ]
        func pairs(_ kv: [String]) -> [(String, String)] {
            stride(from: 0, to: kv.count, by: 2).map { (kv[$0], kv[$0 + 1]) }
        }
        let want = RateLimitInfo.parse(pairs(base), now: NOW)
        let got = RateLimitInfo.parse(pairs(base + extra), now: NOW)
        XCTAssertEqual(got.source, [.openAI, .xRateLimit])
        XCTAssertEqual(got.limits, want.limits)
        XCTAssertEqual(
            got.limits.map { "\($0.scheme):\($0.name)" },
            ["openai:ocr-pages-minute", "openai:requests", "openai:requests-day", "x-ratelimit:core"]
        )
        for v in ["yes", "1"] {
            XCTAssertEqual(parse("X-Ratelimit-Over-Limit", v).limits, [], v)
        }
    }

    func testX() {
        // X API: per-endpoint window plus the 24-hour app and user limits on posting endpoints.
        // Resets are Unix seconds.
        let info = parse(
            "x-rate-limit-limit", "100",
            "x-rate-limit-remaining", "99",
            "x-rate-limit-reset", unixS(minutes(15)),
            "x-app-limit-24hour-limit", "10000",
            "x-app-limit-24hour-remaining", "9998",
            "x-app-limit-24hour-reset", unixS(.seconds(20 * 3600)),
            "x-user-limit-24hour-limit", "100",
            "x-user-limit-24hour-remaining", "0",
            "x-user-limit-24hour-reset", unixS(.seconds(5 * 3600))
        )
        XCTAssertEqual(info.source, [.xRateLimitDashed])
        XCTAssertEqual(info.limits, [
            lim("app-24hour", .requests, .xRateLimitDashed, 10000, 9998, after(.seconds(20 * 3600)), .seconds(86400)),
            lim("default", .requests, .xRateLimitDashed, 100, 99, after(minutes(15))),
            lim("user-24hour", .requests, .xRateLimitDashed, 100, 0, after(.seconds(5 * 3600)), .seconds(86400)),
        ])
        // The endpoint window has room, but the daily user cap is spent.
        XCTAssertEqual(info.waitFor(), .seconds(5 * 3600))
    }

    func testXOnlyResetOrGarbage() {
        let info = parse("X-Rate-Limit-Reset", unixS(.seconds(60)))
        XCTAssertEqual(info.source, [.xRateLimitDashed])
        XCTAssertEqual(info.limits, [lim("default", .requests, .xRateLimitDashed, nil, nil, after(.seconds(60)))])
        let bad = parse("X-Rate-Limit-Limit", "lots", "x-app-limit-24hour-reset", "soon")
        XCTAssertTrue(bad.isEmpty)
        XCTAssertEqual(bad.limits, [])
    }

    func testHubSpot() {
        // Header names from https://developers.hubspot.com/docs/developer-tooling/platform/usage-guidelines
        // The -Secondly pair is deprecated and skipped.
        let info = parse(
            "X-HubSpot-RateLimit-Daily", "1000000",
            "X-HubSpot-RateLimit-Daily-Remaining", "999999",
            "X-HubSpot-RateLimit-Interval-Milliseconds", "10000",
            "X-HubSpot-RateLimit-Max", "190",
            "X-HubSpot-RateLimit-Remaining", "189",
            "X-HubSpot-RateLimit-Secondly", "19",
            "X-HubSpot-RateLimit-Secondly-Remaining", "18"
        )
        XCTAssertEqual(info.source, [.hubSpot])
        XCTAssertEqual(info.limits, [
            lim("daily", .requests, .hubSpot, 1_000_000, 999_999, nil, .seconds(86400)),
            lim("interval", .requests, .hubSpot, 190, 189, nil, .seconds(10)),
        ])
        XCTAssertNil(info.waitFor(), "no reset times, so no basis for a wait")
    }

    func testHubSpotOAuthAndBadInterval() {
        // OAuth responses carry no daily pair.
        let info = parse(
            "X-HubSpot-RateLimit-Max", "110",
            "X-HubSpot-RateLimit-Remaining", "0",
            "X-HubSpot-RateLimit-Interval-Milliseconds", "-5"
        )
        XCTAssertEqual(info.limits, [lim("interval", .requests, .hubSpot, 110, 0, nil)])
        let huge = parse("X-HubSpot-RateLimit-Max", "1", "X-HubSpot-RateLimit-Interval-Milliseconds", "9223372036854775807")
        XCTAssertEqual(huge.limits.map(\.window), [nil])
        XCTAssertTrue(parse("X-HubSpot-RateLimit-Max", "x", "X-HubSpot-RateLimit-Daily", "").isEmpty)
    }

    func testShopify() {
        // https://shopify.dev/docs/api/admin-rest/usage/rate-limits
        func shop(_ used: Int64, _ max: Int64, _ remaining: Int64) -> Limit {
            Limit(name: "default", kind: .requests, scheme: .shopify, max: max, remaining: remaining, used: used)
        }
        let info = parse("X-Shopify-Shop-Api-Call-Limit", "32/40")
        XCTAssertEqual(info.source, [.shopify])
        XCTAssertEqual(info.limits, [shop(32, 40, 8)])

        let full = parse("X-Shopify-Shop-Api-Call-Limit", " 40 / 40 ", "Retry-After", "2.0")
        XCTAssertEqual(full.source, [.retryAfter, .shopify])
        XCTAssertEqual(full.limits, [shop(40, 40, 0)])
        XCTAssertEqual(full.waitFor(), .seconds(2))

        XCTAssertEqual(parse("X-Shopify-Shop-Api-Call-Limit", "41/40").limits, [shop(41, 40, 0)])

        for v in ["40", "a/40", "32/", "/40", "-1/40", "32/40/2", "40/0"] {
            XCTAssertEqual(parse("X-Shopify-Shop-Api-Call-Limit", v).limits, [], v)
        }
    }

    func testJoinedValuesInNewFamilies() {
        // HTTPURLResponse joins repeated lines with ", ".
        let info = RateLimitInfo.parse(
            [
                "X-Shopify-Shop-Api-Call-Limit": "32/40, 32/40",
                "x-rate-limit-remaining": "5, 5",
                "x-user-limit-24hour-remaining": "0, 0",
                "X-HubSpot-RateLimit-Remaining": "3, 3",
                "X-RateLimit-Requests-Remaining": "7, 7",
            ],
            now: NOW
        )
        XCTAssertEqual(info.limits.map(\.remaining), [7, 5, 0, 3, 8])
    }

    func testNewSchemeLabels() {
        XCTAssertEqual(
            [Scheme.xRateLimit, .xRateLimitNamed, .xRateLimitDashed, .hubSpot, .shopify].map(\.label),
            ["x-ratelimit", "x-ratelimit-named", "x-rate-limit", "hubspot", "shopify"]
        )
    }

    func testMixedSortOrder() {
        // One response with several families: limits come out by scheme, then name.
        let info = parse(
            "X-Shopify-Shop-Api-Call-Limit", "1/40",
            "x-rate-limit-remaining", "5",
            "X-RateLimit-Requests-Remaining", "7",
            "x-ratelimit-remaining", "9",
            "X-HubSpot-RateLimit-Remaining", "3"
        )
        XCTAssertEqual(info.limits.map(\.scheme), [.xRateLimit, .xRateLimitNamed, .xRateLimitDashed, .hubSpot, .shopify])
        XCTAssertTrue(info.description.contains("source: x-ratelimit|x-ratelimit-named|x-rate-limit|hubspot|shopify"))
    }
}
