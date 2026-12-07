import XCTest
@testable import FinanceCore

// DESKTOP1 "Open on desktop" core: the HTTP parser (fuzz), pairing / session, the router's request
// policy (no data without a session on every endpoint, Host, CSRF), the lifecycle, the DER encoder
// and the JSON. Names used by scripts/verify.sh CORE_GUARDRAILS — rename there too.

private typealias LCG = ImportFuzzAndPerformanceTests.LCG

private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

final class HTTPParserTests: XCTestCase {
    private func parse(_ s: String, limits: HTTPLimits = .desktop) -> HTTPRequestParser.Result {
        var p = HTTPRequestParser(limits: limits)
        p.append(bytes(s))
        return p.next()
    }

    func testSimpleGetAndQuery() {
        guard case .request(let r) = parse("GET /api/transactions?month=2026-11&q=caf%C3%A9+bar&q=second HTTP/1.1\r\nHost: 10.0.0.2:5000\r\nCookie: a=1; __Host-ftsession=\"abc\"\r\n\r\n")
        else { return XCTFail() }
        XCTAssertEqual(r.method, "GET")
        XCTAssertEqual(r.path, "/api/transactions")
        XCTAssertEqual(r.query["month"], "2026-11")
        XCTAssertEqual(r.query["q"], "café bar", "first value wins, + is a space, percent-decoded")
        XCTAssertEqual(r.header("HOST"), "10.0.0.2:5000")
        XCTAssertEqual(r.cookies["__Host-ftsession"], "abc")
        XCTAssertEqual(r.cookies["a"], "1")
        XCTAssertFalse(r.wantsClose)
    }

    func testPostBodyArrivingInPiecesAndPipelining() {
        let full = "POST /api/pair HTTP/1.1\r\nHost: h\r\nContent-Length: 17\r\nContent-Type: application/json\r\n\r\n{\"code\":\"123456\"}GET / HTTP/1.1\r\nHost: h\r\nConnection: close\r\n\r\n"
        var p = HTTPRequestParser()
        var results: [HTTPRequest] = []
        for b in bytes(full) {
            p.append([b])
            while case .request(let r) = p.next() { results.append(r) }
        }
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(String(decoding: results[0].body, as: UTF8.self), "{\"code\":\"123456\"}")
        XCTAssertEqual(results[1].path, "/")
        XCTAssertTrue(results[1].wantsClose)
        XCTAssertEqual(p.bufferedByteCount, 0)
    }

    func testRefusals() {
        let cases: [(String, HTTPParseError)] = [
            ("GET / HTTP/1.1\r\n\r\n", .missingHost),
            ("GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n", .duplicateHost),
            ("GET / HTTP/2.0\r\nHost: a\r\n\r\n", .unsupportedVersion),
            ("GET  / HTTP/1.1\r\nHost: a\r\n\r\n", .malformedRequestLine),
            ("GET http://evil/ HTTP/1.1\r\nHost: a\r\n\r\n", .malformedRequestLine),
            ("GET * HTTP/1.1\r\nHost: a\r\n\r\n", .malformedRequestLine),
            ("G(T / HTTP/1.1\r\nHost: a\r\n\r\n", .malformedRequestLine),
            ("GET / HTTP/1.1\r\nHost : a\r\n\r\n", .malformedHeader),
            ("GET / HTTP/1.1\r\nHost: a\r\n folded\r\n\r\n", .malformedHeader),
            ("GET / HTTP/1.1\r\nHost: a\r\nX: a\u{1}b\r\n\r\n", .malformedHeader),
            ("GET / HTTP/1.1\nHost: a\n\n", .malformedRequestLine),
            ("POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n", .transferEncodingNotSupported),
            ("POST / HTTP/1.1\r\nHost: a\r\n\r\n", .lengthRequired),
            ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\nContent-Length: 5\r\n\r\nhello", .invalidContentLength),
            ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: -1\r\n\r\n", .invalidContentLength),
            ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 1e3\r\n\r\n", .invalidContentLength),
            ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 99999999999\r\n\r\n", .invalidContentLength),
            ("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 40000\r\n\r\n", .bodyTooLarge),
            ("GET /\(String(repeating: "a", count: 3000)) HTTP/1.1\r\nHost: a\r\n\r\n", .targetTooLong),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(parse(text), .failure(expected), text.debugDescription)
        }
        let manyHeaders = "GET / HTTP/1.1\r\nHost: a\r\n" + (0..<60).map { "X-\($0): v\r\n" }.joined() + "\r\n"
        XCTAssertEqual(parse(manyHeaders), .failure(.tooManyHeaders))
        let huge = "GET / HTTP/1.1\r\nHost: a\r\nX: " + String(repeating: "v", count: 20_000)
        XCTAssertEqual(parse(huge), .failure(.headersTooLarge), "refused before the end of headers arrives")
        XCTAssertEqual(HTTPParseError.bodyTooLarge.status, 413)
        XCTAssertEqual(HTTPParseError.tooManyHeaders.status, 431)
    }

    func testFailureIsFinalAndBufferDropped() {
        var p = HTTPRequestParser()
        p.append(bytes("BAD\r\n\r\nGET / HTTP/1.1\r\nHost: a\r\n\r\n"))
        XCTAssertEqual(p.next(), .failure(.malformedRequestLine))
        p.append(bytes("GET / HTTP/1.1\r\nHost: a\r\n\r\n"))
        XCTAssertEqual(p.next(), .failure(.malformedRequestLine))
        XCTAssertEqual(p.bufferedByteCount, 0)
    }

