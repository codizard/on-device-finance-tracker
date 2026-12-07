import Foundation

/// Where the router gets data. The app implements it on SwiftData: the read functions use a fresh
/// context that is never saved; `addTransaction` is the ONE write (through `TransactionEditing`).
/// The router calls these only AFTER every check passed (Host, session, CSRF on POST).
public protocol DesktopDataSource: AnyObject {
    func dashboard() throws -> DesktopDashboard
    func transactions(query: [String: String]) throws -> DesktopTransactionList
    func accounts() throws -> DesktopAccountList
    func budgets(query: [String: String]) throws -> DesktopBudgetList
    func formOptions() throws -> DesktopFormOptions
    /// DESKTOP1.1: the report views the page offers (Me & partner only with a partner name).
    func reportIndex() throws -> DesktopReportIndex
    /// DESKTOP1.1: one read-only report (`DesktopReports`); nil → 404 (Me & partner without a partner name).
    func report(_ kind: DesktopReports.Kind, query: [String: String]) throws -> DesktopReport?
    func addTransaction(_ request: DesktopAddTransaction) -> DesktopAddOutcome
    /// DESKTOP2: hand ONE uploaded file to the phone's import preview. Writes nothing itself — the
    /// phone shows the preview and only the user's confirm there writes, through the existing import
    /// path. Decided at request time (App Lock / gate / an import already open → a definite status).
    func importUpload(_ request: DesktopUpload.Request) -> DesktopImportOutcome
}

/// What happened that the phone shows or acts on.
public enum DesktopEvent: Hashable, Sendable {
    case paired(client: String)
    /// The 5th wrong code: stop the server now.
    case tooManyAttempts
    case wrongCode(attemptsLeft: Int)
    case signedOut
    case added
}

/// The server's whole request policy (DESKTOP1). Pure; the app's listener hands it every parsed
/// request and writes back the response. Order of checks — none of them reads data:
/// 1. rate limit (requests per minute) → 429 — two windows: requests carrying the valid session cookie,
///    and all others, so a LAN peer's flood can't 429 the paired browser (Guardrails review)
/// 2. `Host` must be exactly "<ip>:<port>" (DNS rebinding) → 421
/// 3. method GET / POST only → 405
/// 4. POST: `Origin` (when sent) must be the page's own origin, `Sec-Fetch-Site` (when sent)
///    `same-origin`, `Content-Type` JSON → 403 / 415
/// 5. static page files (no data in them) and `POST /api/pair` are the only answers without a session
/// 6. every other `/api/…` needs the session cookie → 401, and a POST the CSRF header → 403
/// Every response carries `no-store`, a strict CSP, `X-Frame-Options: DENY`, `no-referrer`, `nosniff`.
public final class DesktopRouter {
    public struct Asset: Hashable, Sendable {
        public var contentType: String
        public var body: [UInt8]
        public init(contentType: String, body: [UInt8]) {
            self.contentType = contentType
            self.body = body
        }
    }

    public struct Config {
        /// Exactly what the browser sends in `Host`: "192.168.1.20:52814".
        public var host: String
        /// The page's origin as browsers send it in `Origin` (the scheme, "://", then `host`). The
        /// app builds it (FinanceCore never spells a URL scheme).
        public var origin: String
        /// Path → file. Only these paths are served without a session; they hold no data.
        public var assets: [String: Asset]
        public var requestsPerMinute: Int

        public init(host: String, origin: String, assets: [String: Asset], requestsPerMinute: Int = DesktopRouter.defaultRequestsPerMinute) {
            self.host = host
            self.origin = origin
            self.assets = assets
            self.requestsPerMinute = requestsPerMinute
        }
    }

