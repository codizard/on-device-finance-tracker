import Foundation

/// DESKTOP1: a minimal DER encoder — only what one self-signed X.509 v3 certificate needs. It encodes
/// structure only; no cryptography happens here (the app signs the to-be-signed bytes with the
/// Keychain key through `SecKeyCreateSignature`, ECDSA P-256 / SHA-256, and Security parses the
/// result back with `SecCertificateCreateWithData`).
public enum DER {
    public static func length(_ n: Int) -> [UInt8] {
        precondition(n >= 0)
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    public static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + length(content.count) + content
    }

    public static func sequence(_ items: [[UInt8]]) -> [UInt8] { tlv(0x30, items.flatMap { $0 }) }
    public static func set(_ items: [[UInt8]]) -> [UInt8] { tlv(0x31, items.flatMap { $0 }) }
    public static func boolean(_ value: Bool) -> [UInt8] { tlv(0x01, [value ? 0xFF : 0x00]) }
    public static func null() -> [UInt8] { [0x05, 0x00] }
    public static func octetString(_ bytes: [UInt8]) -> [UInt8] { tlv(0x04, bytes) }
    public static func utf8String(_ text: String) -> [UInt8] { tlv(0x0C, Array(text.utf8)) }

    /// A BIT STRING with no unused bits.
    public static func bitString(_ bytes: [UInt8]) -> [UInt8] { tlv(0x03, [0x00] + bytes) }

    /// [n] EXPLICIT (constructed, context-specific).
    public static func explicit(_ n: UInt8, _ content: [UInt8]) -> [UInt8] { tlv(0xA0 | n, content) }

    /// A non-negative INTEGER from big-endian magnitude bytes: leading zeros removed, a 0x00 added
    /// when the high bit is set (DER's minimal two's-complement form).
    public static func unsignedInteger(_ magnitude: [UInt8]) -> [UInt8] {
        var bytes = Array(magnitude.drop { $0 == 0 })
        if bytes.isEmpty { bytes = [0] }
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv(0x02, bytes)
    }

    public static func integer(_ value: Int) -> [UInt8] {
        precondition(value >= 0)
        var bytes: [UInt8] = []
        var v = value
        repeat {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        } while v > 0
        return unsignedInteger(bytes)
    }

    /// An OBJECT IDENTIFIER from its arcs ("1.2.840.10045.2.1").
    public static func oid(_ dotted: String) -> [UInt8] {
        let arcs = dotted.split(separator: ".").map { UInt64($0)! }
        precondition(arcs.count >= 2 && arcs[0] <= 2)
        var body: [UInt8] = base128(arcs[0] * 40 + arcs[1])
        for arc in arcs.dropFirst(2) { body += base128(arc) }
        return tlv(0x06, body)
    }

    static func base128(_ value: UInt64) -> [UInt8] {
        var out: [UInt8] = [UInt8(value & 0x7F)]
        var v = value >> 7
        while v > 0 {
            out.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return out
    }

    /// UTCTime for 1950…2049, GeneralizedTime after (RFC 5280 §4.1.2.5), always UTC, whole seconds.
    public static func time(_ date: Date) -> [UInt8] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let y = c.year!
        let rest = String(format: "%02d%02d%02d%02d%02dZ", c.month!, c.day!, c.hour!, c.minute!, c.second!)
        if (1950...2049).contains(y) {
            return tlv(0x17, Array((String(format: "%02d", y % 100) + rest).utf8))
        }
        return tlv(0x18, Array((String(format: "%04d", y) + rest).utf8))
    }

