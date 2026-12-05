import Foundation

/// DESKTOP1 pairing and the one session (pure; the app injects `SecRandomCopyBytes` and the clock).
///
/// - One 8-digit code at a time, shown only on the phone, valid `codeLifetime` (2 minutes), single
///   use. `maxWrongAttempts` (5) wrong codes in one server run → `tooManyAttempts`: the server stops.
/// - Pairing makes ONE session: a 256-bit random token (the cookie) and a separate 256-bit CSRF token
///   (a header on every POST). A new pairing is refused while a session exists; Disconnect ends it.
/// - Every comparison of a secret is constant-time (`constantTimeEquals`).
///
/// Not thread-safe: the app uses it on the main thread only.
public final class DesktopAuth {
    public static let codeLength = 8
    public static let codeLifetime: TimeInterval = 120
    public static let maxWrongAttempts = 5
    public static let tokenBytes = 32

    public struct Code: Hashable, Sendable {
        public var digits: String
        public var issuedAt: Date
        public var expiresAt: Date { issuedAt.addingTimeInterval(DesktopAuth.codeLifetime) }
    }

    public struct Session: Hashable, Sendable {
        public var token: [UInt8]
        public var csrf: [UInt8]
        /// "Safari on Mac", from the browser's User-Agent at pairing.
        public var client: String
        public var createdAt: Date

        public var tokenHex: String { DesktopAuth.hex(token) }
        public var csrfHex: String { DesktopAuth.hex(csrf) }
    }

    public enum PairResult: Hashable, Sendable {
        case paired(Session)
        /// Wrong code; `attemptsLeft` more before the server stops.
        case wrong(attemptsLeft: Int)
        /// The 5th wrong code: the server must stop now.
        case tooManyAttempts
        case expired
        /// No code is showing (already used, never made, or after Disconnect until "New code").
        case noCode
        case alreadyConnected
    }

    private let random: (Int) -> [UInt8]
    private let now: () -> Date

    public private(set) var code: Code?
    public private(set) var session: Session?
    public private(set) var wrongAttempts = 0

    /// `random(n)` must return n cryptographically random bytes (the app: `SecRandomCopyBytes`).
    public init(random: @escaping (Int) -> [UInt8], now: @escaping () -> Date) {
        self.random = random
        self.now = now
    }

    public var isLockedOut: Bool { wrongAttempts >= Self.maxWrongAttempts }

    /// A new code (the previous one stops working). nil while a session exists or after the lockout.
    @discardableResult
    public func newCode() -> Code? {
        guard session == nil, !isLockedOut else { return nil }
        let made = Code(digits: Self.digits(random: random), issuedAt: now())
        code = made
        return made
    }

    /// The code showing on the phone, if it is still valid.
    public var currentCode: Code? {
        guard let code, now() < code.expiresAt else { return nil }
        return code
    }

    /// A pairing attempt from the browser.
    public func pair(code attempt: String, client: String) -> PairResult {
        if isLockedOut { return .tooManyAttempts }
        if session != nil { return .alreadyConnected }
        guard let code else { return .noCode }
        guard now() < code.expiresAt else {
            self.code = nil
            return .expired
        }
        // The attempt is compared as bytes of the same length; anything else (letters, wrong
        // length) is a wrong attempt too, compared against a padded value so timing doesn't tell.
        let expected = Array(code.digits.utf8)
        var given = Array(attempt.trimmingCharacters(in: .whitespaces).utf8)
        let lengthOK = given.count == expected.count
        if !lengthOK { given = [UInt8](repeating: 0, count: expected.count) }
        let match = Self.constantTimeEquals(given, expected) && lengthOK
        guard match else {
            wrongAttempts += 1
            if isLockedOut {
                self.code = nil
                return .tooManyAttempts
            }
            return .wrong(attemptsLeft: Self.maxWrongAttempts - wrongAttempts)
        }
        self.code = nil // single use
        let made = Session(token: randomBytes(Self.tokenBytes), csrf: randomBytes(Self.tokenBytes),
                           client: client, createdAt: now())
        session = made
        return .paired(made)
    }

    /// The session the cookie value belongs to, or nil (constant-time over the token bytes).
    public func session(forCookie value: String?) -> Session? {
        guard let session, let value, let bytes = Self.unhex(value), bytes.count == session.token.count else { return nil }
        return Self.constantTimeEquals(bytes, session.token) ? session : nil
    }