    public static let defaultRequestsPerMinute = 240
    public static let cookieName = "__Host-ftsession"
    public static let csrfHeader = "x-csrf-token"
    public static let securityHeaders: [HTTPHeader] = [
        HTTPHeader(name: "Cache-Control", value: "no-store"),
        HTTPHeader(name: "Pragma", value: "no-cache"),
        HTTPHeader(name: "Content-Security-Policy",
                   value: "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; "
                       + "font-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"),
        HTTPHeader(name: "X-Frame-Options", value: "DENY"),
        HTTPHeader(name: "Referrer-Policy", value: "no-referrer"),
        HTTPHeader(name: "X-Content-Type-Options", value: "nosniff"),
        HTTPHeader(name: "Cross-Origin-Opener-Policy", value: "same-origin"),
        HTTPHeader(name: "Cross-Origin-Resource-Policy", value: "same-origin"),
        HTTPHeader(name: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=(), interest-cohort=()"),
    ]

    public let config: Config
    public let auth: DesktopAuth
    private weak var data: DesktopDataSource?
    private let now: () -> Date
    /// One fixed one-minute window per kind of request: with the valid session, and without.
    private struct Window { var start: Date; var count = 0 }
    private var sessionWindow: Window
    private var openWindow: Window

    public init(config: Config, auth: DesktopAuth, data: DesktopDataSource, now: @escaping () -> Date) {
        self.config = config
        self.auth = auth
        self.data = data
        self.now = now
        let t = now()
        self.sessionWindow = Window(start: t)
        self.openWindow = Window(start: t)
    }

    public struct Result {
        public var response: HTTPResponse
        public var event: DesktopEvent?
        /// The request carried the valid session and was answered (a page file or an `/api/…` route):
        /// only these keep the server from its idle stop (Guardrails review — a request without a
        /// session, e.g. a LAN peer, never keeps it running).
        public var isSessionActivity = false

        init(response: HTTPResponse, event: DesktopEvent?, isSessionActivity: Bool = false) {
            self.response = response
            self.event = event
            self.isSessionActivity = isSessionActivity
        }
    }

    /// The paths that need a session (for the "no data without a session" tests and docs).
    public static let sessionPaths: [(method: String, path: String)] = [
        ("GET", "/api/session"), ("GET", "/api/dashboard"), ("GET", "/api/transactions"), ("GET", "/api/accounts"),
        ("GET", "/api/budgets"), ("GET", "/api/form"), ("POST", "/api/transactions"), ("POST", "/api/signout"),
        // DESKTOP2 "Send a file to the phone": a session POST, CSRF required (handled in step 6).
        ("POST", DesktopUpload.path),
        // DESKTOP1.1 "Reports in the browser": read-only GETs, same checks, same session.
        ("GET", DesktopReports.indexPath),
    ] + DesktopReports.Kind.allCases.map { ("GET", $0.path) }

    public func handle(_ request: HTTPRequest) -> Result {
        // 1. Rate limit: a fixed one-minute window — the session's own, and one for everything else.
        let hasSession = auth.session(forCookie: request.cookies[Self.cookieName]) != nil
        let t = now()
        func count(_ w: inout Window) -> Bool {
            if t.timeIntervalSince(w.start) >= 60 || t < w.start { w = Window(start: t) }
            w.count += 1
            return w.count <= config.requestsPerMinute
        }
        let allowed = hasSession ? count(&sessionWindow) : count(&openWindow)
        guard allowed else {
            return Result(response: error(429, "Too many requests. Wait a minute and reload."), event: nil)
        }
        // 2. Host, exactly (DNS rebinding: a page on another name resolving to this IP is refused).
        guard request.header("host") == config.host else {
            return Result(response: error(421, "Wrong address. Type the address shown on your iPhone."), event: nil)
        }
        // 3. Methods.
        guard request.method == "GET" || request.method == "POST" else {
            var r = error(405, "Not allowed.")
            r.headers.append(HTTPHeader(name: "Allow", value: "GET, POST"))
            return Result(response: r, event: nil)
        }
        // 4. Cross-site POSTs.
        if request.method == "POST" {
            if let origin = request.header("origin"), origin != config.origin {
                return Result(response: error(403, "Refused: the request didn't come from this page."), event: nil)
            }
            if let site = request.header("sec-fetch-site"), site != "same-origin" {
                return Result(response: error(403, "Refused: the request didn't come from this page."), event: nil)
            }
            // DESKTOP2: the upload path is exempt from the JSON-only gate — its content type (one
            // application/octet-stream body, no multipart) is checked in `upload(...)`, AFTER the
            // session check, so an unauthenticated upload is refused by the session (401), never
            // answered about its body before then.
            if request.path != DesktopUpload.path {
                let type = (request.header("content-type") ?? "").lowercased()
                guard type.hasPrefix("application/json") else {
                    return Result(response: error(415, "Refused: expected JSON."), event: nil)
                }
            }
        }

        // 5. No-session answers: the page files (no data) and pairing.
        if request.method == "GET", let asset = config.assets[request.path] {
            return Result(response: secured(HTTPResponse(status: 200, headers: [HTTPHeader(name: "Content-Type", value: asset.contentType)],
                                                         body: asset.body)), event: nil, isSessionActivity: hasSession)
        }
        if request.path == "/api/pair" {
            guard request.method == "POST" else { return Result(response: error(405, "Not allowed."), event: nil) }
            return pair(request)
        }
        guard request.path.hasPrefix("/api/") else {
            return Result(response: error(404, "Not found."), event: nil)
        }

        // 6. Everything else needs the session (and a POST the CSRF token).
        guard let session = auth.session(forCookie: request.cookies[Self.cookieName]) else {
            return Result(response: error(401, "Not paired. Pair this browser with the code on your iPhone."), event: nil)
        }
        if request.method == "POST", !auth.csrfMatches(request.header(Self.csrfHeader)) {
            return Result(response: error(403, "Refused: missing or wrong page token. Reload the page."), event: nil)
        }
        return Result(response: route(request, session: session), event: eventAfter(request), isSessionActivity: true)
    }

    private func eventAfter(_ request: HTTPRequest) -> DesktopEvent? {
        if request.method == "POST", request.path == "/api/signout" { return .signedOut }
        return nil
    }

    private func route(_ request: HTTPRequest, session: DesktopAuth.Session) -> HTTPResponse {
        guard let data else { return error(503, "My Private Tally is stopping.") }
        do {
            switch (request.method, request.path) {
            case ("GET", "/api/session"):
                return json(200, ["csrf": session.csrfHex, "client": session.client])
            case ("GET", "/api/dashboard"):
                return json(200, try data.dashboard())
            case ("GET", "/api/transactions"):
                return json(200, try data.transactions(query: request.query))
            case ("GET", "/api/accounts"):
                return json(200, try data.accounts())
            case ("GET", "/api/budgets"):
                return json(200, try data.budgets(query: request.query))
            case ("GET", "/api/form"):
                return json(200, try data.formOptions())
            case ("GET", DesktopReports.indexPath):
                return json(200, try data.reportIndex())
            case ("GET", let path) where path.hasPrefix(DesktopReports.indexPath + "/"):
                guard let kind = DesktopReports.Kind(rawValue: String(path.dropFirst(DesktopReports.indexPath.count + 1))) else {
                    return error(404, "Not found.")
                }
                guard let report = try data.report(kind, query: request.query) else {
                    return error(404, "This report needs a partner name. Set it in My Private Tally's Settings on your iPhone.")
                }
                return json(200, report)
            case ("POST", "/api/transactions"):
                return add(request, data: data)
            case ("POST", DesktopUpload.path):
                return upload(request, data: data)
            case ("POST", "/api/signout"):
                auth.disconnect()
                var r = json(200, ["signedOut": "true"])
                r.headers.append(HTTPHeader(name: "Set-Cookie", value: "\(Self.cookieName)=; Max-Age=0; HttpOnly; Secure; SameSite=Strict; Path=/"))
                return r
            default:
                return error(Self.sessionPaths.contains { $0.path == request.path } ? 405 : 404, "Not found.")
            }
        } catch {
            return self.error(500, "Couldn't read your data. Try again.")
        }
    }

    private func pair(_ request: HTTPRequest) -> Result {
        struct Body: Decodable { var code: String }
        guard let body = try? JSONDecoder().decode(Body.self, from: Data(request.body)) else {
            return Result(response: error(400, "Enter the 8-digit code."), event: nil)
        }
        let client = DesktopAuth.clientSummary(userAgent: request.header("user-agent"))
        switch auth.pair(code: body.code, client: client) {
        case .paired(let session):
            var r = json(200, ["csrf": session.csrfHex, "client": session.client])
            r.headers.append(HTTPHeader(name: "Set-Cookie",
                                        value: "\(Self.cookieName)=\(session.tokenHex); HttpOnly; Secure; SameSite=Strict; Path=/"))
            return Result(response: r, event: .paired(client: client))
        case .wrong(let left):
            return Result(response: error(403, left == 1 ? "Wrong code. 1 try left." : "Wrong code. \(left) tries left."),
                          event: .wrongCode(attemptsLeft: left))
        case .tooManyAttempts:
            return Result(response: error(403, "Too many wrong codes. Open on Desktop stopped on your iPhone."), event: .tooManyAttempts)
        case .expired:
            return Result(response: error(410, "That code expired. Tap New Code on your iPhone."), event: nil)
        case .noCode:
            return Result(response: error(410, "No code is showing. Tap New Code on your iPhone."), event: nil)
        case .alreadyConnected:
            return Result(response: error(409, "Another browser is connected. Disconnect it on your iPhone first."), event: nil)
        }
    }

    private func add(_ request: HTTPRequest, data: DesktopDataSource) -> HTTPResponse {
        let parsed: DesktopAddTransaction
        switch DesktopAddTransaction.decode(request.body) {
        case .failure(let e): return error(422, e.message)
        case .success(let value): parsed = value
        }
        switch data.addTransaction(parsed) {
        case .saved(let id, let message): return json(201, ["id": id.uuidString, "message": message])
        case .duplicate(let message): return json(409, ["duplicate": message, "error": message])
        case .invalid(let message): return error(422, message)
        case .locked: return error(423, "My Private Tally is locked. Unlock it on your iPhone, then try again.")
        case .busy: return error(503, "My Private Tally is busy with a restore or import. Try again in a moment.")
        case .failed(let message): return error(500, message)
        }
    }

    /// DESKTOP2: one uploaded file → the phone's import preview. The declared format is checked
    /// against the allowlist here; a renamed backup declared as an allowed format is still refused by
    /// the phone's detector in the preview. Writes nothing; the browser gets a definite status.
    private func upload(_ request: HTTPRequest, data: DesktopDataSource) -> HTTPResponse {
        // One raw body only (no multipart, no chunked). Checked here, after the session + CSRF gates.
        guard (request.header("content-type") ?? "").lowercased().hasPrefix(DesktopUpload.contentType) else {
            return error(415, "Refused: send the file as one application/octet-stream body.")
        }
        let parsed: DesktopUpload.Request
        switch DesktopUpload.decode(query: request.query, body: request.body) {
        case .failure(let e): return error(422, e.message)
        case .success(let value): parsed = value
        }
        switch data.importUpload(parsed) {
        case .sent(let message): return json(200, ["message": message])
        case .locked: return error(423, "My Private Tally is locked. Unlock it on your iPhone, then send the file again.")
        case .busy: return error(503, "My Private Tally is busy with a restore or import. Try again in a moment.")
        case .alreadyOpen: return error(409, "An import is already open on your iPhone. Finish or cancel it, then send the file again.")
        case .refused(let message): return error(422, message)
        }
    }

    // MARK: Responses

    func secured(_ response: HTTPResponse) -> HTTPResponse {
        var r = response
        r.headers = Self.securityHeaders + r.headers
        return r
    }

    func json<T: Encodable>(_ status: Int, _ value: T) -> HTTPResponse {
        secured(HTTPResponse(status: status, headers: [HTTPHeader(name: "Content-Type", value: "application/json; charset=utf-8")],
                             body: DesktopViews.encode(value)))
    }

    func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(status, ["error": message])
    }

