#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

let maxWindowSeconds = Int64.max / 1_000_000_000

enum Parser {
    static func parse(_ headers: some Sequence<(String, String)>, now: Date) -> RateLimitInfo {
        // Lower-cased name -> first non-empty value, in first-seen order, plus every value of the
        // structured fields, which may span several lines.
        var vals = [String: Substring]()
        var order = [String]()
        var rl = [String]()
        var rlp = [String]()
        for (name, value) in headers {
            let k = name.lowercased()
            switch k {
            case "ratelimit": rl.append(value)
            case "ratelimit-policy": rlp.append(value)
            default:
                guard vals[k] == nil else { continue }
                // A client or proxy may have joined repeated lines with ", ".
                for piece in splitJoined(k, value) {
                    let v = trimmed(piece)
                    if !v.isEmpty {
                        vals[k] = v
                        order.append(k)
                        break
                    }
                }
            }
        }
        let ordered = order.map { ($0, vals[$0]!) }

        var source = Set<Scheme>()
        let retryAfter = parseRetryAfter(vals, now: now)
        if retryAfter != nil { source.insert(.retryAfter) }

        var limits = [Limit]()
        limits += parseIETF(rl, rlp, now: now)
        limits += parseIETFLegacy(vals, now: now)
        limits += parseSuffixed(ordered, now: now)
        limits += parseAnthropic(ordered, now: now)
        limits += parseXRateLimit(vals, now: now)
        limits += parseNamed(ordered, now: now)
        limits += parseDashed(vals, now: now)
        limits += parseHubSpot(vals)
        limits += parseShopify(vals)
        limits += parseZendesk(ordered, now: now)
        for l in limits { source.insert(l.scheme) }
        limits.sort { a, b in
            a.scheme != b.scheme ? a.scheme < b.scheme : a.name.utf16.lexicographicallyPrecedes(b.name.utf16)
        }
        // Discord's X-RateLimit-Global and X-RateLimit-Scope, sent only on a 429. They add no limit
        // and no source. https://docs.discord.com/developers/topics/rate-limits
        let scope = vals["x-ratelimit-scope"].flatMap { isLimitName($0) ? $0.lowercased() : nil }
        let global = vals["x-ratelimit-global"]?.lowercased() == "true" || scope == "global"
        return RateLimitInfo(
            at: now, source: source, limits: limits, retryAfter: retryAfter, global: global, scope: scope
        )
    }

    // Retry-After (RFC 9110 section 10.2.3) and retry-after-ms. retry-after-ms wins when both are
    // present because it is more precise; the OpenAI SDKs do the same.
    private static func parseRetryAfter(_ vals: [String: Substring], now: Date) -> Duration? {
        if let v = vals["retry-after-ms"], let f = parsePlainDouble(v) { return clampNanos(f * 1e6) }
        guard let v = vals["retry-after"] else { return nil }
        if let d = parseSeconds(v) { return d }
        return HTTPDate.parse(v, now: now).map { durationBetween(now, $0) }
    }

    private static func parseIETF(_ rl: [String], _ rlp: [String], now: Date) -> [Limit] {
        if rl.isEmpty && rlp.isEmpty { return [] }
        var byName = [String: Limit]()
        var order = [String]()
        func get(_ id: String) -> Limit {
            byName[id.lowercased()] ?? Limit(name: id, kind: .requests, scheme: .ietf)
        }
        func put(_ l: Limit) {
            let k = l.name.lowercased()
            if byName[k] == nil { order.append(k) }
            byName[k] = l
        }

        for item in StructuredFields.parseList(rlp.joined(separator: ", ")) ?? [] {
            guard let q = item.intParam("q"), !item.value.isEmpty else { continue } // q is required
            var l = get(item.value)
            l.max = q
            // qu is a String in draft 12, but a Token is accepted on purpose: some servers send
            // qu=requests unquoted.
            if let qu = item.strParam("qu"), !qu.isEmpty { l.kind = kindOf(qu) }
            if let w = item.intParam("w"), w >= 1, w < maxWindowSeconds { l.window = .seconds(w) }
            put(l)
        }
        for item in StructuredFields.parseList(rl.joined(separator: ", ")) ?? [] {
            guard let a = item.intParam("a") ?? item.intParam("r"), !item.value.isEmpty else { continue }
            var l = get(item.value)
            l.remaining = a
            if let w = item.intParam("w") ?? item.intParam("t"), w < maxWindowSeconds {
                l.reset = now.addingTimeInterval(Double(w))
            }
            put(l)
        }
        return order.map { byName[$0]! }
    }

