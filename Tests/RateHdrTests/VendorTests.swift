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

    // GitLab: https://docs.gitlab.com/administration/settings/user_and_ip_rate_limits/ and
    // lib/gitlab/rack_attack/request_throttle_data.rb.
    private func gitlab(_ name: String, _ max: Int64?, _ remaining: Int64?, _ used: Int64?, _ reset: Date?) -> Limit {
        Limit(name: name, kind: .requests, scheme: .ietfLegacy, max: max, remaining: remaining, used: used, reset: reset)
    }

    // NOW is 2026-12-22T02:15:00Z.
    private let at30s = "Tue, 22 Dec 2026 02:15:30 GMT"
    private let at60s = "Tue, 22 Dec 2026 02:16:00 GMT"

    func testGitLab() {
        let info = parse(
            "RateLimit-Name", "throttle_authenticated_api",
            "RateLimit-Limit", "2000",
            "RateLimit-Observed", "67",
            "RateLimit-Remaining", "1933",
            "RateLimit-Reset", unixS(.seconds(30))
        )
        XCTAssertEqual(info.source, [.ietfLegacy])
        XCTAssertEqual(info.limits, [gitlab("throttle_authenticated_api", 2000, 1933, 67, after(.seconds(30)))])
    }

    func testGitLabRoundedLimit() {
        // Self-managed defaults: 7200 per 3600s, sent as RateLimit-Limit 120.
        var info = parse(
            "RateLimit-Name", "throttle_authenticated_api",
            "RateLimit-Limit", "120",
            "RateLimit-Observed", "50",
            "RateLimit-Remaining", "7150",
            "RateLimit-Reset", unixS(.seconds(1200))
        )
        XCTAssertEqual(info.limits, [gitlab("throttle_authenticated_api", 7200, 7150, 50, after(.seconds(1200)))])
        // A period under a minute rounds the other way: 10 per 30s is sent as 20.
        info = parse("RateLimit-Limit", "20", "RateLimit-Observed", "4", "RateLimit-Remaining", "6")
        XCTAssertEqual(info.limits, [gitlab("default", 10, 6, 4, nil)])
    }

    func testGitLabThrottledKeepsSentLimit() {
        let reset = after(.seconds(30))
        let info = parse(
            "Retry-After", "30",
            "RateLimit-Name", "throttle_unauthenticated_api",
            "RateLimit-Limit", "60",
            "RateLimit-Observed", "67",
            "RateLimit-Remaining", "0",
            "RateLimit-Reset", unixS(.seconds(30)),
            "RateLimit-ResetTime", at30s
        )
        XCTAssertEqual(info.source, [.retryAfter, .ietfLegacy])
        XCTAssertEqual(info.limits, [gitlab("throttle_unauthenticated_api", 60, 0, 67, reset)])
        XCTAssertEqual(info.waitFor(), .seconds(30))
    }

    func testGitLabResetTimeFallback() {
        let reset = after(.seconds(60))
        let info = parse("RateLimit-Limit", "60", "RateLimit-Remaining", "0", "RateLimit-ResetTime", at60s)
        XCTAssertEqual(info.limits, [gitlab("default", 60, 0, nil, reset)])
        // HTTPURLResponse joins repeated lines with ", ", which a date already contains.
        let joined = RateLimitInfo.parse(
            ["RateLimit-Limit": "60", "RateLimit-Remaining": "0", "RateLimit-ResetTime": at60s + ", " + at60s],
            now: NOW
        )
        XCTAssertEqual(joined.limits, [gitlab("default", 60, 0, nil, reset)])
    }

    func testLegacyNameValidated() {
        for n in ["has space", "semi;colon", String(repeating: "a", count: 65), "caf\u{e9}"] {
            let info = parse("RateLimit-Name", n, "RateLimit-Limit", "10", "RateLimit-Remaining", "5")
            XCTAssertEqual(info.limits, [lim("default", .requests, .ietfLegacy, 10, 5, nil)], n)
        }
        XCTAssertEqual(parse("RateLimit-Name", "x").limits, [])
    }

    func testLegacyWithoutObservedUnchanged() {
        let info = parse("RateLimit-Limit", "100, 100;w=60", "RateLimit-Remaining", "150")
        XCTAssertEqual(info.limits, [lim("default", .requests, .ietfLegacy, 100, 150, nil, .seconds(60))])
    }

    func testGitLabEdgeCases() {
        // The w parameter described the rounded figure, so it goes when max changes.
        var info = parse("RateLimit-Limit", "120, 120;w=60", "RateLimit-Observed", "50", "RateLimit-Remaining", "7150")
        XCTAssertEqual(info.limits, [gitlab("default", 7200, 7150, 50, nil)])
        // When the sum matches the sent limit, the window stays.
        info = parse("RateLimit-Limit", "100, 100;w=60", "RateLimit-Observed", "40", "RateLimit-Remaining", "60")
        XCTAssertEqual(
            info.limits,
            [Limit(name: "default", kind: .requests, scheme: .ietfLegacy, max: 100, remaining: 60, used: 40, reset: nil, window: .seconds(60))]
        )
        // A sum that would overflow keeps the sent limit.
        info = parse("RateLimit-Limit", "120", "RateLimit-Observed", "1", "RateLimit-Remaining", "9223372036854775807")
        XCTAssertEqual(info.limits, [gitlab("default", 120, Int64.max, 1, nil)])
        // A bad Observed is ignored.
        info = parse("RateLimit-Limit", "120", "RateLimit-Observed", "lots", "RateLimit-Remaining", "7150")
        XCTAssertEqual(info.limits, [gitlab("default", 120, 7150, nil, nil)])
        // Observed without Remaining is reported but can't fix max.
        info = parse("RateLimit-Limit", "120", "RateLimit-Observed", "50")
        XCTAssertEqual(info.limits, [gitlab("default", 120, nil, 50, nil)])
        // Repeated names, as separate lines or joined by a proxy, use the first value.
        info = parse(
            "RateLimit-Name", "throttle_authenticated_api",
            "RateLimit-Name", "throttle_authenticated_api",
            "RateLimit-Limit", "10",
            "RateLimit-Remaining", "5"
        )
        XCTAssertEqual(info.limits, [gitlab("throttle_authenticated_api", 10, 5, nil, nil)])
        info = parse("RateLimit-Name", "a, a", "RateLimit-Limit", "10", "RateLimit-Remaining", "5")
        XCTAssertEqual(info.limits, [gitlab("a", 10, 5, nil, nil)])
    }

    func testDiscord() {
        // https://docs.discord.com/developers/topics/rate-limits
        let info = parse(
            "X-RateLimit-Limit", "5",
            "X-RateLimit-Remaining", "0",
            "X-RateLimit-Reset", unixS(.seconds(3600)), // a skewed clock would show this
            "X-RateLimit-Reset-After", "1.250",
            "X-RateLimit-Bucket", "abcd1234"
        )
        XCTAssertEqual(info.source, [.xRateLimit])
        XCTAssertEqual(info.limits, [
            Limit(name: "abcd1234", kind: .requests, scheme: .xRateLimit, max: 5, remaining: 0, reset: after(.milliseconds(1250))),
        ])
        XCTAssertEqual(info.waitFor(), .milliseconds(1250))

        let g = parse("Retry-After", "65", "X-RateLimit-Global", "true", "X-RateLimit-Scope", "global")
        XCTAssertEqual(g.source, [.retryAfter])
        XCTAssertEqual(g.limits, [])
        XCTAssertEqual(g.waitFor(), .seconds(65))
        XCTAssertTrue(g.global)
        XCTAssertEqual(g.scope, "global")
        XCTAssertFalse(info.global)
        XCTAssertNil(info.scope)

        // Per-route and shared 429s keep the route headers and are not global.
        let u = parse(
            "Retry-After", "2", "X-RateLimit-Limit", "10", "X-RateLimit-Remaining", "0",
            "X-RateLimit-Bucket", "abcd", "X-RateLimit-Scope", "User"
        )
        XCTAssertFalse(u.global)
        XCTAssertEqual(u.scope, "user")
        XCTAssertEqual(u.limits.map(\.name), ["abcd"])
        let shared = RateLimitInfo.parse(["X-RateLimit-Scope": "shared, shared"], now: NOW)
        XCTAssertFalse(shared.global)
        XCTAssertEqual(shared.scope, "shared")
        XCTAssertEqual(shared.source, [])
        XCTAssertEqual(parse("X-RateLimit-Global", "True").global, true)
        XCTAssertNil(parse("X-RateLimit-Global", "True").scope)
        XCTAssertEqual(parse("X-RateLimit-Scope", "global").global, true)
        XCTAssertEqual(parse("X-RateLimit-Global", "false", "X-RateLimit-Scope", "user").global, false)
        XCTAssertEqual(parse("X-RateLimit-Global", "1").global, false)
        XCTAssertNil(parse("X-RateLimit-Scope", "a b").scope)
        XCTAssertNil(parse("X-RateLimit-Scope", "\u{212A}ey").scope)
        XCTAssertTrue(g.description.contains("global: true, scope: global"), g.description)

        XCTAssertEqual(parse("X-RateLimit-Remaining", "1", "X-RateLimit-Resource", "core", "X-RateLimit-Bucket", "abcd").limits.first?.name, "core")
        XCTAssertEqual(parse("X-RateLimit-Remaining", "1", "X-RateLimit-Bucket", "a b").limits.first?.name, "default")
    }

    func testReddit() {
        // https://support.reddithelp.com/hc/en-us/articles/16160319875092-Reddit-Data-API-Wiki
        XCTAssertEqual(parse("X-Ratelimit-Used", "2", "X-Ratelimit-Remaining", "98.0", "X-Ratelimit-Reset", "388").limits, [
            Limit(name: "default", kind: .requests, scheme: .xRateLimit, max: 100, remaining: 98, used: 2, reset: after(.seconds(388))),
        ])
        XCTAssertEqual(parse("X-RateLimit-Limit", "60", "X-RateLimit-Remaining", "10", "X-RateLimit-Used", "49").limits, [
            Limit(name: "default", kind: .requests, scheme: .xRateLimit, max: 60, remaining: 10, used: 49),
        ])
        XCTAssertEqual(parse("X-RateLimit-Used", "3").limits, [
            Limit(name: "default", kind: .requests, scheme: .xRateLimit, used: 3),
        ])
        XCTAssertNil(parse("X-RateLimit-Used", "1", "X-RateLimit-Remaining", String(Int64.max)).limits.first?.max)
    }

    func testZendesk() {
        // https://developer.zendesk.com/documentation/api-basics/best-practices/best-practices-for-avoiding-rate-limiting
        let info = parse(
            "X-Rate-Limit", "700",
            "Ratelimit-Limit", "700",
            "X-Rate-Limit-Remaining", "699",
            "Ratelimit-Remaining", "699",
            "Ratelimit-Reset", "41",
            "Zendesk-Ratelimit-Tickets-Index", "total=100; remaining=99; resets=41"
        )
        XCTAssertEqual(info.source, [.ietfLegacy, .xRateLimitDashed, .zendesk])
        XCTAssertEqual(info.limits, [
            Limit(name: "default", kind: .requests, scheme: .ietfLegacy, max: 700, remaining: 699, reset: after(.seconds(41))),
            Limit(name: "default", kind: .requests, scheme: .xRateLimitDashed, max: 700, remaining: 699),
            Limit(name: "tickets-index", kind: .requests, scheme: .zendesk, max: 100, remaining: 99, reset: after(.seconds(41))),
        ])

        let more = parse(
            "zendesk-ratelimit-tickets-update", " Total = 100 ;REMAINING=0;resets=7 ",
            "zendesk-ratelimit-tickets-index-deep-pagination", "total=30; remaining=29; resets=60, total=30; remaining=28; resets=60",
            "zendesk-ratelimit-search-index", "garbage",
            "zendesk-ratelimit-", "total=1"
        )
        XCTAssertEqual(more.limits, [
            Limit(name: "tickets-index-deep-pagination", kind: .requests, scheme: .zendesk, max: 30, remaining: 29, reset: after(.seconds(60))),
            Limit(name: "tickets-update", kind: .requests, scheme: .zendesk, max: 100, remaining: 0, reset: after(.seconds(7))),
        ])
        XCTAssertEqual(more.waitFor(), .seconds(7))

        XCTAssertEqual(parse("X-Rate-Limit", "700", "X-Rate-Limit-Limit", "900").limits, [
            Limit(name: "default", kind: .requests, scheme: .xRateLimitDashed, max: 900),
        ])
    }

    func testMapbox() {
        // https://docs.mapbox.com/api/
        XCTAssertEqual(parse("X-Rate-Limit-Interval", "60", "X-Rate-Limit-Limit", "100000", "X-Rate-Limit-Reset", unixS(.seconds(30))).limits, [
            Limit(name: "default", kind: .requests, scheme: .xRateLimitDashed, max: 100_000, reset: after(.seconds(30)), window: .seconds(60)),
        ])
        XCTAssertEqual(parse("X-Rate-Limit-Interval", "60").limits, [])
        XCTAssertEqual(parse("X-Rate-Limit-Interval", "-5", "X-Rate-Limit-Limit", "10").limits, [
            Limit(name: "default", kind: .requests, scheme: .xRateLimitDashed, max: 10),
        ])
    }

    func testV040Edges() {
        XCTAssertEqual(parse("X-RateLimit-Remaining", "1", "X-RateLimit-Bucket", "abcd, abcd").limits.first?.name, "abcd")
        XCTAssertEqual(parse("X-RateLimit-Remaining", "1", "X-RateLimit-Bucket", "abcd", "X-RateLimit-Bucket", "abcd").limits.first?.name, "abcd")
        XCTAssertEqual(parse("X-RateLimit-Remaining", "1", "X-RateLimit-Bucket", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa").limits.first?.name, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        XCTAssertEqual(parse("X-RateLimit-Remaining", "1", "X-RateLimit-Bucket", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa").limits.first?.name, "default")
        XCTAssertEqual(parse("X-RateLimit-Limit", "abc", "X-RateLimit-Used", "1", "X-RateLimit-Remaining", "9").limits.first?.max, 10)
        XCTAssertNil(parse("X-RateLimit-Used", "-1", "X-RateLimit-Remaining", "9").limits.first?.max)
        XCTAssertEqual(parse("X-Rate-Limit", "700").limits, [
            Limit(name: "default", kind: .requests, scheme: .xRateLimitDashed, max: 700),
        ])
        XCTAssertNil(parse("X-Rate-Limit-Interval", "9223372037", "X-Rate-Limit-Limit", "10").limits.first?.window)
        let day = parse("X-Rate-Limit-Interval", "60", "x-app-limit-24hour-limit", "10").limits
        XCTAssertEqual(day.count, 1)
        XCTAssertEqual(day.first?.name, "app-24hour")
        XCTAssertEqual(day.first?.window, .seconds(86400))
        XCTAssertEqual(parse(
            "zendesk-ratelimit-deleted-tickets-destroy_many", "remaining=-1; resets=soon; total=",
            "zendesk-ratelimit-tickets-update", "resets=7",
            "zendesk-ratelimit-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "total=1"
        ).limits, [
            Limit(name: "tickets-update", kind: .requests, scheme: .zendesk, reset: after(.seconds(7))),
        ])
    }
}
