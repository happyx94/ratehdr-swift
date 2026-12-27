#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

// MARK: Durations and dates

/// The longest wait reported, matching Go's time.Duration and the other ratehdr ports.
let maxWait = Duration.nanoseconds(Int64.max)

/// A duration as seconds. Used for every Duration to Date step so results are reproducible.
func seconds(_ d: Duration) -> Double {
    let c = d.components
    return Double(c.seconds) + Double(c.attoseconds) / 1e18
}

/// Nanoseconds to a Duration: zero for NaN or non-positive values, clamped at ``maxWait``.
func clampNanos(_ ns: Double) -> Duration {
    if ns.isNaN || ns <= 0 { return .zero }
    if ns >= Double(Int64.max) { return maxWait }
    return .nanoseconds(Int64(ns))
}

/// The non-negative time from `from` to `to`, clamped at ``maxWait``.
func durationBetween(_ from: Date, _ to: Date) -> Duration {
    clampNanos(to.timeIntervalSince(from) * 1e9)
}

// MARK: Numbers

/// Digits with at most one dot.
func isPlainNumber(_ v: Substring.UTF8View) -> Bool {
    if v.isEmpty { return false }
    var dot = false
    for c in v {
        if c >= 0x30, c <= 0x39 { continue }
        if c == 0x2E, !dot { dot = true; continue }
        return false
    }
    return true
}

/// Parses a plain number. Values too large for a Double come back as +infinity.
func parsePlainDouble(_ v: Substring) -> Double? {
    guard isPlainNumber(v.utf8) else { return nil }
    if let d = Double(v) { return d }
    // A lone "." or a value Double refuses: treat anything with a digit as too large.
    return v.utf8.contains { $0 >= 0x30 && $0 <= 0x39 } ? .infinity : nil
}

/// A non-negative decimal number of seconds. The spec only allows integers, but fractions show up
/// in the wild. Values too large are clamped, so a caller still sees that the server asked for a
/// very long wait.
func parseSeconds(_ v: Substring) -> Duration? {
    parsePlainDouble(v).map { clampNanos($0 * 1e9) }
}

func parseCount(_ raw: Substring) -> Int64? {
    let v = trimmed(raw)
    if let n = Int64(v) { return n >= 0 ? n : nil }
    // Some servers send "100.0".
    guard let f = parsePlainDouble(v), f < Double(Int64.max), f == f.rounded(.down) else { return nil }
    return Int64(f)
}

/// Trims ASCII spaces and control characters, like Kotlin's and Java's trim().
func trimmed(_ s: Substring) -> Substring {
    let u = s.utf8
    guard let first = u.firstIndex(where: { $0 > 0x20 }) else { return s[s.endIndex...] }
    let last = u.lastIndex(where: { $0 > 0x20 })!
    return Substring(u[first...last])
}

// Epoch thresholds for the reset heuristic. 1e9 seconds is 2001-09-09 and 1e12 milliseconds is the
// same instant, so any real delta is far below the first and any epoch-seconds value is far below
// the second. Values above 1e14 ms (about year 5138) are most likely micro- or nanoseconds and are
// rejected rather than guessed at.
private let epochSecondsMin = 1e9
private let epochMillisMin = 1e12
private let epochMillisMax = 1e14

/// Turns a reset value into a date. Accepts RFC 3339 timestamps (Anthropic), HTTP-dates, Go
/// duration strings such as `1s`, `6m0s`, `20ms` (OpenAI, Groq), and bare numbers resolved by size:
/// at least 1e12 is Unix milliseconds (OpenRouter), at least 1e9 is Unix seconds (GitHub), anything
/// smaller is seconds from now (IETF, Azure OpenAI). Values above 1e14 are rejected.
func parseReset(_ raw: Substring, now: Date) -> Date? {
    let v = trimmed(raw)
    if v.isEmpty { return nil }
    if let f = parsePlainDouble(v) {
        if f.isInfinite { return nil }
        if f >= epochMillisMin {
            if f > epochMillisMax { return nil }
            return Date(timeIntervalSince1970: Double(Int64(f)) / 1000)
        }
        if f >= epochSecondsMin { return Date(timeIntervalSince1970: f) }
        return now.addingTimeInterval(f)
    }
    if let d = RFC3339.parse(v) { return d }
    if let d = HTTPDate.parse(v, now: now) { return d }
    return GoDuration.parse(v).map { now.addingTimeInterval(seconds($0)) }
}