    func testResponseSerializationCannotBeSplit() {
        let r = HTTPResponse(status: 200, headers: [HTTPHeader(name: "X-Test", value: "a\r\nSet-Cookie: evil=1")], body: bytes("hi"))
        let text = String(decoding: r.serialized(close: true), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertFalse(text.contains("\r\nSet-Cookie"))
        XCTAssertTrue(text.contains("content-length: 2\r\nconnection: close\r\n\r\nhi"))
    }

    /// Random mutations of valid requests and random bytes: never a crash or hang, every result is
    /// one of the three outcomes, every accepted request respects the limits.
    func testFuzzNeverCrashes() {
        let seeds = [
            "GET /api/transactions?month=2026-11 HTTP/1.1\r\nHost: 192.168.1.2:50000\r\nCookie: __Host-ftsession=00\r\n\r\n",
            "POST /api/transactions HTTP/1.1\r\nHost: h\r\nContent-Type: application/json\r\nContent-Length: 12\r\n\r\n{\"amount\":1}",
            "GET / HTTP/1.0\r\n\r\n",
        ].map(bytes)
        let alphabet = bytes("\r\n :;=?&%+/GETPOSTHTTP1.0-9aZ\"{}\u{0}\u{7f}") + [0xC3, 0xA9, 0xFF]
        var rng = LCG(state: 2026_11_08_99)
        let limits = HTTPLimits(maxHeaderBytes: 2048, maxHeaderCount: 16, maxTargetBytes: 256, maxBodyBytes: 512)
        let start = Date()
        var accepted = 0
        for i in 0..<20_000 {
            var input: [UInt8]
            if i % 10 == 0 {
                input = (0..<rng.int(600)).map { _ in UInt8(rng.int(256)) }
            } else {
                input = seeds[rng.int(seeds.count)]
                for _ in 0..<(1 + rng.int(6)) {
                    switch rng.int(4) {
                    case 0 where !input.isEmpty: input[rng.int(input.count)] = alphabet[rng.int(alphabet.count)]
                    case 1: input.insert(alphabet[rng.int(alphabet.count)], at: rng.int(input.count + 1))
                    case 2 where !input.isEmpty: input.remove(at: rng.int(input.count))
                    default: input += input.prefix(rng.int(80))
                    }
                }
            }
            var p = HTTPRequestParser(limits: limits)
            // Feed in random chunks.
            var offset = 0
            var steps = 0
            while offset < input.count {
                let n = 1 + rng.int(64)
                p.append(Array(input[offset..<min(offset + n, input.count)]))
                offset += n
                loop: while true {
                    steps += 1
                    XCTAssertLessThan(steps, 10_000, "parser loops")
                    switch p.next() {
                    case .incomplete, .failure: break loop
                    case .request(let r):
                        accepted += 1
                        XCTAssertLessThanOrEqual(r.body.count, limits.maxBodyBytes)
                        XCTAssertLessThanOrEqual(r.headers.count, limits.maxHeaderCount)
                        XCTAssertTrue(r.target.hasPrefix("/"))
                    }
                }
            }
        }
        XCTAssertGreaterThan(accepted, 100, "the mutations still produce valid requests")
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
    }

    // MARK: DESKTOP2 — the body-limit resolver

    private func uploadResolver(_ snapshot: DesktopSessionSnapshot, defaultLimit: Int = HTTPLimits.desktop.maxBodyBytes)
        -> HTTPRequestParser.BodyLimitResolver {
        { path, headers in
            DesktopUpload.bodyLimit(path: path, headers: headers, defaultLimit: defaultLimit) { snapshot.authorizes(cookie: $0, csrf: $1) }
        }
    }

    /// 5 MB is granted ONLY to the upload path for a request carrying the session cookie + CSRF; every
    /// other request stays 32 KB and an over-limit Content-Length is 413 before the body is read.
    func testUploadBodyLimitResolverRaisesOnlyTheUploadPathWhenAuthorized() {
        let snapshot = DesktopSessionSnapshot()
        let token = Array(repeating: UInt8(0xA1), count: 32), csrf = Array(repeating: UInt8(0xB2), count: 32)
        snapshot.set(token: token, csrf: csrf)
        let tokenHex = DesktopAuth.hex(token), csrfHex = DesktopAuth.hex(csrf)
        let resolver = uploadResolver(snapshot)

        func head(_ path: String, length: Int, cookie: String?, csrf: String?) -> String {
            var h = "POST \(path) HTTP/1.1\r\nHost: h\r\nContent-Type: application/octet-stream\r\nContent-Length: \(length)\r\n"
            if let cookie { h += "Cookie: \(DesktopRouter.cookieName)=\(cookie)\r\n" }
            if let csrf { h += "X-CSRF-Token: \(csrf)\r\n" }
            return h + "\r\n"
        }
        func result(_ path: String, length: Int, cookie: String?, csrf: String?, bodyBytes: Int) -> HTTPRequestParser.Result {
            var p = HTTPRequestParser(limits: .desktop, bodyLimit: resolver)
            p.append(bytes(head(path, length: length, cookie: cookie, csrf: csrf)))
            if bodyBytes > 0 { p.append([UInt8](repeating: 0x2E, count: bodyBytes)) }
            return p.next()
        }
        let big = 4 * 1024 * 1024
        // Authorised upload under 5 MB → accepted (the body is buffered).
        guard case .request(let r) = result("/api/import", length: big, cookie: tokenHex, csrf: csrfHex, bodyBytes: big) else {
            return XCTFail("authorised upload under 5 MB was refused")
        }
        XCTAssertEqual(r.body.count, big)
        // Authorised, over 5 MB → 413 from Content-Length, no body read.
        XCTAssertEqual(result("/api/import", length: DesktopUpload.maxBodyBytes + 1, cookie: tokenHex, csrf: csrfHex, bodyBytes: 0),
                       .failure(.bodyTooLarge))
        XCTAssertEqual(result("/api/import", length: DesktopUpload.maxBodyBytes, cookie: tokenHex, csrf: csrfHex, bodyBytes: 0),
                       .incomplete, "exactly 5 MB is allowed (waiting for the body)")
        // Unauthorised upload (missing / wrong cookie or CSRF) stays 32 KB → a 4 MB body is 413 at once.
        for (ck, cs) in [(nil, nil), (tokenHex, nil), (nil, csrfHex), (csrfHex, tokenHex), ("00", "00")] as [(String?, String?)] {
            XCTAssertEqual(result("/api/import", length: big, cookie: ck, csrf: cs, bodyBytes: 0), .failure(.bodyTooLarge),
                           "unauthorised upload \(ck ?? "nil")/\(cs ?? "nil") must not buffer a big body")
        }
        // Every other route stays 32 KB even with the valid session; 32 KB is fine, 32 KB + 1 is 413.
        XCTAssertEqual(result("/api/transactions", length: big, cookie: tokenHex, csrf: csrfHex, bodyBytes: 0), .failure(.bodyTooLarge))
        XCTAssertEqual(result("/api/transactions", length: 32 * 1024 + 1, cookie: tokenHex, csrf: csrfHex, bodyBytes: 0),
                       .failure(.bodyTooLarge))
        // Negative control in code: the DEFAULT parser (no resolver) refuses a 5 MB upload too — the
        // resolver is what grants 5 MB.
        XCTAssertEqual(parse("POST /api/import HTTP/1.1\r\nHost: h\r\nContent-Type: application/octet-stream\r\nContent-Length: \(big)\r\n\r\n"),
                       .failure(.bodyTooLarge))
    }

    /// The fuzz loop with the resolver installed never crashes, hangs or accepts a body over 5 MB.
    func testFuzzWithUploadResolverNeverCrashes() {
        let snapshot = DesktopSessionSnapshot()
        snapshot.set(token: Array(repeating: 7, count: 32), csrf: Array(repeating: 9, count: 32))
        let resolver = uploadResolver(snapshot, defaultLimit: 512)
        let seeds = [
            "POST /api/import?format=bank-csv&name=a.csv HTTP/1.1\r\nHost: h\r\nContent-Type: application/octet-stream\r\nCookie: __Host-ftsession=07\r\nX-CSRF-Token: 09\r\nContent-Length: 4\r\n\r\nabcd",
            "GET /api/import HTTP/1.1\r\nHost: h\r\n\r\n",
            "POST /api/transactions HTTP/1.1\r\nHost: h\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}",
        ].map(bytes)
        let alphabet = bytes("\r\n :;=?&%+/GETPOSImporten-csv.0-9aZ\"{}\u{0}\u{7f}") + [0xC3, 0xA9, 0xFF]
        var rng = LCG(state: 2026_11_19_01)
        let start = Date()
        for i in 0..<6000 {
            var input = seeds[rng.int(seeds.count)]
            if i % 7 == 0 { input = (0..<rng.int(400)).map { _ in UInt8(rng.int(256)) } }
            for _ in 0..<(1 + rng.int(5)) {
                switch rng.int(4) {
                case 0 where !input.isEmpty: input[rng.int(input.count)] = alphabet[rng.int(alphabet.count)]
                case 1: input.insert(alphabet[rng.int(alphabet.count)], at: rng.int(input.count + 1))
                case 2 where !input.isEmpty: input.remove(at: rng.int(input.count))
                default: input += input.prefix(rng.int(40))
                }
            }
            var p = HTTPRequestParser(limits: HTTPLimits(maxHeaderBytes: 2048, maxHeaderCount: 16, maxTargetBytes: 256, maxBodyBytes: 512),
                                      bodyLimit: resolver)
            var offset = 0, steps = 0
            while offset < input.count {
                let n = 1 + rng.int(48)
                p.append(Array(input[offset..<min(offset + n, input.count)]))
                offset += n
                loop: while true {
                    steps += 1
                    XCTAssertLessThan(steps, 10_000, "parser loops")
                    switch p.next() {
                    case .incomplete, .failure: break loop
                    case .request(let r): XCTAssertLessThanOrEqual(r.body.count, DesktopUpload.maxBodyBytes)
                    }
                }
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 60)
    }
}

/// Deterministic "random" bytes for tests (the app uses SecRandomCopyBytes).
final class CountingRandom {
    var counter: UInt8 = 1
    var queued: [[UInt8]] = []
    func bytes(_ n: Int) -> [UInt8] {
        if !queued.isEmpty, queued[0].count == n { return queued.removeFirst() }
        defer { counter &+= 1 }
        return (0..<n).map { UInt8(truncatingIfNeeded: Int(counter) &* 31 &+ $0) }
    }
}

final class DesktopAuthTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let random = CountingRandom()
    private lazy var auth = DesktopAuth(random: { [unowned self] in self.random.bytes($0) }, now: { [unowned self] in self.clock })

    func testCodeIsEightUniformDigitsAndSingleUse() throws {
        random.queued = [[0xFF, 0xFF, 0xFF, 0xFF], [0, 0, 0, 7]] // the first draw is rejected (≥ 4.2e9)
        let code = try XCTUnwrap(auth.newCode())
        XCTAssertEqual(code.digits, "00000007")
        XCTAssertEqual(DesktopAuth.grouped(code: code.digits), "0000 0007")
        guard case .paired(let s) = auth.pair(code: "00000007", client: "Safari on Mac") else { return XCTFail() }
        XCTAssertEqual(s.token.count, 32)
        XCTAssertEqual(s.csrf.count, 32)
        XCTAssertNotEqual(s.token, s.csrf)
        XCTAssertNil(auth.code, "single use")
        auth.disconnect()
        XCTAssertEqual(auth.pair(code: "00000007", client: "x"), .noCode, "a used code never works again")
        XCTAssertNil(auth.session(forCookie: s.tokenHex), "Disconnect invalidates the token")
    }

    func testCodeExpiresAfterTwoMinutes() throws {
        let code = try XCTUnwrap(auth.newCode())
        clock += 119
        XCTAssertNotNil(auth.currentCode)
        clock += 1
        XCTAssertNil(auth.currentCode)
        XCTAssertEqual(auth.pair(code: code.digits, client: "x"), .expired)
        XCTAssertNil(auth.session)
        XCTAssertEqual(auth.wrongAttempts, 0)
    }

    func testFiveWrongAttemptsStop() throws {
        let code = try XCTUnwrap(auth.newCode())
        let wrong = code.digits == "11111111" ? "22222222" : "11111111"
        XCTAssertEqual(auth.pair(code: wrong, client: "x"), .wrong(attemptsLeft: 4))
        XCTAssertEqual(auth.pair(code: "abc", client: "x"), .wrong(attemptsLeft: 3), "garbage counts")
        XCTAssertEqual(auth.pair(code: "", client: "x"), .wrong(attemptsLeft: 2))
        XCTAssertEqual(auth.pair(code: wrong + "0", client: "x"), .wrong(attemptsLeft: 1))
        XCTAssertEqual(auth.pair(code: wrong, client: "x"), .tooManyAttempts)
        XCTAssertEqual(auth.pair(code: code.digits, client: "x"), .tooManyAttempts, "the right code no longer works")
        XCTAssertNil(auth.newCode(), "no new code after the lockout")
        XCTAssertNil(auth.session)
    }

    func testOneSessionAtATime() throws {
        let code = try XCTUnwrap(auth.newCode())
        guard case .paired(let s) = auth.pair(code: code.digits, client: "Chrome on Mac") else { return XCTFail() }
        XCTAssertNil(auth.newCode(), "no second code while connected")
        XCTAssertEqual(auth.pair(code: code.digits, client: "x"), .alreadyConnected)
        XCTAssertEqual(auth.session(forCookie: s.tokenHex), s)
        XCTAssertEqual(auth.session(forCookie: s.tokenHex.uppercased()), s)
        XCTAssertNil(auth.session(forCookie: String(s.tokenHex.dropLast()) + "0"))
        XCTAssertNil(auth.session(forCookie: "zz"))
        XCTAssertNil(auth.session(forCookie: nil))
        XCTAssertTrue(auth.csrfMatches(s.csrfHex))
        XCTAssertFalse(auth.csrfMatches(s.tokenHex), "the cookie is not the CSRF token")
        XCTAssertFalse(auth.csrfMatches(nil))
    }

    func testConstantTimeEqualsAndHex() {
        XCTAssertTrue(DesktopAuth.constantTimeEquals([1, 2, 3], [1, 2, 3]))
        XCTAssertFalse(DesktopAuth.constantTimeEquals([1, 2, 3], [1, 2, 4]))
        XCTAssertFalse(DesktopAuth.constantTimeEquals([1, 2], [1, 2, 3]))
        XCTAssertEqual(DesktopAuth.hex([0x00, 0xAB, 0xFF]), "00abff")
        XCTAssertEqual(DesktopAuth.unhex("00abFF"), [0x00, 0xAB, 0xFF])
        XCTAssertNil(DesktopAuth.unhex("0g"))
        XCTAssertNil(DesktopAuth.unhex("abc"))
        XCTAssertEqual(DesktopFingerprint.short(Array(0..<32)), "0001 0203 0405 0607")
        XCTAssertTrue(DesktopFingerprint.full(Array(0..<32)).hasPrefix("00:01:02"))
        XCTAssertEqual(DesktopAuth.clientSummary(userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"), "Safari on Mac")
        XCTAssertEqual(DesktopAuth.clientSummary(userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"), "Chrome on Windows")
        XCTAssertEqual(DesktopAuth.clientSummary(userAgent: nil), "A browser on a computer")
    }
}

/// A data source that records every call: the "no data before the check" proof.
final class SpyDataSource: DesktopDataSource {
    var calls: [String] = []
    var addOutcome: DesktopAddOutcome = .saved(id: UUID(), message: "Saved.")
    var lastAdd: DesktopAddTransaction?
    let money = DesktopMoney(1, format: { _ in "$1.00" })

    func dashboard() throws -> DesktopDashboard {
        calls.append("dashboard")
        return DesktopDashboard(month: "2026-11", monthTitle: "November 2026", spentThisMonth: money, spentLastMonthToDate: money,
                                comparisonText: "SECRET", budgets: [], netWorth: money, reviewCount: 1, isSample: false)
    }
    func transactions(query: [String: String]) throws -> DesktopTransactionList {
        calls.append("transactions")
        return DesktopTransactionList(month: "2026-11", monthTitle: "SECRET", rows: [], matching: 0, truncated: false, spent: money, received: money)
    }
    func accounts() throws -> DesktopAccountList {
        calls.append("accounts")
        return DesktopAccountList(accounts: [], netWorth: money)
    }
    func budgets(query: [String: String]) throws -> DesktopBudgetList {
        calls.append("budgets")
        return DesktopBudgetList(month: "2026-11", monthTitle: "SECRET", budgets: [], totalLimit: money, totalSpent: money)
    }
    func formOptions() throws -> DesktopFormOptions {
        calls.append("form")
        return DesktopFormOptions(accounts: [], categories: [], today: "2026-11-08", currencyCode: "USD", months: [])
    }
    func reportIndex() throws -> DesktopReportIndex {
        calls.append("reports")
        return DesktopReportIndex(reports: [.init(id: "SECRET", title: "SECRET")])
    }
    func report(_ kind: DesktopReports.Kind, query: [String: String]) throws -> DesktopReport? {
        calls.append("report:" + kind.rawValue)
        return .changes(DesktopChangesReport(month: "2026-11", monthTitle: "SECRET", lines: []))
    }
    func addTransaction(_ request: DesktopAddTransaction) -> DesktopAddOutcome {
        calls.append("add")
        lastAdd = request
        return addOutcome
    }
    var importOutcome: DesktopImportOutcome = .sent(message: "Sent — check your phone.")
    var lastUpload: DesktopUpload.Request?
    func importUpload(_ request: DesktopUpload.Request) -> DesktopImportOutcome {
        calls.append("import")
        lastUpload = request
        return importOutcome
    }
}

final class DesktopRouterTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let random = CountingRandom()
    private let spy = SpyDataSource()
    private let host = "192.168.1.20:52814"
    private lazy var origin = "https" + "://" + host
    private lazy var auth = DesktopAuth(random: { [unowned self] in self.random.bytes($0) }, now: { [unowned self] in self.clock })
    private lazy var router = DesktopRouter(
        config: .init(host: host, origin: origin, assets: [
            "/": .init(contentType: "text/html; charset=utf-8", body: bytes("<!doctype html>page")),
            "/desktop.js": .init(contentType: "text/javascript; charset=utf-8", body: bytes("js")),
        ]),
        auth: auth, data: spy, now: { [unowned self] in self.clock })

    private func request(_ method: String, _ target: String, host: String? = nil, cookie: String? = nil, csrf: String? = nil,
                         origin: String? = nil, body: String? = nil, contentType: String? = "application/json") -> HTTPRequest {
        var headers = [HTTPHeader(name: "Host", value: host ?? self.host),
                       HTTPHeader(name: "User-Agent", value: "Mozilla/5.0 (Macintosh) Version/18 Safari/605")]
        if let cookie { headers.append(HTTPHeader(name: "Cookie", value: "\(DesktopRouter.cookieName)=\(cookie)")) }
        if let csrf { headers.append(HTTPHeader(name: "X-CSRF-Token", value: csrf)) }
        if let origin { headers.append(HTTPHeader(name: "Origin", value: origin)) }
        if method == "POST", let contentType { headers.append(HTTPHeader(name: "Content-Type", value: contentType)) }
        return HTTPRequest(method: method, target: target, headers: headers, body: bytes(body ?? ""))
    }

    private func pairedSession() throws -> DesktopAuth.Session {
        let code = try XCTUnwrap(auth.newCode())
        let r = router.handle(request("POST", "/api/pair", origin: origin, body: "{\"code\":\"\(code.digits)\"}"))
        XCTAssertEqual(r.response.status, 200)
        return try XCTUnwrap(auth.session)
    }

    private static let addBody = "{\"date\":\"2026-11-08\",\"amount\":\"12.50\",\"type\":\"expense\",\"merchant\":\"Cafe\",\"accountId\":\"\(UUID().uuidString)\"}"

    func testRequestsWithoutSessionGetNoData() throws {
        _ = auth.newCode()
        let bad = try pairedSessionlessCookies()
        try checkNoData(cookies: bad)
        // Also while another browser IS paired: only its exact cookie works.
        let s = try pairedSession()
        spy.calls = []
        try checkNoData(cookies: bad + [s.csrfHex, String(s.tokenHex.dropLast(2)), s.tokenHex + "00"])
    }

    private func checkNoData(cookies bad: [String?]) throws {
        for (method, path) in DesktopRouter.sessionPaths {
            clock += 61 // a new rate-limit window per path (the limit itself is tested in testRateLimit)
            for cookie in bad {
                let r = router.handle(request(method, path + (method == "GET" ? "?month=2026-11" : ""), cookie: cookie,
                                              csrf: "00", origin: origin, body: Self.addBody))
                XCTAssertEqual(r.response.status, 401, "\(method) \(path) cookie \(cookie ?? "nil")")
                XCTAssertFalse(String(decoding: r.response.body, as: UTF8.self).contains("SECRET"))
                XCTAssertNil(r.response.header("set-cookie"))
            }
        }
        XCTAssertEqual(spy.calls, [], "no data source call before the session check")
        // The page files are served (no data in them); unknown paths are 404 without data.
        XCTAssertEqual(router.handle(request("GET", "/")).response.status, 200)
        XCTAssertEqual(router.handle(request("GET", "/nope")).response.status, 404)
        XCTAssertEqual(router.handle(request("GET", "/api/nope")).response.status, 401)
        XCTAssertEqual(spy.calls, [])
    }

    /// Cookies that must never work: none, empty, garbage, a guessed token, the CSRF token.
    private func pairedSessionlessCookies() throws -> [String?] {
        [nil, "", "zz", String(repeating: "0", count: 64), DesktopAuth.hex(Array(repeating: 1, count: 32))]
    }

    func testWrongHostRefused() throws {
        let s = try pairedSession()
        for wrong in ["evil.example:52814", "192.168.1.20", "192.168.1.20:52815", "localhost:52814", "192.168.1.20:52814.", ""] {
            let r = router.handle(request("GET", "/api/dashboard", host: wrong, cookie: s.tokenHex))
            XCTAssertEqual(r.response.status, 421, wrong)
            XCTAssertEqual(router.handle(request("GET", "/", host: wrong)).response.status, 421, "even the page")
        }
        XCTAssertEqual(spy.calls, [])
        XCTAssertEqual(router.handle(request("GET", "/api/dashboard", cookie: s.tokenHex)).response.status, 200)
        XCTAssertEqual(spy.calls, ["dashboard"])
    }

    func testPostWithoutCSRFRefused() throws {
        let s = try pairedSession()
        for csrf in [nil, "", s.tokenHex, String(repeating: "a", count: 64)] {
            let r = router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: csrf, origin: origin, body: Self.addBody))
            XCTAssertEqual(r.response.status, 403, csrf ?? "nil")
        }
        // Cross-site even with the token: another Origin, a cross-site fetch, a form post.
        var cross = request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, origin: "https://evil.example", body: Self.addBody)
        XCTAssertEqual(router.handle(cross).response.status, 403)
        cross = request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: Self.addBody)
        cross.headers.append(HTTPHeader(name: "Sec-Fetch-Site", value: "cross-site"))
        XCTAssertEqual(router.handle(cross).response.status, 403)
        let form = request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: Self.addBody,
                           contentType: "application/x-www-form-urlencoded")
        XCTAssertEqual(router.handle(form).response.status, 415)
        XCTAssertEqual(spy.calls, [], "nothing added")
        let ok = router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, origin: origin, body: Self.addBody))
        XCTAssertEqual(ok.response.status, 201)
        XCTAssertEqual(spy.calls, ["add"])
        XCTAssertEqual(spy.lastAdd?.amount, Decimal(string: "12.50"))
    }

    // MARK: DESKTOP2 — the upload route

    private func upload(_ query: String, session s: DesktopAuth.Session, body: String = "x",
                        contentType: String? = "application/octet-stream", csrf: String?? = nil) -> HTTPResponse {
        router.handle(request("POST", "/api/import" + query, cookie: s.tokenHex, csrf: csrf ?? s.csrfHex, origin: origin,
                              body: body, contentType: contentType)).response
    }

    func testUploadRequiresSessionCSRFAndOctetStream() throws {
        let s = try pairedSession()
        spy.calls = []
        let target = "/api/import?format=bank-csv&name=statement.csv"
        // No session → 401 (and no hand-off).
        XCTAssertEqual(router.handle(request("POST", target, csrf: "00", origin: origin, body: "x",
                                             contentType: "application/octet-stream")).response.status, 401)
        // Session but missing / wrong CSRF → 403.
        for wrong in [nil, "", s.tokenHex] as [String?] {
            XCTAssertEqual(upload("?format=bank-csv&name=s.csv", session: s, csrf: .some(wrong)).status, 403, wrong ?? "nil")
        }
        // JSON / multipart / form / text on the upload path → 415 (one raw octet-stream only).
        for ct in ["application/json", "multipart/form-data; boundary=x", "text/csv", "application/x-www-form-urlencoded"] {
            XCTAssertEqual(upload("?format=bank-csv&name=s.csv", session: s, contentType: ct).status, 415, ct)
        }
        XCTAssertEqual(spy.calls, [], "nothing handed over on a refused upload")
        // A well-formed octet-stream upload → 200, exactly one hand-off, the decoded request.
        let r = upload("?format=bank-csv&name=statement.csv", session: s, body: "date,amount\n12.50\n")
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(spy.calls, ["import"])
        XCTAssertEqual(spy.lastUpload?.format, .bankCSV)
        XCTAssertEqual(spy.lastUpload?.fileName, "statement.csv")
        XCTAssertEqual(spy.lastUpload.map { String(decoding: $0.data, as: UTF8.self) }, "date,amount\n12.50\n")
        XCTAssertTrue(String(decoding: r.body, as: UTF8.self).contains("check your phone"))
        // DESKTOP2 (Guardrails finding 2): the display label is the last path component with Unicode
        // bidi / RTL-override controls stripped, so a "…gpj.exe" spoof can't reach the preview header.
        XCTAssertEqual(DesktopUpload.sanitizedFileName("a/b\u{202E}gpj.exe", format: .bankCSV), "bgpj.exe")
        XCTAssertFalse(DesktopUpload.sanitizedFileName("x\u{202A}\u{202E}\u{2066}\u{2069}\u{200E}\u{200F}.csv", format: .bankCSV)
                        .unicodeScalars.contains { $0.properties.isBidiControl })
        XCTAssertEqual(DesktopUpload.sanitizedFileName("\u{202E}\u{2069}", format: .budgets), "upload.csv")
    }

    func testUploadFormatAllowlistAndRefusalStatuses() throws {
        let s = try pairedSession()
        // Unknown / missing format, and restore-by-name, → 422, nothing handed over.
        for q in ["?name=x", "?format=backup", "?format=restore", "?format=", "?format=exe&name=x"] {
            spy.calls = []
            XCTAssertEqual(upload(q, session: s).status, 422, q)
            XCTAssertEqual(spy.calls, [], q)
        }
        // Empty body → 422.
        spy.calls = []
        XCTAssertEqual(upload("?format=bank-csv", session: s, body: "").status, 422)
        XCTAssertEqual(spy.calls, [])
        // Every allowlisted format is accepted and handed over verbatim.
        for f in DesktopUpload.Format.allCases {
            spy.calls = []
            XCTAssertEqual(upload("?format=\(f.rawValue)&name=file.\(f.defaultExtension)", session: s).status, 200, f.rawValue)
            XCTAssertEqual(spy.lastUpload?.format, f)
        }
        // The refusals map to definite statuses (decided at request time; never queued).
        for (outcome, status) in [(DesktopImportOutcome.locked, 423), (.busy, 503), (.alreadyOpen, 409),
                                  (.refused(message: "no"), 422)] {
            spy.importOutcome = outcome
            XCTAssertEqual(upload("?format=bank-csv&name=s.csv", session: s).status, status, "\(outcome)")
        }
    }

    func testPairingSetsAStrictCookieAndCodeIsSingleUse() throws {
        let code = try XCTUnwrap(auth.newCode())
        let r = router.handle(request("POST", "/api/pair", origin: origin, body: "{\"code\":\"\(code.digits)\"}"))
        XCTAssertEqual(r.response.status, 200)
        XCTAssertEqual(r.event, .paired(client: "Safari on Mac"))
        let cookie = try XCTUnwrap(r.response.header("set-cookie"))
        XCTAssertTrue(cookie.hasPrefix("__Host-ftsession=\(auth.session!.tokenHex);"))
        for attribute in ["HttpOnly", "Secure", "SameSite=Strict", "Path=/"] { XCTAssertTrue(cookie.contains(attribute), attribute) }
        XCTAssertFalse(cookie.contains("Domain"))
        XCTAssertTrue(String(decoding: r.response.body, as: UTF8.self).contains(auth.session!.csrfHex))
        // Again with the same code: refused (another browser while connected; and the code is used).
        let again = router.handle(request("POST", "/api/pair", origin: origin, body: "{\"code\":\"\(code.digits)\"}"))
        XCTAssertEqual(again.response.status, 409)
        XCTAssertNil(again.response.header("set-cookie"))
        // Sign out: the token stops working.
        let token = auth.session!.tokenHex, csrf = auth.session!.csrfHex
        let out = router.handle(request("POST", "/api/signout", cookie: token, csrf: csrf, origin: origin, body: "{}"))
        XCTAssertEqual(out.event, .signedOut)
        XCTAssertEqual(router.handle(request("GET", "/api/dashboard", cookie: token)).response.status, 401)
        XCTAssertEqual(router.handle(request("POST", "/api/pair", origin: origin, body: "{\"code\":\"\(code.digits)\"}")).response.status, 410)
    }

    func testFiveWrongCodesEmitStop() throws {
        let code = try XCTUnwrap(auth.newCode())
        let wrong = code.digits == "11111111" ? "22222222" : "11111111"
        var events: [DesktopEvent?] = []
        for _ in 0..<5 { events.append(router.handle(request("POST", "/api/pair", origin: origin, body: "{\"code\":\"\(wrong)\"}")).event) }
        XCTAssertEqual(events, [.wrongCode(attemptsLeft: 4), .wrongCode(attemptsLeft: 3), .wrongCode(attemptsLeft: 2),
                                .wrongCode(attemptsLeft: 1), .tooManyAttempts])
        XCTAssertNil(auth.session)
    }

    func testEveryResponseCarriesSecurityHeaders() throws {
        let s = try pairedSession()
        let responses = [
            router.handle(request("GET", "/")).response,
            router.handle(request("GET", "/api/dashboard")).response,
            router.handle(request("GET", "/api/dashboard", cookie: s.tokenHex)).response,
            router.handle(request("GET", "/x", host: "evil:1")).response,
            router.handle(request("DELETE", "/api/transactions", cookie: s.tokenHex)).response,
            DesktopRouter.parseFailure(.bodyTooLarge),
        ]
        for r in responses {
            XCTAssertEqual(r.header("cache-control"), "no-store")
            XCTAssertEqual(r.header("x-frame-options"), "DENY")
            XCTAssertEqual(r.header("referrer-policy"), "no-referrer")
            XCTAssertTrue(r.header("content-security-policy")?.hasPrefix("default-src 'self'") ?? false)
            XCTAssertEqual(r.header("x-content-type-options"), "nosniff")
        }
        XCTAssertEqual(responses[4].status, 405)
    }

    func testRateLimit() throws {
        for _ in 0..<DesktopRouter.defaultRequestsPerMinute { XCTAssertEqual(router.handle(request("GET", "/")).response.status, 200) }
        XCTAssertEqual(router.handle(request("GET", "/")).response.status, 429)
        clock += 60
        XCTAssertEqual(router.handle(request("GET", "/")).response.status, 200)
    }

    /// Guardrails review: requests without the valid session (a LAN peer, a stale tab) never keep the
    /// server from its idle stop; the session's requests (and its page files) do.
    func testOnlySessionRequestsResetIdle() throws {
        let start = clock
        var life = DesktopLifecycle(startedAt: start)
        let s = try pairedSession()
        // Ten minutes of no-session traffic: page files, 401s, wrong cookies, wrong Host, pairing tries.
        for i in 0..<120 {
            clock = start + Double(i) * 5
            for r in [request("GET", "/"), request("GET", "/api/dashboard"), request("GET", "/api/dashboard", cookie: "00"),
                      request("GET", "/api/dashboard", host: "evil:1", cookie: s.tokenHex),
                      request("POST", "/api/pair", origin: origin, body: "{\"code\":\"00000000\"}")] {
                let result = router.handle(r)
                XCTAssertFalse(result.isSessionActivity, "\(r.method) \(r.path) \(result.response.status)")
                life.note(result, at: clock)
            }
        }
        XCTAssertEqual(life.lastActivity, start, "no-session traffic never counts")
        XCTAssertEqual(life.idleStop(at: start + DesktopLifecycle.idleLimit), .idle)
        // The paired browser's requests do: an API read and a page file with its cookie.
        clock = start + 300
        let api = router.handle(request("GET", "/api/dashboard", cookie: s.tokenHex))
        XCTAssertEqual(api.response.status, 200)
        XCTAssertTrue(api.isSessionActivity)
        life.note(api, at: clock)
        XCTAssertEqual(life.lastActivity, start + 300)
        clock = start + 400
        let page = router.handle(request("GET", "/desktop.js", cookie: s.tokenHex))
        XCTAssertTrue(page.isSessionActivity)
        life.note(page, at: clock)
        XCTAssertNil(life.idleStop(at: start + 400 + DesktopLifecycle.idleLimit - 1))
        XCTAssertEqual(life.idleStop(at: start + 400 + DesktopLifecycle.idleLimit), .idle)
    }

    /// Guardrails review: a flood without the session is limited in its own window and never makes the
    /// paired browser's requests 429; the session keeps its own limit.
    func testNoSessionFloodDoesNotRateLimitTheSession() throws {
        let s = try pairedSession()
        for _ in 0..<(DesktopRouter.defaultRequestsPerMinute * 2) { _ = router.handle(request("GET", "/api/dashboard")) }
        XCTAssertEqual(router.handle(request("GET", "/")).response.status, 429, "the flood is limited")
        XCTAssertEqual(router.handle(request("GET", "/api/dashboard", cookie: "00")).response.status, 429, "a wrong cookie too")
        for i in 0..<DesktopRouter.defaultRequestsPerMinute {
            XCTAssertEqual(router.handle(request("GET", "/api/dashboard", cookie: s.tokenHex)).response.status, 200, "request \(i)")
        }
        XCTAssertEqual(router.handle(request("GET", "/api/dashboard", cookie: s.tokenHex)).response.status, 429,
                       "the session keeps its own limit")
        clock += 60
        XCTAssertEqual(router.handle(request("GET", "/api/dashboard", cookie: s.tokenHex)).response.status, 200)
        XCTAssertEqual(router.handle(request("GET", "/")).response.status, 200)
    }

    func testAddOutcomesMapToStatuses() throws {
        let s = try pairedSession()
        func post(_ body: String) -> HTTPResponse {
            router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, origin: origin, body: body)).response
        }
        spy.addOutcome = .duplicate(message: "Already saved on Nov 8 in Checking.")
        let dup = post(Self.addBody)
        XCTAssertEqual(dup.status, 409)
        XCTAssertTrue(String(decoding: dup.body, as: UTF8.self).contains("Already saved on Nov 8 in Checking."))
        spy.addOutcome = .locked
        XCTAssertEqual(post(Self.addBody).status, 423)
        spy.addOutcome = .busy
        XCTAssertEqual(post(Self.addBody).status, 503)
        XCTAssertEqual(post("{\"amount\":\"-1\"}").status, 422)
        XCTAssertEqual(post("not json").status, 422)
    }
}

