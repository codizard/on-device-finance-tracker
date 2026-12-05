import Foundation

// DESKTOP1 "Open on desktop": the minimal HTTP/1.1 the app's own Wi-Fi server speaks. Pure (bytes in,
// bytes out) so it is fuzz-tested here on Linux; the app feeds it from Network.framework. Deliberately
// small: a request line, headers and a Content-Length body. No chunked uploads, no trailers, no
// obsolete line folding, no absolute-form targets, no upgrades. Anything outside that is refused.

/// One header as received. `name` is lower-cased (HTTP header names are case-insensitive).
public struct HTTPHeader: Hashable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name.lowercased()
        self.value = value
    }
}

/// A complete, parsed request.
public struct HTTPRequest: Hashable, Sendable {
    /// "GET", "POST", … (an RFC 9110 token, as sent; methods are case-sensitive).
    public var method: String
    /// The raw origin-form target, e.g. "/api/transactions?month=2026-11".
    public var target: String
    /// The target's path, e.g. "/api/transactions" (not percent-decoded: routes match it exactly).
    public var path: String
    /// Query parameters, percent-decoded ("+" is a space). A repeated name keeps the first value; a
    /// parameter whose encoding is invalid is dropped.
    public var query: [String: String]
    /// "HTTP/1.1" or "HTTP/1.0".
    public var version: String
    public var headers: [HTTPHeader]
    public var body: [UInt8]

    public init(method: String, target: String, version: String = "HTTP/1.1", headers: [HTTPHeader], body: [UInt8] = []) {
        self.method = method
        self.target = target
        self.version = version
        self.headers = headers
        self.body = body
        let (path, query) = HTTPRequest.split(target: target)
        self.path = path
        self.query = query
    }

    /// The first value of a header (names compare case-insensitively).
    public func header(_ name: String) -> String? {
        let key = name.lowercased()
        return headers.first { $0.name == key }?.value
    }

    /// Cookies from every `Cookie` header ("a=b; c=d"). A repeated name keeps the first value.
    public var cookies: [String: String] {
        var result: [String: String] = [:]
        for header in headers where header.name == "cookie" {
            for piece in header.value.split(separator: ";") {
                let pair = piece.trimmingCharacters(in: .whitespaces)
                guard let eq = pair.firstIndex(of: "="), eq != pair.startIndex else { continue }
                let name = String(pair[..<eq])
                var value = String(pair[pair.index(after: eq)...])
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
                if result[name] == nil { result[name] = value }
            }
        }
        return result
    }

    /// The client asked to close the connection after this request (HTTP/1.0 without keep-alive, or
    /// `Connection: close`).
    public var wantsClose: Bool {
        let tokens = headers.filter { $0.name == "connection" }
            .flatMap { $0.value.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        if tokens.contains("close") { return true }
        if version == "HTTP/1.0" { return !tokens.contains("keep-alive") }
        return false
    }

    static func split(target: String) -> (String, [String: String]) {
        guard let q = target.firstIndex(of: "?") else { return (target, [:]) }
        let path = String(target[..<q])
        var query: [String: String] = [:]
        for piece in target[target.index(after: q)...].split(separator: "&", omittingEmptySubsequences: true) {
            let parts = piece.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawName = parts.first,
                  let name = String(rawName).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
                  !name.isEmpty else { continue }
            let rawValue = parts.count > 1 ? String(parts[1]) : ""
            guard let value = rawValue.replacingOccurrences(of: "+", with: " ").removingPercentEncoding else { continue }
            if query[name] == nil { query[name] = value }
        }
        return (path, query)
    }
}

/// Why a request was refused before routing. Each maps to the status the server answers with (and
/// then closes the connection: after a framing error the rest of the stream can't be trusted).
public enum HTTPParseError: Error, Hashable, Sendable {
    case malformedRequestLine
    case unsupportedVersion
    case targetTooLong
    case malformedHeader
    case tooManyHeaders
    case headersTooLarge
    case missingHost
    case duplicateHost
    case transferEncodingNotSupported
    case invalidContentLength
    case lengthRequired
    case bodyTooLarge

    public var status: Int {
        switch self {
        case .malformedRequestLine, .malformedHeader, .missingHost, .duplicateHost, .invalidContentLength: return 400
        case .unsupportedVersion: return 505
        case .targetTooLong: return 414
        case .tooManyHeaders, .headersTooLarge: return 431
        case .transferEncodingNotSupported: return 501
        case .lengthRequired: return 411
        case .bodyTooLarge: return 413
        }
    }
}

/// Size limits (DESKTOP1: a request is at most ~48 KB; the add form's JSON is well under 4 KB).
public struct HTTPLimits: Hashable, Sendable {
    /// Request line + headers + the blank line.
    public var maxHeaderBytes: Int
    public var maxHeaderCount: Int
    public var maxTargetBytes: Int
    public var maxBodyBytes: Int

    public init(maxHeaderBytes: Int = 16 * 1024, maxHeaderCount: Int = 48, maxTargetBytes: Int = 2048,
                maxBodyBytes: Int = 32 * 1024) {
        self.maxHeaderBytes = maxHeaderBytes
        self.maxHeaderCount = maxHeaderCount
        self.maxTargetBytes = maxTargetBytes
        self.maxBodyBytes = maxBodyBytes
    }

