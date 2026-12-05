import Foundation

/// DESKTOP2 "Send a file to the phone" (PRODUCT.md 2026-11-19, user decision): the desktop browser
/// sends ONE file to the phone, which opens it in its normal import preview. Nothing is saved until
/// the user confirms on the phone. Pure here (bytes and headers in, a decision out); the app drives
/// the preview. The real gates are the session cookie + `X-CSRF-Token` (the router enforces them for
/// every POST); Origin / Sec-Fetch-Site stay defence-in-depth only.
public enum DesktopUpload {
    /// The ONE upload route.
    public static let path = "/api/import"
    /// 5 MB (user decision 2026-11-19). Below `ImportReader.maxBytes` (20 MB) so a legal upload is
    /// never rejected on size by the reader; the HTTP layer enforces this cap independently.
    public static let maxBodyBytes = 5 * 1024 * 1024
    /// One raw body only. No multipart, no chunked (the parser refuses those already).
    public static let contentType = "application/octet-stream"

    /// The fixed allowlist of formats the phone already imports. The browser DECLARES one (a query
    /// parameter); an unknown value is refused. `backup.json` / restore is deliberately NOT on the
    /// list — and a renamed backup is still refused by the phone's import detector, so restore is
    /// refused by both the allowlist and the detector.
    public enum Format: String, CaseIterable, Sendable {
        case bankCSV = "bank-csv"
        case ofx, qfx, qif
        case xlsx
        case budgets
        case values
        case positions

        /// A safe extension for a fallback name when the browser sends none, so the phone's detector
        /// reads the right kind. The filename is never used as a path.
        var defaultExtension: String {
            switch self {
            case .bankCSV, .budgets, .values, .positions: return "csv"
            case .ofx: return "ofx"
            case .qfx: return "qfx"
            case .qif: return "qif"
            case .xlsx: return "xlsx"
            }
        }
    }

    /// One decoded upload: the declared format, a display-only filename, and the raw bytes.
    public struct Request: Sendable {
        public var format: Format
        /// A display label ONLY — sanitised, never used as a filesystem path.
        public var fileName: String
        public var data: [UInt8]
        public init(format: Format, fileName: String, data: [UInt8]) {
            self.format = format
            self.fileName = fileName
            self.data = data
        }
    }

    public enum DecodeError: Error, Hashable, Sendable {
        case unknownFormat
        case empty
        public var message: String {
            switch self {
            case .unknownFormat: return "This kind of file can't be sent from the browser."
            case .empty: return "The file is empty."
            }
        }
    }

    /// Builds the request from the query (`format`, `name`) and the raw body (the file's bytes, one
    /// `application/octet-stream`). Reads nothing but its arguments.
    public static func decode(query: [String: String], body: [UInt8]) -> Result<Request, DecodeError> {
        guard let raw = query["format"], let format = Format(rawValue: raw) else { return .failure(.unknownFormat) }
        guard !body.isEmpty else { return .failure(.empty) }
        return .success(Request(format: format, fileName: sanitizedFileName(query["name"], format: format), data: body))
    }

    /// A display label from the browser's filename: last path component only (whatever separator),
    /// no control bytes, trimmed, no leading dots (never a hidden / dotfile name), capped at 120
    /// characters. An empty / missing name becomes "upload.<ext>" so the detector still reads the kind.
    public static func sanitizedFileName(_ raw: String?, format: Format) -> String {
        var name = raw ?? ""
        if let separator = name.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            name = String(name[name.index(after: separator)...])
        }
        // Drop C0 / DEL controls and every Unicode format (Cf) scalar — the bidi / RTL-override
        // controls (U+202A–202E, U+2066–2069, U+200E/200F, …) that could spoof the label shown in the
        // phone's preview header.
        name = String(String.UnicodeScalarView(name.unicodeScalars.filter {
            $0 >= " " && $0 != "\u{7F}" && $0.properties.generalCategory != .format
        }))
        name = name.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        name = String(name.prefix(120))
        return name.isEmpty ? "upload.\(format.defaultExtension)" : name
    }

    /// The parser's body-limit resolver decision (DESKTOP2, pure): 5 MB only for the upload path when
    /// the request carries the current session cookie + CSRF; everything else stays `defaultLimit`
    /// (32 KB). `isAuthorized` is the only place auth reaches the parser, kept as an injected closure
    /// so the parser stays pure.
    public static func bodyLimit(path: String, headers: [HTTPHeader], defaultLimit: Int,
                                 isAuthorized: (_ cookie: String?, _ csrf: String?) -> Bool) -> Int {
        guard path == Self.path else { return defaultLimit }
        let probe = HTTPRequest(method: "POST", target: path, headers: headers)
        guard isAuthorized(probe.cookies[DesktopRouter.cookieName], probe.header(DesktopRouter.csrfHeader)) else { return defaultLimit }
        return maxBodyBytes
    }
}

/// The result of handing one upload to the phone (DESKTOP2). Decided at request time so the browser
/// gets a definite answer; the upload is never queued.
public enum DesktopImportOutcome: Hashable, Sendable {
    /// The preview is opening on the phone — nothing is saved until the user confirms there (200).
    case sent(message: String)
    /// App Lock is engaged on the phone (423).
    case locked
    /// A restore / import / erase is running — `DataOperationGate` is held (503).
    case busy
    /// An import preview is already open on the phone (409).
    case alreadyOpen
    /// The declared format is not on the allowlist, or the body is empty (422).
    case refused(message: String)
}

/// A thread-safe view of the current session's cookie + CSRF tokens (DESKTOP2). The server parses
/// requests off the main queue, but the session lives on the main actor; the app updates this
/// snapshot on the main actor whenever the session changes, and the parser's body-limit resolver
/// reads it to decide the 5 MB upload limit without touching the main-only `DesktopAuth`.
public final class DesktopSessionSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var token: [UInt8] = []
    private var csrf: [UInt8] = []

    public init() {}

    public func set(token: [UInt8], csrf: [UInt8]) {
        lock.lock(); self.token = token; self.csrf = csrf; lock.unlock()
    }

    public func clear() { set(token: [], csrf: []) }

    /// A request's cookie value and CSRF header both match the current session (constant-time). An
    /// empty snapshot (no session) never matches.
    public func authorizes(cookie cookieValue: String?, csrf csrfHeader: String?) -> Bool {
        lock.lock(); let t = token, c = csrf; lock.unlock()
        guard !t.isEmpty, !c.isEmpty,
              let cookieValue, let ck = DesktopAuth.unhex(cookieValue), DesktopAuth.constantTimeEquals(ck, t),
              let csrfHeader, let ch = DesktopAuth.unhex(csrfHeader), DesktopAuth.constantTimeEquals(ch, c)
        else { return false }
        return true
    }
}