    /// The CSRF header of a POST matches the session's token.
    public func csrfMatches(_ header: String?) -> Bool {
        guard let session, let header, let bytes = Self.unhex(header), bytes.count == session.csrf.count else { return false }
        return Self.constantTimeEquals(bytes, session.csrf)
    }

    /// Disconnect (phone or browser "Sign out"): the token stops working at once.
    public func disconnect() {
        session = nil
    }

    // MARK: Helpers

    private func randomBytes(_ n: Int) -> [UInt8] {
        let bytes = random(n)
        precondition(bytes.count == n, "random source returned the wrong length")
        return bytes
    }

    /// Uniform 8 digits from 32-bit draws (rejection sampling: no modulo bias).
    static func digits(random: (Int) -> [UInt8]) -> String {
        let bound: UInt32 = 4_200_000_000 // 42 × 10^8, the largest multiple of 10^8 below 2^32
        while true {
            let b = random(4)
            precondition(b.count == 4, "random source returned the wrong length")
            let v = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
            guard v < bound else { continue }
            let n = v % 100_000_000
            let s = String(n)
            return String(repeating: "0", count: codeLength - s.count) + s
        }
    }

    /// Compares every byte whatever differs first (no early exit). Different lengths are unequal
    /// (lengths are not secret here: tokens and codes have fixed lengths).
    public static func constantTimeEquals(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    public static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count * 2)
        for b in bytes {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Lower- or upper-case hex → bytes; nil for anything else.
    public static func unhex(_ text: String) -> [UInt8]? {
        let chars = Array(text.utf8)
        guard chars.count % 2 == 0, chars.count <= 256 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x61...0x66: return c - 0x61 + 10
            case 0x41...0x46: return c - 0x41 + 10
            default: return nil
            }
        }
        var out = [UInt8]()
        out.reserveCapacity(chars.count / 2)
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        return out
    }

    /// "Safari on Mac", "Chrome on Windows", … from a User-Agent (shown on the phone: "Connected:
    /// Safari on Mac"). Unknown parts read "A browser" / "a computer". At most 60 characters.
    public static func clientSummary(userAgent: String?) -> String {
        let ua = userAgent ?? ""
        let browser: String
        if ua.contains("Edg/") { browser = "Edge" }
        else if ua.contains("Firefox/") { browser = "Firefox" }
        else if ua.contains("Chrome/") || ua.contains("Chromium/") { browser = "Chrome" }
        else if ua.contains("Safari/") && ua.contains("Version/") { browser = "Safari" }
        else { browser = "A browser" }
        let system: String
        if ua.contains("iPhone") || ua.contains("iPad") { system = "iOS" }
        else if ua.contains("Macintosh") || ua.contains("Mac OS X") { system = "Mac" }
        else if ua.contains("Windows") { system = "Windows" }
        else if ua.contains("Android") { system = "Android" }
        else if ua.contains("CrOS") { system = "ChromeOS" }
        else if ua.contains("Linux") { system = "Linux" }
        else { system = "a computer" }
        return String("\(browser) on \(system)".prefix(60))
    }

    /// "1234 5678" — the code as the phone shows it.
    public static func grouped(code: String) -> String {
        guard code.count == codeLength else { return code }
        return String(code.prefix(4)) + " " + String(code.suffix(4))
    }
}

/// The SHA-256 fingerprint of the server certificate as the phone shows it, to compare with the
/// browser's certificate details (which show "AB CD EF …" in pairs).
public enum DesktopFingerprint {
    /// All 32 bytes, "AB:CD:…" (Chrome / Safari show the same pairs, with spaces).
    public static func full(_ sha256: [UInt8]) -> String {
        sha256.map { DesktopAuth.hex([$0]).uppercased() }.joined(separator: ":")
    }

    /// The first 8 bytes in four groups, "ABCD EF01 2345 6789" — short enough to compare at a glance.
    public static func short(_ sha256: [UInt8]) -> String {
        let hex = DesktopAuth.hex(Array(sha256.prefix(8))).uppercased()
        var groups: [String] = []
        var rest = Substring(hex)
        while !rest.isEmpty {
            groups.append(String(rest.prefix(4)))
            rest = rest.dropFirst(4)
        }
        return groups.joined(separator: " ")
    }
}