    public static let desktop = HTTPLimits()
}

/// Incremental request parser: `append` bytes as they arrive, then call `next()` until it says
/// `.incomplete`. Bytes after a complete request stay buffered for the next one (keep-alive).
/// After `.failure` the parser is spent (every later call returns the same failure).
public struct HTTPRequestParser: Sendable {
    public enum Result: Hashable, Sendable {
        case incomplete
        case request(HTTPRequest)
        case failure(HTTPParseError)
    }

    /// Decides the body limit for ONE request from its path and headers (DESKTOP2). Kept pure: the
    /// parser never reaches into auth itself — the app passes a closure that validates the session
    /// cookie + CSRF against a thread-safe snapshot, so the 5 MB upload limit is granted only to the
    /// upload path for an authorised request, and every unauthorised or other request stays at 32 KB
    /// and is refused (413) from Content-Length before the big body is ever buffered. `nil` → every
    /// request uses `limits.maxBodyBytes` (the default everywhere, and in the fuzz tests).
    public typealias BodyLimitResolver = @Sendable (_ path: String, _ headers: [HTTPHeader]) -> Int

    public let limits: HTTPLimits
    private let bodyLimitResolver: BodyLimitResolver?
    private var buffer: [UInt8] = []
    private var failed: HTTPParseError?

    public init(limits: HTTPLimits = .desktop, bodyLimit: BodyLimitResolver? = nil) {
        self.limits = limits
        self.bodyLimitResolver = bodyLimit
    }

    /// Bytes waiting (a partial request).
    public var bufferedByteCount: Int { buffer.count }

    public mutating func append(_ bytes: [UInt8]) {
        guard failed == nil else { return }
        buffer.append(contentsOf: bytes)
    }

    public mutating func next() -> Result {
        if let failed { return .failure(failed) }
        let result = parse()
        if case .failure(let error) = result {
            failed = error
            buffer = []
        }
        return result
    }

    private static let crlfcrlf: [UInt8] = [13, 10, 13, 10]

    private mutating func parse() -> Result {
        guard let headEnd = Self.find(Self.crlfcrlf, in: buffer, limit: limits.maxHeaderBytes) else {
            // No end of headers yet: refuse as soon as it can no longer fit.
            if buffer.count >= limits.maxHeaderBytes { return .failure(.headersTooLarge) }
            // A bare LF or a NUL can never become valid; fail early on obvious garbage.
            if let bad = Self.earlyGarbage(buffer) { return .failure(bad) }
            return .incomplete
        }
        let head = Array(buffer[..<headEnd])
        let bodyStart = headEnd + 4
        let lines = Self.splitLines(head)
        guard let requestLine = lines.first else { return .failure(.malformedRequestLine) }

        // Request line: METHOD SP origin-form SP HTTP/1.x — exactly two spaces.
        let parts = requestLine.split(separator: 0x20, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return .failure(.malformedRequestLine) }
        let methodBytes = Array(parts[0]), targetBytes = Array(parts[1]), versionBytes = Array(parts[2])
        guard !methodBytes.isEmpty, methodBytes.count <= 16, methodBytes.allSatisfy(Self.isTokenChar) else {
            return .failure(.malformedRequestLine)
        }
        guard targetBytes.count <= limits.maxTargetBytes else { return .failure(.targetTooLong) }
        guard targetBytes.first == UInt8(ascii: "/"), targetBytes.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }) else {
            return .failure(.malformedRequestLine)
        }
        let version = String(decoding: versionBytes, as: UTF8.self)
        guard versionBytes.count == 8, version.hasPrefix("HTTP/") else { return .failure(.malformedRequestLine) }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else { return .failure(.unsupportedVersion) }

        // Headers: token ":" OWS value OWS. No obs-fold, no control characters except HTAB.
        var headers: [HTTPHeader] = []
        for line in lines.dropFirst() {
            guard headers.count < limits.maxHeaderCount else { return .failure(.tooManyHeaders) }
            guard let colon = line.firstIndex(of: UInt8(ascii: ":")), colon > 0 else { return .failure(.malformedHeader) }
            let nameBytes = Array(line[..<colon])
            guard nameBytes.allSatisfy(Self.isTokenChar) else { return .failure(.malformedHeader) }
            var valueBytes = Array(line[(colon + 1)...])
            guard valueBytes.allSatisfy({ $0 == 0x09 || ($0 >= 0x20 && $0 != 0x7F) }) else { return .failure(.malformedHeader) }
            while let f = valueBytes.first, f == 0x20 || f == 0x09 { valueBytes.removeFirst() }
            while let l = valueBytes.last, l == 0x20 || l == 0x09 { valueBytes.removeLast() }
            // Header values are ASCII in practice; other bytes are kept as Latin-1-ish replacement.
            let value = String(decoding: valueBytes, as: UTF8.self)
            headers.append(HTTPHeader(name: String(decoding: nameBytes, as: UTF8.self), value: value))
        }

