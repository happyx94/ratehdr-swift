// A minimal parser for RFC 9651 structured field Lists, enough for the RateLimit and
// RateLimit-Policy fields. Inner lists are rejected; byte sequences are kept as their base64 text.
// https://www.rfc-editor.org/rfc/rfc9651#section-4.2

enum StructuredFields {
    enum Bare {
        case integer(Int64)
        case decimal(String)
        case string(String)
        case token(String)
        case bytes(String)
        case boolean(Bool)
    }

    struct Item {
        let value: String
        let params: [String: Bare]

        func intParam(_ k: String) -> Int64? {
            if case let .integer(i)? = params[k], i >= 0 { return i }
            return nil
        }

        func strParam(_ k: String) -> String? {
            switch params[k] {
            case let .string(s)?, let .token(s)?: s
            default: nil
            }
        }
    }

    struct Malformed: Error {}

    /// Returns nil when the field is malformed; per the draft the whole field is then ignored.
    static func parseList(_ s: String) -> [Item]? {
        var p = P(Array(s.utf8))
        return try? p.list()
    }

    private struct P {
        let s: [UInt8]
        var i = 0

        init(_ s: [UInt8]) { self.s = s }

        var atEnd: Bool { i >= s.count }

        mutating func list() throws -> [Item] {
            skipSP()
            var out = [Item]()
            while !atEnd {
                out.append(try item())
                skipOWS()
                if atEnd { return out }
                guard s[i] == UInt8(ascii: ",") else { throw Malformed() }
                i += 1
                skipOWS()
                if atEnd { throw Malformed() } // trailing comma
            }
            return out
        }

        mutating func skipSP() {
            while !atEnd, s[i] == 0x20 { i += 1 }
        }

        mutating func skipOWS() {
            while !atEnd, s[i] == 0x20 || s[i] == 0x09 { i += 1 }
        }

        mutating func item() throws -> Item {
            let value: String
            // The draft only allows Tokens or Strings as list members.
            switch try bare() {
            case let .string(v), let .token(v): value = v
            default: throw Malformed()
            }
            var params = [String: Bare]()
            while !atEnd, s[i] == UInt8(ascii: ";") {
                i += 1
                skipSP()
                let k = try key()
                var v = Bare.boolean(true)
                if !atEnd, s[i] == UInt8(ascii: "=") {
                    i += 1
                    v = try bare()
                }
                params[k] = v // last one wins, per RFC 9651
            }
            return Item(value: value, params: params)
        }

        mutating func key() throws -> String {
            guard !atEnd else { throw Malformed() }
            let start = i
            let c = s[i]
            guard isLower(c) || c == UInt8(ascii: "*") else { throw Malformed() }
            i += 1
            while !atEnd {
                let d = s[i]
                if isLower(d) || isDigit(d) || d == UInt8(ascii: "_") || d == UInt8(ascii: "-") || d == UInt8(ascii: ".")
                    || d == UInt8(ascii: "*")
                {
                    i += 1
                } else {
                    break
                }
            }
            return text(start, i)
        }

        mutating func bare() throws -> Bare {
            guard !atEnd else { throw Malformed() }
            let c = s[i]
            if c == UInt8(ascii: "-") || isDigit(c) { return try number() }
            if c == UInt8(ascii: "\"") { return try str() }
            if c == UInt8(ascii: "*") || isLower(c) || isUpper(c) { return token() }
            if c == UInt8(ascii: ":") { return try bytes() }
            if c == UInt8(ascii: "?") {
                guard i + 1 < s.count, s[i + 1] == UInt8(ascii: "0") || s[i + 1] == UInt8(ascii: "1") else {
                    throw Malformed()
                }
                let v = s[i + 1] == UInt8(ascii: "1")
                i += 2
                return .boolean(v)
            }
            throw Malformed()
        }

        mutating func number() throws -> Bare {
            let start = i
            if s[i] == UInt8(ascii: "-") { i += 1 }
            var digits = 0
            var dot = -1
            while !atEnd {
                let c = s[i]
                if isDigit(c) {
                    digits += 1
                    i += 1
                    continue
                }
                if c == UInt8(ascii: "."), dot < 0 {
                    dot = digits
                    i += 1
                    continue
                }
                break
            }
            let num = text(start, i)
            guard digits > 0 else { throw Malformed() }
            if dot < 0 {
                guard digits <= 15, let n = Int64(num) else { throw Malformed() }
                return .integer(n)
            }
            guard dot > 0, dot <= 12, digits - dot > 0, digits - dot <= 3 else { throw Malformed() }
            return .decimal(num)
        }

        mutating func str() throws -> Bare {
            i += 1 // opening quote
            var b = [UInt8]()
            while !atEnd {
                let c = s[i]
                i += 1
                if c == UInt8(ascii: "\\") {
                    guard !atEnd else { throw Malformed() }
                    let n = s[i]
                    guard n == UInt8(ascii: "\"") || n == UInt8(ascii: "\\") else { throw Malformed() }
                    b.append(n)
                    i += 1
                } else if c == UInt8(ascii: "\"") {
                    return .string(String(decoding: b, as: UTF8.self))
                } else if c < 0x20 || c > 0x7E {
                    throw Malformed()
                } else {
                    b.append(c)
                }
            }
            throw Malformed()
        }

        mutating func token() -> Bare {
            let start = i
            i += 1
            while !atEnd, isTChar(s[i]) { i += 1 }
            return .token(text(start, i))
        }

        mutating func bytes() throws -> Bare {
            i += 1
            let start = i
            while !atEnd, s[i] != UInt8(ascii: ":") {
                let c = s[i]
                guard isLower(c) || isUpper(c) || isDigit(c) || c == UInt8(ascii: "+") || c == UInt8(ascii: "/")
                    || c == UInt8(ascii: "=")
                else { throw Malformed() }
                i += 1
            }
            guard !atEnd else { throw Malformed() }
            let v = text(start, i)
            i += 1
            return .bytes(v)
        }

        func text(_ a: Int, _ b: Int) -> String { String(decoding: s[a..<b], as: UTF8.self) }

        func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
        func isLower(_ c: UInt8) -> Bool { c >= 0x61 && c <= 0x7A }
        func isUpper(_ c: UInt8) -> Bool { c >= 0x41 && c <= 0x5A }

        func isTChar(_ c: UInt8) -> Bool {
            if isLower(c) || isUpper(c) || isDigit(c) { return true }
            switch c {
            case UInt8(ascii: "!"), UInt8(ascii: "#"), UInt8(ascii: "$"), UInt8(ascii: "%"), UInt8(ascii: "&"),
                 UInt8(ascii: "'"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."),
                 UInt8(ascii: "^"), UInt8(ascii: "_"), UInt8(ascii: "`"), UInt8(ascii: "|"), UInt8(ascii: "~"),
                 UInt8(ascii: ":"), UInt8(ascii: "/"):
                return true
            default:
                return false
            }
        }
    }
}