    // RateLimit-Limit, RateLimit-Remaining and RateLimit-Reset from drafts 00 to 06. Reset is
    // delta-seconds by spec, but the size heuristic applies because some servers send a timestamp.
    //
    // GitLab adds RateLimit-Name (the throttle), RateLimit-Observed (requests counted in the
    // window) and, on a 429, RateLimit-ResetTime (an HTTP-date). It also rounds RateLimit-Limit to
    // a per-minute figure while Remaining is counted against the real limit, so with a one-hour
    // window the trio can say 120 max and 7150 remaining. When Observed is sent and something
    // remains, max is taken from remaining + observed, which is the real limit.
    // https://docs.gitlab.com/administration/settings/user_and_ip_rate_limits/
    private static func parseIETFLegacy(_ vals: [String: Substring], now: Date) -> [Limit] {
        let lim = vals["ratelimit-limit"]
        let rem = vals["ratelimit-remaining"]
        let rst = vals["ratelimit-reset"]
        if lim == nil && rem == nil && rst == nil { return [] }
        let name = vals["ratelimit-name"].map(trimmed).flatMap { isLimitName($0) ? String($0) : nil }
        var l = Limit(name: name ?? "default", kind: .requests, scheme: .ietfLegacy)
        if let lim { (l.max, l.window) = parseLegacyLimit(lim) }
        if let rem { l.remaining = parseCount(firstToken(rem)) }
        if let obs = vals["ratelimit-observed"] { l.used = parseCount(firstToken(obs)) }
        if let r = l.remaining, r > 0, let u = l.used {
            let (total, overflow) = r.addingReportingOverflow(u)
            if !overflow && total != l.max {
                l.max = total
                l.window = nil  // the w parameter, if any, described the rounded figure
            }
        }
        if let rst { l.reset = parseReset(firstToken(rst), now: now) ?? HTTPDate.parse(rst, now: now) }
        if l.reset == nil, let rt = vals["ratelimit-resettime"] { l.reset = HTTPDate.parse(rt, now: now) }
        return l.max == nil && l.remaining == nil && l.used == nil && l.reset == nil ? [] : [l]
    }

    // A short header token (letters, digits, "_", "-", ".") is accepted as a limit name, so odd
    // values never end up in logs or metrics labels.
    static func isLimitName(_ v: Substring) -> Bool {
        !v.isEmpty && v.utf8.count <= 64
            && v.utf8.allSatisfy { c in
                (c >= 0x61 && c <= 0x7A) || (c >= 0x41 && c <= 0x5A) || (c >= 0x30 && c <= 0x39)
                    || c == 0x5F || c == 0x2D || c == 0x2E
            }
    }

    private static func firstToken(_ v: Substring) -> Substring {
        let end = v.firstIndex { $0 == "," || $0 == ";" } ?? v.endIndex
        return trimmed(v[..<end])
    }