        let hosts = headers.filter { $0.name == "host" }
        if hosts.count > 1 { return .failure(.duplicateHost) }
        if version == "HTTP/1.1", hosts.isEmpty { return .failure(.missingHost) }
        if headers.contains(where: { $0.name == "transfer-encoding" }) { return .failure(.transferEncodingNotSupported) }

        let lengths = headers.filter { $0.name == "content-length" }
        var bodyLength = 0
        if lengths.count > 1 { return .failure(.invalidContentLength) }
        // The body limit is decided from the path and headers (DESKTOP2): the request line and every
        // header are already parsed, so this is still before any body byte is read.
        let maxBody = bodyLimitResolver.map { $0(HTTPRequest.split(target: String(decoding: targetBytes, as: UTF8.self)).0, headers) }
            ?? limits.maxBodyBytes
        if let length = lengths.first {
            let digits = Array(length.value.utf8)
            guard !digits.isEmpty, digits.count <= 9, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                  let n = Int(length.value) else { return .failure(.invalidContentLength) }
            guard n <= maxBody else { return .failure(.bodyTooLarge) }
            bodyLength = n
        } else if String(decoding: methodBytes, as: UTF8.self) == "POST" {
            return .failure(.lengthRequired)
        }

        guard buffer.count >= bodyStart + bodyLength else { return .incomplete }
        let body = Array(buffer[bodyStart..<(bodyStart + bodyLength)])
        buffer.removeFirst(bodyStart + bodyLength)
        return .request(HTTPRequest(method: String(decoding: methodBytes, as: UTF8.self),
                                    target: String(decoding: targetBytes, as: UTF8.self),
                                    version: version, headers: headers, body: body))
    }

    /// RFC 9110 tchar.
    static func isTokenChar(_ b: UInt8) -> Bool {
        switch b {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
        case UInt8(ascii: "!"), UInt8(ascii: "#"), UInt8(ascii: "$"), UInt8(ascii: "%"), UInt8(ascii: "&"),
             UInt8(ascii: "'"), UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."),
             UInt8(ascii: "^"), UInt8(ascii: "_"), UInt8(ascii: "`"), UInt8(ascii: "|"), UInt8(ascii: "~"):
            return true
        default: return false
        }
    }

    /// Splits the head on CRLF. A bare CR or LF inside a line makes the line invalid (it is kept and
    /// fails the token/value checks, so it is never silently accepted).
    static func splitLines(_ head: [UInt8]) -> [[UInt8]] {
        var lines: [[UInt8]] = []
        var current: [UInt8] = []
        var i = 0
        while i < head.count {
            if head[i] == 13, i + 1 < head.count, head[i + 1] == 10 {
                lines.append(current)
                current = []
                i += 2
            } else {
                current.append(head[i])
                i += 1
            }
        }
        lines.append(current)
        return lines
    }

    static func earlyGarbage(_ buffer: [UInt8]) -> HTTPParseError? {
        for (i, b) in buffer.enumerated() {
            if b == 0 { return .malformedRequestLine }
            if b == 10, i == 0 || buffer[i - 1] != 13 { return .malformedRequestLine }
        }
        return nil
    }

    static func find(_ needle: [UInt8], in haystack: [UInt8], limit: Int) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        let last = min(haystack.count - needle.count, limit)
        var i = 0
        while i <= last {
            if haystack[i] == needle[0], haystack[i + 1] == needle[1], haystack[i + 2] == needle[2], haystack[i + 3] == needle[3] {
                return i
            }
            i += 1
        }
        return nil
    }
}

/// A response. `serialized` adds Content-Length and Connection; security headers come from
/// `DesktopRouter` (every response it makes carries them).
public struct HTTPResponse: Hashable, Sendable {
    public var status: Int
    public var headers: [HTTPHeader]
    public var body: [UInt8]

    public init(status: Int, headers: [HTTPHeader] = [], body: [UInt8] = []) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        let key = name.lowercased()
        return headers.first { $0.name == key }?.value
    }

    public static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 410: return "Gone"
        case 411: return "Length Required"
        case 413: return "Content Too Large"
        case 414: return "URI Too Long"
        case 415: return "Unsupported Media Type"
        case 421: return "Misdirected Request"
        case 422: return "Unprocessable Content"
        case 423: return "Locked"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 501: return "Not Implemented"
        case 503: return "Service Unavailable"
        case 505: return "HTTP Version Not Supported"
        default: return "Status"
        }
    }

    /// The bytes on the wire. Header names are written in lower case (valid HTTP/1.1).
    public func serialized(close: Bool) -> [UInt8] {
        var head = "HTTP/1.1 \(status) \(HTTPResponse.reason(status))\r\n"
        for h in headers where h.name != "content-length" && h.name != "connection" {
            // Never let a value break the framing.
            let safe = String(String.UnicodeScalarView(h.value.unicodeScalars.filter { $0 != "\r" && $0 != "\n" }))
            head += "\(h.name): \(safe)\r\n"
        }
        head += "content-length: \(body.count)\r\n"
        head += "connection: \(close ? "close" : "keep-alive")\r\n\r\n"
        return Array(head.utf8) + body
    }
}