final class DesktopAddDecodeTests: XCTestCase {
    func testAmountsAndDates() {
        XCTAssertEqual(DesktopAddTransaction.parseAmount("12"), 12)
        XCTAssertEqual(DesktopAddTransaction.parseAmount("1,234.5"), Decimal(string: "1234.5"))
        XCTAssertEqual(DesktopAddTransaction.parseAmount(".5"), Decimal(string: "0.5"))
        for bad in ["", "0", "0.00", "-1", "1.234", "1e3", "abc", "1.", "1..2", "1234567890", "١٢"] {
            XCTAssertNil(DesktopAddTransaction.parseAmount(bad), bad)
        }
        XCTAssertNotNil(DesktopViews.parseDay("2024-02-29"))
        XCTAssertNil(DesktopViews.parseDay("2026-02-29"))
        XCTAssertNil(DesktopViews.parseDay("2026-13-01"))
        XCTAssertNil(DesktopViews.parseDay("26-11-08"))
        XCTAssertNotNil(DesktopViews.parseMonth("2026-11", calendar: TestSupport.calendar))
        XCTAssertNil(DesktopViews.parseMonth("2026-1", calendar: TestSupport.calendar))
    }

    func testDecodeMessages() {
        let account = UUID().uuidString
        func decode(_ json: String) -> String? {
            if case .failure(let e) = DesktopAddTransaction.decode(Array(json.utf8)) { return e.message }
            return nil
        }
        XCTAssertNil(decode("{\"date\":\"2026-11-08\",\"amount\":\"5\",\"type\":\"income\",\"accountId\":\"\(account)\"}"))
        XCTAssertEqual(decode("{\"date\":\"2026-11-08\",\"amount\":\"5\",\"type\":\"transfer\",\"accountId\":\"\(account)\"}"),
                       "Choose Expense or Income.")
        XCTAssertEqual(decode("{\"amount\":\"5\",\"type\":\"expense\",\"accountId\":\"\(account)\"}"), "Enter a date.")
        XCTAssertEqual(decode("{\"date\":\"2026-11-08\",\"amount\":\"5\",\"type\":\"expense\"}"), "Choose an account.")
        XCTAssertEqual(decode("{\"date\":\"2026-11-08\",\"amount\":5,\"type\":\"expense\"}"),
                       "The form couldn't be read. Reload the page and try again.")
        let long = String(repeating: "m", count: 201)
        XCTAssertEqual(decode("{\"date\":\"2026-11-08\",\"amount\":\"5\",\"type\":\"expense\",\"merchant\":\"\(long)\",\"accountId\":\"\(account)\"}"),
                       "The merchant name is too long.")
        guard case .success(let ok) = DesktopAddTransaction.decode(Array("{\"date\":\"2026-11-08\",\"amount\":\"5\",\"type\":\"expense\",\"merchant\":\"  Blue \\n Bottle \",\"accountId\":\"\(account)\",\"confirmDuplicate\":true}".utf8))
        else { return XCTFail() }
        XCTAssertEqual(ok.merchant, "Blue Bottle")
        XCTAssertTrue(ok.confirmDuplicate)
        XCTAssertEqual(ok.date, DateComponents(year: 2026, month: 11, day: 8))
    }
}