    /// For a request that never parsed (no routing at all): the parser's status, closing.
    public static func parseFailure(_ error: HTTPParseError) -> HTTPResponse {
        var r = HTTPResponse(status: error.status, headers: [HTTPHeader(name: "Content-Type", value: "application/json; charset=utf-8")],
                             body: DesktopViews.encode(["error": "Bad request."]))
        r.headers = securityHeaders + r.headers
        return r
    }
}

/// When the server stops by itself (DESKTOP1: off by default, foreground only). Pure, clock injected.
public struct DesktopLifecycle: Hashable, Sendable {
    /// 10 minutes without a request.
    public static let idleLimit: TimeInterval = 600

    public enum StopReason: Hashable, Sendable {
        case user
        case left
        case background
        case deviceLocked
        case appLocked
        case idle
        case tooManyAttempts
        case wifiLost
        case failed(String)

        /// What the phone says after it stopped.
        public var message: String {
            switch self {
            case .user: return "Stopped."
            case .left: return "Stopped when you left this screen."
            case .background: return "Stopped when you left My Private Tally."
            case .deviceLocked: return "Stopped when your iPhone locked."
            case .appLocked: return "Stopped when My Private Tally locked."
            case .idle: return "Stopped after 10 minutes without use."
            case .tooManyAttempts: return "Stopped: a browser typed 5 wrong codes. If that wasn't you, someone on this Wi-Fi tried to connect."
            case .wifiLost: return "Stopped: this iPhone left the Wi-Fi network."
            case .failed(let why): return "Couldn't start: \(why)"
            }
        }
    }

    public enum ScenePhase: Hashable, Sendable { case active, inactive, background }

    public private(set) var lastActivity: Date

    public init(startedAt: Date) {
        lastActivity = startedAt
    }

    public mutating func noteActivity(at date: Date) {
        if date > lastActivity { lastActivity = date }
    }

    /// The server's use of `noteActivity`: only a request answered with the valid session counts
    /// (`DesktopRouter.Result.isSessionActivity`); requests without one never keep the server running.
    public mutating func note(_ result: DesktopRouter.Result, at date: Date) {
        if result.isSessionActivity { noteActivity(at: date) }
    }

    /// `.idle` once `idleLimit` passed since the last session request (or the start).
    public func idleStop(at now: Date) -> StopReason? {
        now.timeIntervalSince(lastActivity) >= Self.idleLimit ? .idle : nil
    }

    /// Any phase but active stops the server (inactive covers the lock button, Control Center pulled
    /// down and the app switcher; the server is never left running behind them).
    public static func stopReason(for phase: ScenePhase) -> StopReason? {
        switch phase {
        case .active: return nil
        case .inactive: return .background
        case .background: return .background
        }
    }
}