// MARK: Calendar arithmetic

/// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's days_from_civil).
func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
    let y = m <= 2 ? y0 - 1 : y0
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let mp = (m + 9) % 12
    let doy = (153 * mp + 2) / 5 + d - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
}

/// The proleptic Gregorian date for days since 1970-01-01 (Howard Hinnant's civil_from_days).
func civilFromDays(_ z0: Int) -> (year: Int, month: Int, day: Int) {
    let z = z0 + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp < 10 ? mp + 3 : mp - 9
    let y = yoe + era * 400
    return (m <= 2 ? y + 1 : y, m, d)
}

func daysInMonth(_ y: Int, _ m: Int) -> Int {
    switch m {
    case 2: (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 ? 29 : 28
    case 4, 6, 9, 11: 30
    default: 31
    }
}

/// Unix seconds for a UTC date and time, or nil if any field is out of range.
func epochSeconds(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Int? {
    guard (1...12).contains(mo), d >= 1, d <= daysInMonth(y, mo), h < 24, mi < 60, s < 60 else { return nil }
    return daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + s
}

/// Reads exactly `n` ASCII digits at `i`.
private func digits(_ b: [UInt8], _ i: Int, _ n: Int) -> Int? {
    guard i + n <= b.count else { return nil }
    var v = 0
    for k in i..<(i + n) {
        let c = b[k]
        guard c >= 0x30, c <= 0x39 else { return nil }
        v = v * 10 + Int(c - 0x30)
    }
    return v
}

private func isUpper(_ c: UInt8) -> Bool { c >= 0x41 && c <= 0x5A }
private func isLower(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }

// MARK: RFC 3339

/// RFC 3339 date-times such as `2026-12-22T02:15:30Z` or `2026-12-21T18:15:30.5-08:00`. Lower case
/// `t` and `z` are accepted on purpose, as RFC 3339 section 5.6 allows.
enum RFC3339 {
    static func parse(_ s: Substring) -> Date? {
        let b = Array(s.utf8)
        guard b.count >= 20,
              let y = digits(b, 0, 4), b[4] == 0x2D,
              let mo = digits(b, 5, 2), b[7] == 0x2D,
              let d = digits(b, 8, 2), b[10] == 0x54 || b[10] == 0x74,
              let h = digits(b, 11, 2), b[13] == 0x3A,
              let mi = digits(b, 14, 2), b[16] == 0x3A,
              let sec = digits(b, 17, 2)
        else { return nil }
        var i = 19
        var frac = 0.0
        if i < b.count, b[i] == 0x2E {
            i += 1
            let start = i
            var scale = 1.0
            while i < b.count, b[i] >= 0x30, b[i] <= 0x39 {
                if i - start < 9 {
                    scale /= 10
                    frac += Double(b[i] - 0x30) * scale
                }
                i += 1
            }
            if i == start { return nil }
        }
        guard i < b.count else { return nil }
        var offset = 0
        switch b[i] {
        case 0x5A, 0x7A: // Z z
            i += 1
        case 0x2B, 0x2D: // + -
            guard let oh = digits(b, i + 1, 2), i + 3 < b.count, b[i + 3] == 0x3A, let om = digits(b, i + 4, 2),
                  oh < 24, om < 60
            else { return nil }
            offset = (oh * 3600 + om * 60) * (b[i] == 0x2D ? -1 : 1)
            i += 6
        default:
            return nil
        }
        guard i == b.count, let e = epochSeconds(y, mo, d, h, mi, sec) else { return nil }
        return Date(timeIntervalSince1970: Double(e - offset) + frac)
    }
}

// MARK: HTTP-date

/// HTTP-date (RFC 9110 section 5.6.7) in its three forms: IMF-fixdate, RFC 850 and asctime. The day
/// name must be a real English day name but is not checked against the date, like Go's http.ParseTime.
/// The two-digit year of the RFC 850 form is read relative to `now`, as RFC 9110 asks.
enum HTTPDate {
    private static let months: [[UInt8]] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        .map { Array($0.utf8) }

    private static let shortDays: Set<[UInt8]> = Set(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].map { Array($0.utf8) })
    private static let longDays: Set<[UInt8]> = Set(
        ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"].map { Array($0.utf8) }
    )

    private static func month(_ b: [UInt8], _ i: Int) -> Int? {
        guard i + 3 <= b.count else { return nil }
        let m = Array(b[i..<(i + 3)])
        return months.firstIndex(of: m).map { $0 + 1 }
    }

    /// `[A-Z][a-z]{min,max}` followed by `end`; returns the index after `end`.
    private static func dayName(_ b: [UInt8], min: Int, max: Int, end: [UInt8]) -> Int? {
        guard let f = b.first, isUpper(f) else { return nil }
        var i = 1
        while i < b.count, isLower(b[i]) { i += 1 }
        let n = i - 1
        guard n >= min, n <= max, i + end.count <= b.count, Array(b[i..<(i + end.count)]) == end,
              (n == 2 ? shortDays : longDays).contains(Array(b[0..<i]))
        else { return nil }
        return i + end.count
    }

    /// `hh:mm:ss` at `i`.
    private static func clock(_ b: [UInt8], _ i: Int) -> (Int, Int, Int)? {
        guard let h = digits(b, i, 2), i + 2 < b.count, b[i + 2] == 0x3A,
              let m = digits(b, i + 3, 2), i + 5 < b.count, b[i + 5] == 0x3A,
              let s = digits(b, i + 6, 2)
        else { return nil }
        return (h, m, s)
    }

    private static let gmt = Array(" GMT".utf8)

    private static func endsWithGMT(_ b: [UInt8], at i: Int) -> Bool {
        i + 4 == b.count && Array(b[i...]) == gmt
    }

    static func parse(_ s: Substring, now: Date) -> Date? {
        let b = Array(s.utf8)
        // Sun, 06 Nov 1994 08:49:37 GMT
        if let i = dayName(b, min: 2, max: 2, end: Array(", ".utf8)),
           let d = digits(b, i, 2), i + 2 < b.count, b[i + 2] == 0x20,
           let mo = month(b, i + 3), i + 6 < b.count, b[i + 6] == 0x20,
           let y = digits(b, i + 7, 4), i + 11 < b.count, b[i + 11] == 0x20,
           let (h, mi, sec) = clock(b, i + 12), endsWithGMT(b, at: i + 20)
        {
            return date(y, mo, d, h, mi, sec)
        }
        // Sunday, 06-Nov-94 08:49:37 GMT
        if let i = dayName(b, min: 5, max: 8, end: Array(", ".utf8)),
           let d = digits(b, i, 2), i + 2 < b.count, b[i + 2] == 0x2D,
           let mo = month(b, i + 3), i + 6 < b.count, b[i + 6] == 0x2D,
           let yy = digits(b, i + 7, 2), i + 9 < b.count, b[i + 9] == 0x20,
           let (h, mi, sec) = clock(b, i + 10), endsWithGMT(b, at: i + 18)
        {
            return rfc850(yy, mo, d, h, mi, sec, now: now)
        }
        // Sun Nov  6 08:49:37 1994
        if let i = dayName(b, min: 2, max: 2, end: [0x20]),
           let mo = month(b, i), i + 3 < b.count, b[i + 3] == 0x20,
           i + 5 < b.count,
           let d = b[i + 4] == 0x20 ? digits(b, i + 5, 1) : digits(b, i + 4, 2),
           b[i + 6] == 0x20,
           let (h, mi, sec) = clock(b, i + 7), i + 15 < b.count, b[i + 15] == 0x20,
           let y = digits(b, i + 16, 4), i + 20 == b.count
        {
            return date(y, mo, d, h, mi, sec)
        }
        return nil
    }

    private static func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date? {
        epochSeconds(y, mo, d, h, mi, s).map { Date(timeIntervalSince1970: Double($0)) }
    }

    /// The `now` range rfc850 handles, in seconds from 1970 (about 317,000 years each way). A clock
    /// outside it skips the date.
    private static let maxNow = 1e13

    /// Picks the year for an RFC 850 date. RFC 9110 says a two-digit year that looks more than 50
    /// years in the future means the most recent past year with the same last two digits, so the
    /// result is the one matching year in (now - 50 years, now + 50 years]. At 2026-12-22T02:15:00Z,
    /// `22-Dec-76 02:15:00` is 2076 but `22-Dec-76 02:15:01` is 1976. Returns nil when that year has
    /// no such date (29 Feb).
    ///
    /// https://www.rfc-editor.org/rfc/rfc9110#section-5.6.7
    private static func rfc850(_ yy: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int, now: Date) -> Date? {
        let t = now.timeIntervalSince1970
        guard t.isFinite, abs(t) < maxNow else { return nil }
        // Split now into whole seconds, rounded down, and the fraction. Candidates are whole seconds,
        // so only the rounded-down part decides; the fraction keeps the window ends exact.
        let whole = t.rounded(.down)
        let frac = t - whole
        let secs = Int(whole)
        let days = secs >= 0 ? secs / 86400 : (secs - 86399) / 86400
        let timeOfDay = secs - days * 86400
        let (ny, nm, nd) = civilFromDays(days)
        // now moved by n years, with 29 Feb becoming 28 Feb in a non-leap year.
        func shifted(_ n: Int) -> Double? {
            let y = ny + n
            let day = min(nd, daysInMonth(y, nm))
            return epochSeconds(y, nm, day, 0, 0, 0).map { Double($0 + timeOfDay) + frac }
        }
        guard let low = shifted(-50), let high = shifted(50) else { return nil }
        let base = ny - ((ny % 100) + 100) % 100 + yy
        for y in [base, base - 100, base + 100] {
            guard let e = epochSeconds(y, mo, d, h, mi, s) else { continue } // 29 Feb in a non-leap year
            let c = Double(e)
            if c > low && c <= high { return Date(timeIntervalSince1970: c) }
        }
        return nil
    }
}

// MARK: Go durations

/// Go's time.ParseDuration for non-negative values: one or more decimal numbers, each with a unit
/// (ns, us, µs, ms, s, m, h), such as `300ms` or `2h45m`. A bare `0` is allowed.
enum GoDuration {
    private static let units: [String: UInt64] = [
        "ns": 1,
        "us": 1000,
        "\u{00B5}s": 1000, // micro sign
        "\u{03BC}s": 1000, // Greek mu
        "ms": 1_000_000,
        "s": 1_000_000_000,
        "m": 60_000_000_000,
        "h": 3_600_000_000_000,
    ]

    private static let limit: UInt64 = 1 << 63

    static func parse(_ raw: Substring) -> Duration? {
        let all = Array(raw.utf8)
        var b = all[...]
        if b.first == 0x2B { b = b.dropFirst() }
        if b.elementsEqual([0x30]) { return .zero }
        if b.isEmpty { return nil }
        var total: UInt64 = 0
        func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
        while !b.isEmpty {
            guard let c = b.first, c == 0x2E || isDigit(c) else { return nil }
            // Integer part.
            var v: UInt64 = 0
            var pre = false
            while let c = b.first, isDigit(c) {
                pre = true
                guard v <= (limit - 1) / 10 else { return nil } // overflow
                v = v * 10 + UInt64(c - 0x30)
                guard v <= limit else { return nil }
                b = b.dropFirst()
            }
            // Fraction.
            var f: UInt64 = 0
            var scale = 1.0
            var post = false
            if b.first == 0x2E {
                b = b.dropFirst()
                var overflow = false
                while let c = b.first, isDigit(c) {
                    post = true
                    if !overflow {
                        if f > (limit - 1) / 10 {
                            overflow = true
                        } else {
                            let y = f * 10 + UInt64(c - 0x30)
                            if y > limit { overflow = true } else { f = y; scale *= 10 }
                        }
                    }
                    b = b.dropFirst()
                }
            }
            if !pre && !post { return nil }
            // Unit.
            let unitStart = b.startIndex
            while let c = b.first, c != 0x2E, !isDigit(c) { b = b.dropFirst() }
            if b.startIndex == unitStart { return nil }
            guard let unit = units[String(decoding: all[unitStart..<b.startIndex], as: UTF8.self)]
            else { return nil }
            guard v <= limit / unit else { return nil }
            v *= unit
            if f > 0 {
                v += UInt64(Double(f) * (Double(unit) / scale))
                guard v <= limit else { return nil }
            }
            guard v <= limit - total else { return nil }
            total += v
            guard total <= limit else { return nil }
        }
        guard total <= limit - 1 else { return nil }
        return .nanoseconds(Int64(total))
    }
}