final class DesktopLifecycleTests: XCTestCase {
    func testIdleStopAfterTenMinutesWithoutARequest() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var life = DesktopLifecycle(startedAt: start)
        XCTAssertNil(life.idleStop(at: start + 599))
        life.noteActivity(at: start + 300)
        XCTAssertNil(life.idleStop(at: start + 899))
        XCTAssertEqual(life.idleStop(at: start + 900), .idle)
        life.noteActivity(at: start + 100) // an older time never moves it back
        XCTAssertEqual(life.idleStop(at: start + 900), .idle)
    }

    func testEveryNonActivePhaseStops() {
        XCTAssertNil(DesktopLifecycle.stopReason(for: .active))
        XCTAssertEqual(DesktopLifecycle.stopReason(for: .inactive), .background)
        XCTAssertEqual(DesktopLifecycle.stopReason(for: .background), .background)
        XCTAssertTrue(DesktopLifecycle.StopReason.tooManyAttempts.message.contains("5 wrong codes"))
    }
}

final class DERCertificateTests: XCTestCase {
    func testPrimitives() {
        XCTAssertEqual(DER.length(5), [5])
        XCTAssertEqual(DER.length(127), [127])
        XCTAssertEqual(DER.length(128), [0x81, 0x80])
        XCTAssertEqual(DER.length(300), [0x82, 0x01, 0x2C])
        XCTAssertEqual(DER.integer(0), [0x02, 0x01, 0x00])
        XCTAssertEqual(DER.integer(2), [0x02, 0x01, 0x02])
        XCTAssertEqual(DER.integer(128), [0x02, 0x02, 0x00, 0x80])
        XCTAssertEqual(DER.unsignedInteger([0x00, 0x00, 0xFF]), [0x02, 0x02, 0x00, 0xFF])
        XCTAssertEqual(DER.oid("1.2.840.10045.2.1"), [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])
        XCTAssertEqual(DER.oid("2.5.4.3"), [0x06, 0x03, 0x55, 0x04, 0x03])
        XCTAssertEqual(DER.oid("1.2.840.10045.4.3.2"), [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])
        XCTAssertEqual(DER.boolean(true), [0x01, 0x01, 0xFF])
        XCTAssertEqual(DER.bitString([0xAB]), [0x03, 0x02, 0x00, 0xAB])
        XCTAssertEqual(DER.time(TestSupport.date(2026, 11, 8, 9)), [0x17, 0x0D] + Array("261108090000Z".utf8))
        XCTAssertEqual(DER.time(TestSupport.date(2051, 1, 2, 3)), [0x18, 0x0F] + Array("20510102030000Z".utf8))
        XCTAssertEqual(SelfSignedCertificate.ipv4Bytes("192.168.1.20"), [192, 168, 1, 20])
        XCTAssertNil(SelfSignedCertificate.ipv4Bytes("192.168.1"))
        XCTAssertNil(SelfSignedCertificate.ipv4Bytes("192.168.1.256"))
        XCTAssertNil(SelfSignedCertificate.ipv4Bytes("::1"))
    }