    /// UTCTime (0x17) / GeneralizedTime (0x18) content as written by `time(_:)`.
    public static func parseTime(tag: UInt8, _ content: [UInt8]) -> Date? {
        let text = String(decoding: content, as: UTF8.self)
        guard text.hasSuffix("Z"), text.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let digits = Array(text.dropLast())
        var year: Int
        var rest: [Character]
        if tag == 0x17, digits.count == 12 {
            let yy = Int(String(digits[0..<2]))!
            year = yy < 50 ? 2000 + yy : 1900 + yy
            rest = Array(digits[2...])
        } else if tag == 0x18, digits.count == 14 {
            year = Int(String(digits[0..<4]))!
            rest = Array(digits[4...])
        } else {
            return nil
        }
        func two(_ i: Int) -> Int { Int(String(rest[i..<(i + 2)]))! }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: year, month: two(0), day: two(2), hour: two(4), minute: two(6), second: two(8)))
    }

    /// Reads one TLV at `offset` (for tests and the self-check): tag, content range, next offset.
    public static func read(_ bytes: [UInt8], at offset: Int) -> (tag: UInt8, content: Range<Int>, next: Int)? {
        guard offset + 2 <= bytes.count else { return nil }
        let tag = bytes[offset]
        var i = offset + 1
        var len = Int(bytes[i])
        i += 1
        if len & 0x80 != 0 {
            let n = len & 0x7F
            guard n >= 1, n <= 4, i + n <= bytes.count else { return nil }
            len = 0
            for _ in 0..<n {
                len = len << 8 | Int(bytes[i])
                i += 1
            }
        }
        guard i + len <= bytes.count else { return nil }
        return (tag, i..<(i + len), i + len)
    }

    /// The child TLVs of a constructed value's content.
    public static func children(_ bytes: [UInt8], in range: Range<Int>) -> [(tag: UInt8, content: Range<Int>)]? {
        var out: [(UInt8, Range<Int>)] = []
        var i = range.lowerBound
        while i < range.upperBound {
            guard let t = read(bytes, at: i), t.next <= range.upperBound else { return nil }
            out.append((t.tag, t.content))
            i = t.next
        }
        return out
    }
}

/// The server's self-signed certificate (X.509 v3, ECDSA P-256 with SHA-256).
public enum SelfSignedCertificate {
    public static let ecPublicKeyOID = "1.2.840.10045.2.1"
    public static let prime256v1OID = "1.2.840.10045.3.1.7"
    public static let ecdsaWithSHA256OID = "1.2.840.10045.4.3.2"
    public static let commonNameOID = "2.5.4.3"
    public static let organizationOID = "2.5.4.10"
    public static let basicConstraintsOID = "2.5.29.19"
    public static let keyUsageOID = "2.5.29.15"
    public static let extKeyUsageOID = "2.5.29.37"
    public static let subjectAltNameOID = "2.5.29.17"
    public static let serverAuthOID = "1.3.6.1.5.5.7.3.1"
    /// Under Apple's TLS rules for every server certificate (≤ 825 days); browsers' own limits
    /// for publicly trusted certificates don't apply to a self-signed one the user accepts.
    public static let validityDays = 820

    public struct Input: Hashable, Sendable {
        /// 16 random bytes (positive after DER's sign fix).
        public var serial: [UInt8]
        public var commonName: String
        public var notBefore: Date
        public var notAfter: Date
        /// The uncompressed X9.63 public key, 65 bytes (0x04 ‖ X ‖ Y) — `SecKeyCopyExternalRepresentation`.
        public var publicKeyX963: [UInt8]
        /// The Wi-Fi IPv4 address, 4 bytes, as a subjectAltName iPAddress (browsers match the
        /// address in the bar against it).
        public var ipv4: [UInt8]

        public init(serial: [UInt8], commonName: String, notBefore: Date, notAfter: Date, publicKeyX963: [UInt8], ipv4: [UInt8]) {
            self.serial = serial
            self.commonName = commonName
            self.notBefore = notBefore
            self.notAfter = notAfter
            self.publicKeyX963 = publicKeyX963
            self.ipv4 = ipv4
        }
    }

    public static func algorithm() -> [UInt8] { DER.sequence([DER.oid(ecdsaWithSHA256OID)]) }

    public static func name(_ commonName: String) -> [UInt8] {
        DER.sequence([
            DER.set([DER.sequence([DER.oid(organizationOID), DER.utf8String("My Private Tally")])]),
            DER.set([DER.sequence([DER.oid(commonNameOID), DER.utf8String(commonName)])]),
        ])
    }

    public static func subjectPublicKeyInfo(_ x963: [UInt8]) -> [UInt8] {
        DER.sequence([DER.sequence([DER.oid(ecPublicKeyOID), DER.oid(prime256v1OID)]), DER.bitString(x963)])
    }