    private static func parseLegacyLimit(_ v: Substring) -> (Int64?, Duration?) {
        guard let n = parseCount(firstToken(v)) else { return (nil, nil) }
        for item in v.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = item.split(separator: ";", omittingEmptySubsequences: false)
            guard parseCount(parts[0]) == n else { continue }
            for p in parts.dropFirst() {
                guard let eq = p.firstIndex(of: "="), trimmed(p[..<eq]) == "w" else { continue }
                if let s = parseCount(p[p.index(after: eq)...]), s > 0, s < maxWindowSeconds {
                    return (n, .seconds(s))
                }
            }
        }
        return (n, nil)
    }

    static let fields: Set<Substring> = ["limit", "remaining", "reset"]

    struct Triple {
        var limit: Substring?
        var remaining: Substring?
        var reset: Substring?

        mutating func set(_ field: Substring, _ v: Substring) {
            switch field {
            case "limit": limit = v
            case "remaining": remaining = v
            default: reset = v
            }
        }
    }

    // x-ratelimit-{limit,remaining,reset}-{name}: OpenAI, Azure OpenAI, Groq, Mistral.
    private static func parseSuffixed(_ vals: [(String, Substring)], now: Date) -> [Limit] {
        var groups = [String: Triple]()
        var order = [String]()
        for (k, v) in vals {
            guard k.hasPrefix("x-ratelimit-") else { continue }
            let rest = k.dropFirst("x-ratelimit-".count)
            guard let dash = rest.firstIndex(of: "-") else { continue }
            let field = rest[..<dash]
            let name = String(rest[rest.index(after: dash)...])
            guard !name.isEmpty, fields.contains(field) else { continue }
            if field == "reset" && name == "after" { continue } // x-ratelimit-reset-after, see parseXRateLimit
            if groups[name] == nil { order.append(name) }
            groups[name, default: Triple()].set(field, v)
        }
        return buildLimits(order.map { ($0, groups[$0]!) }, scheme: .openAI, now: now)
    }

    // anthropic-ratelimit-{name}-{limit,remaining,reset} and the anthropic-priority-* and
    // anthropic-fast-* families. The anthropic-ratelimit-unified-* headers are skipped: they are not
    // part of the documented API.
    private static func parseAnthropic(_ vals: [(String, Substring)], now: Date) -> [Limit] {
        var groups = [String: Triple]()
        var order = [String]()
        for (k, v) in vals {
            guard k.hasPrefix("anthropic-") else { continue }
            let rest = k.dropFirst("anthropic-".count)
            guard let dash = rest.lastIndex(of: "-"), dash > rest.startIndex else { continue }
            let field = rest[rest.index(after: dash)...]
            guard fields.contains(field) else { continue }
            var name = rest[..<dash]
            if name.hasPrefix("ratelimit-") { name = name.dropFirst("ratelimit-".count) }
            guard !name.isEmpty, name != "ratelimit", !name.hasPrefix("unified") else { continue }
            let key = String(name)
            if groups[key] == nil { order.append(key) }
            groups[key, default: Triple()].set(field, v)
        }
        return buildLimits(order.map { ($0, groups[$0]!) }, scheme: .anthropic, now: now)
    }

    // The unsuffixed x-ratelimit-* family. GitHub sends reset as Unix seconds, OpenRouter as Unix
    // milliseconds; the size heuristic in parseReset tells them apart. x-ratelimit-reset-after, if
    // sent, is seconds from now and wins over x-ratelimit-reset.
    //
    // The name is x-ratelimit-resource (GitHub), else x-ratelimit-bucket (Discord's id for routes
    // that share a limit), else "default". When no limit is sent but used and remaining are
    // (Reddit), max is their sum.
    //
    // https://docs.discord.com/developers/topics/rate-limits
    // https://support.reddithelp.com/hc/en-us/articles/16160319875092-Reddit-Data-API-Wiki
    private static func parseXRateLimit(_ vals: [String: Substring], now: Date) -> [Limit] {
        let lim = vals["x-ratelimit-limit"]
        let rem = vals["x-ratelimit-remaining"]
        let rst = vals["x-ratelimit-reset"]
        let after = vals["x-ratelimit-reset-after"]
        let used = vals["x-ratelimit-used"]
        if lim == nil && rem == nil && rst == nil && after == nil && used == nil { return [] }
        var reset = after.flatMap(parseSeconds).map { now.addingTimeInterval(seconds($0)) }
        if reset == nil, let rst { reset = parseReset(rst, now: now) }
        let bucket = vals["x-ratelimit-bucket"].map(trimmed).flatMap { isLimitName($0) ? String($0) : nil }
        var l = Limit(
            name: vals["x-ratelimit-resource"].map(String.init) ?? bucket ?? "default",
            kind: .requests,
            scheme: .xRateLimit,
            max: lim.flatMap(parseCount),
            remaining: rem.flatMap(parseCount),
            used: used.flatMap(parseCount),
            reset: reset
        )
        if l.max == nil, let u = l.used, let r = l.remaining {
            let (sum, overflow) = u.addingReportingOverflow(r)
            if !overflow { l.max = sum }
        }
        return l.max == nil && l.remaining == nil && l.used == nil && l.reset == nil ? [] : [l]
    }

    static func buildLimits(_ groups: [(String, Triple)], scheme: Scheme, now: Date) -> [Limit] {
        groups.compactMap { name, g in
            let l = Limit(
                name: name,
                kind: kindOf(name),
                scheme: scheme,
                max: g.limit.flatMap(parseCount),
                remaining: g.remaining.flatMap(parseCount),
                reset: g.reset.flatMap { parseReset($0, now: now) },
                window: windowOf(name)
            )
            return l.max == nil && l.remaining == nil && l.reset == nil ? nil : l
        }
    }
}

private let windowSuffixes: [(String, Duration)] = [
    ("-second", .seconds(1)),
    ("-minute", .seconds(60)),
    ("-hour", .seconds(3600)),
    ("-day", .seconds(86400)),
]

/// Maps a bucket name to a ``Kind``.
func kindOf(_ name: String) -> Kind {
    var n = name.replacingUnderscores().lowercased()
    if let (suffix, _) = windowSuffixes.first(where: { n.hasSuffix($0.0) }) { n.removeLast(suffix.count) }
    if n.hasSuffix("input-tokens") { return .inputTokens }
    if n.hasSuffix("output-tokens") { return .outputTokens }
    if n.contains("tokens") { return .tokens }
    if n == "concurrent-requests" { return .concurrentRequests }
    if n == "requests" || n == "req" || n.hasSuffix("-requests") || n.hasSuffix("-req") { return .requests }
    return Kind(String(n.map { $0 == "-" ? "_" : $0 }))
}

/// Infers the window from names such as `tokens-minute` (Mistral).
func windowOf(_ name: String) -> Duration? {
    windowSuffixes.first { name.hasSuffix($0.0) }?.1
}

extension String {
    fileprivate func replacingUnderscores() -> String { String(map { $0 == "_" ? "-" : $0 }) }
}