    /// The certificate's structure read back with the reader: v3, the serial, ecdsa-with-SHA256,
    /// the key, the IP SAN — and the outer signature algorithm equals the inner one.
    func testCertificateStructure() throws {
        let key: [UInt8] = [0x04] + Array(repeating: 0x11, count: 32) + Array(repeating: 0x22, count: 32)
        let input = SelfSignedCertificate.Input(serial: [0x80] + Array(repeating: 1, count: 15), commonName: "My Private Tally on iPhone",
                                                notBefore: TestSupport.date(2026, 11, 8), notAfter: TestSupport.date(2029, 2, 5),
                                                publicKeyX963: key, ipv4: [10, 0, 0, 7])
        let tbs = SelfSignedCertificate.tbs(input)
        let signature = DER.sequence([DER.unsignedInteger([0x7F, 1]), DER.unsignedInteger([0x80, 2])])
        let cert = SelfSignedCertificate.certificate(tbs: tbs, signature: signature)

        let outer = try XCTUnwrap(DER.read(cert, at: 0))
        XCTAssertEqual(outer.tag, 0x30)
        XCTAssertEqual(outer.next, cert.count, "no trailing bytes")
        let parts = try XCTUnwrap(DER.children(cert, in: outer.content))
        XCTAssertEqual(parts.map(\.tag), [0x30, 0x30, 0x03])
        XCTAssertEqual(Array(cert[parts[0].content]), Array(tbs.dropFirst(tbs.count - parts[0].content.count)))
        let tbsParts = try XCTUnwrap(DER.children(cert, in: parts[0].content))
        XCTAssertEqual(tbsParts.map(\.tag), [0xA0, 0x02, 0x30, 0x30, 0x30, 0x30, 0x30, 0xA3])
        XCTAssertEqual(Array(cert[tbsParts[0].content]), [0x02, 0x01, 0x02], "v3")
        XCTAssertEqual(Array(cert[tbsParts[1].content]), [0x00, 0x80] + Array(repeating: 1, count: 15), "positive serial")
        XCTAssertEqual(Array(cert[tbsParts[2].content]), Array(cert[parts[1].content]), "inner == outer algorithm")
        XCTAssertEqual(Array(cert[tbsParts[3].content]), Array(cert[tbsParts[5].content]), "self-signed: issuer == subject")
        let spki = Array(cert[tbsParts[6].content])
        XCTAssertTrue(spki.contains(subsequence: [0x03, 0x42, 0x00] + key), "the key in a 66-byte BIT STRING")
        let ext = Array(cert[tbsParts[7].content])
        XCTAssertTrue(ext.contains(subsequence: [0x87, 0x04, 10, 0, 0, 7]), "iPAddress SAN")
        XCTAssertTrue(ext.contains(subsequence: DER.oid(SelfSignedCertificate.serverAuthOID)))
        XCTAssertEqual(Array(cert[parts[2].content]), [0x00] + signature)
        // Read back: the SAN address and the validity (whole seconds, UTC).
        XCTAssertEqual(SelfSignedCertificate.ipv4(of: cert), [10, 0, 0, 7])
        let validity = try XCTUnwrap(SelfSignedCertificate.validity(of: cert))
        XCTAssertEqual(validity.notBefore, TestSupport.date(2026, 11, 8))
        XCTAssertEqual(validity.notAfter, TestSupport.date(2029, 2, 5))
        XCTAssertNil(SelfSignedCertificate.validity(of: Array(cert.dropLast())))
        XCTAssertNil(SelfSignedCertificate.ipv4(of: [0x30, 0x00]))
    }
}