    public static func extensions(ipv4: [UInt8]) -> [UInt8] {
        let basic = DER.sequence([DER.oid(basicConstraintsOID), DER.boolean(true), DER.octetString(DER.sequence([]))])
        // keyUsage: digitalSignature only (bit 0) → BIT STRING with 7 unused bits, 0x80.
        let keyUsage = DER.sequence([DER.oid(keyUsageOID), DER.boolean(true), DER.octetString(DER.tlv(0x03, [0x07, 0x80]))])
        let eku = DER.sequence([DER.oid(extKeyUsageOID), DER.octetString(DER.sequence([DER.oid(serverAuthOID)]))])
        // GeneralName iPAddress is [7] IMPLICIT OCTET STRING (primitive, tag 0x87).
        let san = DER.sequence([DER.oid(subjectAltNameOID), DER.octetString(DER.sequence([DER.tlv(0x87, ipv4)]))])
        return DER.explicit(3, DER.sequence([basic, keyUsage, eku, san]))
    }

    /// The TBSCertificate: what gets signed. Issuer = subject (self-signed).
    public static func tbs(_ input: Input) -> [UInt8] {
        precondition(input.publicKeyX963.count == 65 && input.publicKeyX963.first == 0x04, "expects an uncompressed P-256 key")
        precondition(input.ipv4.count == 4, "expects an IPv4 address")
        return DER.sequence([
            DER.explicit(0, DER.integer(2)), // v3
            DER.unsignedInteger(input.serial),
            algorithm(),
            name(input.commonName),
            DER.sequence([DER.time(input.notBefore), DER.time(input.notAfter)]),
            name(input.commonName),
            subjectPublicKeyInfo(input.publicKeyX963),
            extensions(ipv4: input.ipv4),
        ])
    }

    /// The certificate: TBS, algorithm, and the DER ECDSA signature (as `SecKeyCreateSignature` returns it).
    public static func certificate(tbs: [UInt8], signature: [UInt8]) -> [UInt8] {
        DER.sequence([tbs, algorithm(), DER.bitString(signature)])
    }

    /// The TBS fields of a certificate this encoder made (nil for anything else).
    static func tbsFields(of der: [UInt8]) -> [(tag: UInt8, content: Range<Int>)]? {
        guard let outer = DER.read(der, at: 0), outer.tag == 0x30, outer.next == der.count,
              let parts = DER.children(der, in: outer.content), parts.count == 3, parts[0].tag == 0x30,
              let fields = DER.children(der, in: parts[0].content), fields.count == 8 else { return nil }
        return fields
    }

    /// notBefore / notAfter of a certificate this encoder made.
    public static func validity(of der: [UInt8]) -> (notBefore: Date, notAfter: Date)? {
        guard let fields = tbsFields(of: der), fields[4].tag == 0x30,
              let times = DER.children(der, in: fields[4].content), times.count == 2,
              let a = DER.parseTime(tag: times[0].tag, Array(der[times[0].content])),
              let b = DER.parseTime(tag: times[1].tag, Array(der[times[1].content])) else { return nil }
        return (a, b)
    }

    /// The iPAddress subjectAltName (4 bytes) of a certificate this encoder made.
    public static func ipv4(of der: [UInt8]) -> [UInt8]? {
        guard let fields = tbsFields(of: der), fields[7].tag == 0xA3 else { return nil }
        let ext = Array(der[fields[7].content])
        let marker = DER.oid(subjectAltNameOID)
        guard ext.count >= marker.count else { return nil }
        for i in 0...(ext.count - marker.count) where Array(ext[i..<(i + marker.count)]) == marker {
            // OID, OCTET STRING { SEQUENCE { [7] 4 bytes } }
            let rest = Array(ext[(i + marker.count)...])
            guard let octet = DER.read(rest, at: 0), octet.tag == 0x04,
                  let seq = DER.read(rest, at: octet.content.lowerBound), seq.tag == 0x30,
                  let ip = DER.read(rest, at: seq.content.lowerBound), ip.tag == 0x87, ip.content.count == 4 else { return nil }
            return Array(rest[ip.content])
        }
        return nil
    }

    /// "192.168.1.20" → 4 bytes; nil for anything that isn't a dotted IPv4 address.
    public static func ipv4Bytes(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0.isASCII && $0.isNumber }), let v = UInt8(p) else { return nil }
            out.append(v)
        }
        return out
    }
}