final class DesktopJSONTests: XCTestCase {
    private let cal: Calendar = { var c = TestSupport.calendar; c.locale = Locale(identifier: "en_US_POSIX"); return c }()
    private let checking = Account(name: "Checking", type: .checking, openingBalance: 1000, sortOrder: 0)
    private let card = Account(name: "Visa", type: .creditCard, openingBalance: 0, sortOrder: 1)
    private let food = Category(name: "Food", symbolName: "fork.knife", colorHex: "#000000", sortOrder: 0)
    private lazy var groceries = Category(name: "Groceries", parentId: food.id, symbolName: "cart", colorHex: "#000000", sortOrder: 0)
    private let income = Category(name: "Income", symbolName: "dollarsign", colorHex: "#000000", sortOrder: 1)

    private func input(_ transactions: [Transaction], budgets: [Budget] = []) -> DesktopViews.Input {
        DesktopViews.Input(transactions: transactions, accounts: [checking, card], categories: [food, groceries, income],
                           budgets: budgets, valuations: [], hasSampleData: false, now: TestSupport.date(2026, 11, 8, 12),
                           calendar: cal, currencyCode: "USD", format: { "$\($0)" })
    }

    func testDashboardAccountsBudgetsAndRows() throws {
        let t = [
            Transaction(date: TestSupport.date(2026, 11, 2), amount: 40, type: .expense, categoryId: groceries.id, merchant: "Market",
                        accountId: checking.id, notes: "weekly", needsReview: true),
            Transaction(date: TestSupport.date(2026, 11, 3), amount: 2000, type: .income, categoryId: income.id, merchant: "Pay", accountId: checking.id),
            Transaction(date: TestSupport.date(2026, 10, 3), amount: 10, type: .expense, categoryId: groceries.id, merchant: "Market", accountId: card.id),
            Transaction(date: TestSupport.date(2026, 11, 4), amount: 100, type: .transfer, accountId: checking.id, toAccountId: card.id),
        ]
        let budget = Budget(categoryId: food.id, monthlyLimit: 50)
        let d = DesktopViews.dashboard(input(t, budgets: [budget]))
        XCTAssertEqual(d.month, "2026-11")
        XCTAssertEqual(d.monthTitle, "November 2026")
        XCTAssertEqual(d.spentThisMonth.value, "40")
        XCTAssertEqual(d.reviewCount, 1)
        XCTAssertEqual(d.budgets.first?.category, "Food")
        XCTAssertEqual(d.budgets.first?.remainingText, "$10 left")
        XCTAssertEqual(d.netWorth.value, "\(Decimal(1000 - 40 + 2000 - 10))")

        let list = DesktopViews.transactions(input(t), filter: .init(month: TestSupport.date(2026, 11, 1)))
        XCTAssertEqual(list.rows.map(\.merchant), ["", "Pay", "Market"], "newest first, this month only")
        XCTAssertEqual(list.rows[2].amountText, "-$40")
        XCTAssertEqual(list.rows[1].amountText, "+$2000")
        XCTAssertEqual(list.rows[0].toAccount, "Visa")
        XCTAssertEqual(list.rows[2].date, "2026-11-02")
        XCTAssertEqual(list.spent.value, "40")
        let byParent = DesktopViews.transactions(input(t), filter: .init(month: TestSupport.date(2026, 11, 1), categoryId: food.id))
        XCTAssertEqual(byParent.rows.map(\.merchant), ["Market"], "a group's filter includes its categories")
        let byCard = DesktopViews.transactions(input(t), filter: .init(month: TestSupport.date(2026, 11, 1), accountId: card.id))
        XCTAssertEqual(byCard.rows.count, 1, "the transfer into the card")
        let byText = DesktopViews.transactions(input(t), filter: .init(month: TestSupport.date(2026, 11, 1), text: "WEEKLY mark"))
        XCTAssertEqual(byText.rows.map(\.merchant), ["Market"])
        let badId = DesktopViews.TransactionFilter.from(query: ["account": "not-a-uuid"], now: TestSupport.date(2026, 11, 8), calendar: cal)
        XCTAssertEqual(DesktopViews.transactions(input(t), filter: badId).rows.count, 0, "a bad id filters to nothing, never everything")

        let accounts = DesktopViews.accounts(input(t))
        XCTAssertEqual(accounts.accounts.map(\.name), ["Checking", "Visa"])
        XCTAssertEqual(accounts.accounts[0].typeName, "Checking")

        let options = DesktopViews.formOptions(input(t))
        XCTAssertEqual(options.categories.map(\.name), ["Food", "Groceries", "Income"])
        XCTAssertEqual(options.categories[1].group, "Food")
        XCTAssertEqual(options.categories[2].fits, ["income"])
        XCTAssertEqual(options.months, ["2026-11", "2026-10"])
        XCTAssertEqual(options.today, "2026-11-08")

        let json = String(decoding: DesktopViews.encode(d), as: UTF8.self)
        XCTAssertTrue(json.contains("\"spentThisMonth\":{\"text\":\"$40\",\"value\":\"40\"}"), json)
    }

    func testThemeCSSComesFromThePalette() {
        let css = DesktopTheme.cssVariables(accent: .green)
        XCTAssertTrue(css.contains("--accent: \(ThemePalette.accent(.green).light);"))
        XCTAssertTrue(css.contains("--negative: \(ThemePalette.negative.dark);"))
        XCTAssertTrue(css.contains("prefers-contrast: more"))
    }
}

private extension Array where Element == UInt8 {
    func contains(subsequence: [UInt8]) -> Bool {
        guard subsequence.count <= count else { return false }
        for i in 0...(count - subsequence.count) where Array(self[i..<(i + subsequence.count)]) == subsequence { return true }
        return false
    }
}
