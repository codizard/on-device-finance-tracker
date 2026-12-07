import XCTest
import SwiftData
import Security
import CryptoKit
import FinanceCore
@testable import FinanceTracker

/// DESKTOP1 guardrails (GUARDRAILS.md GR-21 / DESKTOP1; required by name in scripts/verify.sh):
/// no data without a session on any endpoint, Host checked, pairing single-use / expiring / 5 tries,
/// CSRF on POST, the add writes exactly one record through TransactionEditing, reads write nothing,
/// the server stops on background / idle / lock, the certificate is one Security accepts, and a real
/// TLS round trip on the simulator's loopback (DEBUG-only interface).
@MainActor
final class DesktopGuardrailTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private var checking: AccountRecord!
    private var groceries: CategoryRecord!
    private var clock = Date()
    private var calendar = DashboardSnapshot.calendar

    override func setUp() async throws {
        container = try PersistenceController.makeInMemoryContainer()
        checking = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue, sortOrder: 0)
        let archived = AccountRecord(name: "Old card", typeRaw: AccountType.creditCard.rawValue, sortOrder: 1)
        archived.isArchived = true
        groceries = CategoryRecord(name: "Groceries")
        context.insert(checking)
        context.insert(archived)
        context.insert(groceries)
        context.insert(BudgetRecord(categoryId: groceries.id, monthlyLimit: 300))
        context.insert(AppSettingsRecord(currencyCode: "USD"))
        clock = calendar.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 10))!
        context.insert(TransactionRecord(date: clock.addingTimeInterval(-3600), amount: 12.5, typeRaw: "expense",
                                         categoryId: groceries.id, merchant: "Blue Bottle", accountId: checking.id,
                                         notes: "SECRET-NOTE", createdAt: clock, updatedAt: clock))
        try context.save()
    }

    override func tearDown() async throws {
        container = nil
    }

    // MARK: Helpers

    private let host = "192.168.1.20:52814"
    private var origin: String { "https://" + host }

    private func makeRouter(locked: Bool = false, gate: DataOperationGate = DataOperationGate(),
                            defaults: UserDefaults = .standard,
                            importSink: ((DesktopUpload.Request) -> DesktopImportOutcome)? = nil) -> (DesktopRouter, DesktopAuth) {
        let auth = DesktopAuth(random: DesktopRandom.bytes, now: { [unowned self] in self.clock })
        let data = DesktopDataProvider(container: container, isLocked: { locked }, gate: gate, now: { [unowned self] in self.clock },
                                       calendar: calendar, currencyCode: { "USD" }, defaults: defaults, importSink: importSink)
        let router = DesktopRouter(config: .init(host: host, origin: origin, assets: DesktopAssets.load()), auth: auth, data: data,
                                   now: { [unowned self] in self.clock })
        objc_setAssociatedObject(router, &Self.keepAlive, data, .OBJC_ASSOCIATION_RETAIN) // the router holds it weakly
        return (router, auth)
    }
    private static var keepAlive = 0

    private func request(_ method: String, _ target: String, host: String? = nil, cookie: String? = nil, csrf: String? = nil,
                         body: String = "") -> HTTPRequest {
        var headers = [HTTPHeader(name: "Host", value: host ?? self.host),
                       HTTPHeader(name: "User-Agent", value: "Mozilla/5.0 (Macintosh) Version/18 Safari/605")]
        if let cookie { headers.append(HTTPHeader(name: "Cookie", value: "\(DesktopRouter.cookieName)=\(cookie)")) }
        if let csrf { headers.append(HTTPHeader(name: "X-CSRF-Token", value: csrf)) }
        if method == "POST" {
            headers.append(HTTPHeader(name: "Content-Type", value: "application/json"))
            headers.append(HTTPHeader(name: "Origin", value: "https://" + (host ?? self.host)))
        }
        return HTTPRequest(method: method, target: target, headers: headers, body: Array(body.utf8))
    }

    private func pair(_ router: DesktopRouter, _ auth: DesktopAuth) throws -> DesktopAuth.Session {
        let code = try XCTUnwrap(auth.newCode())
        XCTAssertEqual(router.handle(request("POST", "/api/pair", body: "{\"code\":\"\(code.digits)\"}")).response.status, 200)
        return try XCTUnwrap(auth.session)
    }

    private func addBody(amount: String = "4.75", merchant: String = "Corner Cafe", confirm: Bool = false, account: UUID? = nil,
                         date: String = "2026-11-08", type: String = "expense") -> String {
        "{\"date\":\"\(date)\",\"amount\":\"\(amount)\",\"type\":\"\(type)\",\"merchant\":\"\(merchant)\",\"categoryId\":\"\(groceries.id.uuidString)\","
            + "\"accountId\":\"\((account ?? checking.id).uuidString)\",\"notes\":\"from the desk\",\"confirmDuplicate\":\(confirm)}"
    }

    private func saves(during work: () throws -> Void) rethrows -> Int {
        var count = 0
        let observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: nil) { _ in count += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        try work()
        return count
    }

    // MARK: Required guardrails

    func testRequestsWithoutSessionGetNoData() throws {
        let (router, auth) = makeRouter()
        // Another browser is paired: only its exact cookie works; everything else gets no data.
        let paired = try pair(router, auth)
        let before = try StoreSnapshot.take(context)
        for (method, path) in DesktopRouter.sessionPaths {
            for cookie in [nil, "", "00", String(repeating: "ab", count: 32), paired.csrfHex, paired.tokenHex + "00"] as [String?] {
                let r = router.handle(request(method, path, cookie: cookie, csrf: "00", body: addBody())).response
                let text = String(decoding: r.body, as: UTF8.self)
                XCTAssertEqual(r.status, 401, "\(method) \(path)")
                for secret in ["Blue Bottle", "SECRET-NOTE", "Checking", "Groceries", "12.5"] {
                    XCTAssertFalse(text.contains(secret), "\(method) \(path) leaked \(secret)")
                }
            }
        }
        // The page files hold no data either.
        for path in ["/", "/desktop.css", "/desktop.js", "/reports.js"] {
            let r = router.handle(request("GET", path)).response
            XCTAssertEqual(r.status, 200, path)
            XCTAssertFalse(r.body.isEmpty, "\(path) is bundled")
            let text = String(decoding: r.body, as: UTF8.self)
            XCTAssertFalse(text.contains("Blue Bottle"))
            XCTAssertFalse(text.contains("http://") || text.contains("https://"), "\(path): no external URLs")
        }
        XCTAssertEqual(try StoreSnapshot.take(context), before)
    }

    func testWrongHostRefused() throws {
        let (router, auth) = makeRouter()
        let s = try pair(router, auth)
        for wrong in ["attacker.example:52814", "192.168.1.20", "192.168.1.21:52814", "localhost:52814"] {
            for target in ["/", "/api/dashboard", "/api/transactions"] {
                let r = router.handle(request("GET", target, host: wrong, cookie: s.tokenHex)).response
                XCTAssertEqual(r.status, 421, "\(wrong) \(target)")
                XCTAssertFalse(String(decoding: r.body, as: UTF8.self).contains("Blue Bottle"))
            }
            let post = router.handle(request("POST", "/api/transactions", host: wrong, cookie: s.tokenHex, csrf: s.csrfHex, body: addBody()))
            XCTAssertEqual(post.response.status, 421)
        }
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransactionRecord>()).count, 1, "nothing added")
        XCTAssertEqual(router.handle(request("GET", "/api/dashboard", cookie: s.tokenHex)).response.status, 200)
    }

    func testPairingCodeSingleUseExpiryAndFiveAttemptStop() throws {
        // Single use.
        var (router, auth) = makeRouter()
        let code = try XCTUnwrap(auth.newCode())
        XCTAssertEqual(router.handle(request("POST", "/api/pair", body: "{\"code\":\"\(code.digits)\"}")).response.status, 200)
        auth.disconnect()
        XCTAssertEqual(router.handle(request("POST", "/api/pair", body: "{\"code\":\"\(code.digits)\"}")).response.status, 410)
        XCTAssertNil(auth.session)
        // Expiry (2 minutes).
        (router, auth) = makeRouter()
        let expiring = try XCTUnwrap(auth.newCode())
        clock += DesktopAuth.codeLifetime
        XCTAssertEqual(router.handle(request("POST", "/api/pair", body: "{\"code\":\"\(expiring.digits)\"}")).response.status, 410)
        XCTAssertNil(auth.session)
        // 5 wrong → stop (the model stops the server on the event; see testServerStops…).
        (router, auth) = makeRouter()
        let right = try XCTUnwrap(auth.newCode())
        let wrong = right.digits == "00000000" ? "11111111" : "00000000"
        var last: DesktopEvent?
        for _ in 0..<5 { last = router.handle(request("POST", "/api/pair", body: "{\"code\":\"\(wrong)\"}")).event }
        XCTAssertEqual(last, .tooManyAttempts)
        XCTAssertEqual(router.handle(request("POST", "/api/pair", body: "{\"code\":\"\(right.digits)\"}")).response.status, 403)
        XCTAssertNil(auth.session)
    }

    func testPostWithoutCSRFRefused() throws {
        let (router, auth) = makeRouter()
        let s = try pair(router, auth)
        let before = try StoreSnapshot.take(context)
        for csrf in [nil, "", s.tokenHex, String(repeating: "0", count: 64)] as [String?] {
            XCTAssertEqual(router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: csrf, body: addBody())).response.status,
                           403)
            XCTAssertEqual(router.handle(request("POST", "/api/signout", cookie: s.tokenHex, csrf: csrf, body: "{}")).response.status, 403)
        }
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertNotNil(auth.session, "a refused sign-out leaves the session")
    }

    func testAddWritesExactlyOneRecordThroughTransactionEditing() throws {
        let (router, auth) = makeRouter()
        let s = try pair(router, auth)
        let before = try StoreSnapshot.take(context)
        var response: HTTPResponse!
        let saveCount = saves {
            response = router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: addBody())).response
        }
        XCTAssertEqual(response.status, 201, String(decoding: response.body, as: UTF8.self))
        XCTAssertEqual(saveCount, 1, "one save")
        let after = try StoreSnapshot.take(context)
        for entity in before.keys where entity != "transactions" {
            XCTAssertEqual(after[entity], before[entity], "\(entity) unchanged (no settings / recent choices write)")
        }
        let added = Set(after["transactions"]!.keys).subtracting(before["transactions"]!.keys)
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(after["transactions"]!.count, before["transactions"]!.count + 1)
        for (id, row) in before["transactions"]! { XCTAssertEqual(after["transactions"]![id], row, "existing rows untouched") }
        // The record is the entry form's (TransactionEditing.addNew): not for review, no tags, no receipt.
        let record = try XCTUnwrap(try context.fetch(FetchDescriptor<TransactionRecord>()).first { $0.id.uuidString == added.first })
        XCTAssertEqual(record.amount, Decimal(string: "4.75"))
        XCTAssertEqual(record.transactionType, .expense)
        XCTAssertEqual(record.merchant, "Corner Cafe")
        XCTAssertEqual(record.categoryId, groceries.id)
        XCTAssertEqual(record.accountId, checking.id)
        XCTAssertEqual(record.notes, "from the desk")
        XCTAssertFalse(record.needsReview)
        XCTAssertFalse(record.isSample)
        XCTAssertEqual(record.tags, [])
        XCTAssertNil(record.receiptFileName)
        XCTAssertEqual(record.date, clock, "today → now, like the phone's form")
        XCTAssertEqual(record.createdAt, clock)
        XCTAssertEqual(record.updatedAt, clock)

        // The same again: the phone's "Already saved" sentence, nothing written; confirmed → one more.
        let dup = router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: addBody())).response
        XCTAssertEqual(dup.status, 409)
        let expected = DuplicateWarning.sentence(record.toDomain(), accounts: [checking], now: clock)
        XCTAssertTrue(String(decoding: dup.body, as: UTF8.self).contains(expected), expected)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransactionRecord>()).count, 2)
        let confirmed = router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: addBody(confirm: true)))
        XCTAssertEqual(confirmed.response.status, 201)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransactionRecord>()).count, 3)

        // Invalid input writes nothing: an archived account, an unknown category, a zero amount, a transfer.
        let archived = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.isArchived })
        for body in [addBody(account: archived.id), addBody(amount: "0"),
                     addBody().replacingOccurrences(of: groceries.id.uuidString, with: UUID().uuidString),
                     addBody(type: "transfer"), addBody(date: "2026-02-30")] {
            XCTAssertEqual(router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: body)).response.status,
                           422, body)
        }
        XCTAssertEqual(try context.fetch(FetchDescriptor<TransactionRecord>()).count, 3)
        // Another day → noon of that day.
        XCTAssertEqual(router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex,
                                             body: addBody(merchant: "Bakery", date: "2026-11-01"))).response.status, 201)
        let bakery = try XCTUnwrap(try context.fetch(FetchDescriptor<TransactionRecord>()).first { $0.merchant == "Bakery" })
        XCTAssertEqual(calendar.component(.day, from: bakery.date), 1)
        XCTAssertEqual(calendar.component(.hour, from: bakery.date), 12)
    }

    func testReadEndpointsWriteNothing() throws {
        // DESKTOP1.1: the reports read the phone's device settings (floor, hidden subscriptions) and
        // the partner name; a suite of their own proves they are only read.
        let suite = "DesktopGuardrailTests.read.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("250", forKey: CashAheadFloor.key)
        defaults.set("[\"nope\"]", forKey: SubscriptionsHidden.key)
        let defaultsBefore = defaults.persistentDomain(forName: suite) as NSDictionary?
        try XCTUnwrap(try context.fetch(FetchDescriptor<AppSettingsRecord>()).first).partnerName = "Sam"
        try context.save()
        let (router, auth) = makeRouter(defaults: defaults)
        let s = try pair(router, auth)
        let before = try StoreSnapshot.take(context)
        var bodies: [String] = []
        let reportTargets = [DesktopReports.indexPath] + DesktopReports.Kind.allCases.map(\.path)
            + ["/api/reports/spending?month=2026-10&parents=0", "/api/reports/cash?days=90", "/api/reports/month?month=2026-11",
               "/api/reports/year?year=2026", "/api/reports/household?period=3m", "/api/reports/household?period=year"]
        let saveCount = saves {
            for target in ["/api/session", "/api/dashboard", "/api/transactions", "/api/transactions?month=2026-11&q=blue",
                           "/api/transactions?account=\(checking.id.uuidString)&category=\(groceries.id.uuidString)",
                           "/api/accounts", "/api/budgets", "/api/budgets?month=2026-10", "/api/form"] + reportTargets {
                let r = router.handle(request("GET", target, cookie: s.tokenHex)).response
                XCTAssertEqual(r.status, 200, target)
                bodies.append(String(decoding: r.body, as: UTF8.self))
            }
        }
        XCTAssertEqual(saveCount, 0)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertEqual(defaults.persistentDomain(forName: suite) as NSDictionary?, defaultsBefore, "device settings only read")
        XCTAssertTrue(bodies[9].contains("Me & Sam"), bodies[9])
        XCTAssertTrue(bodies[1].contains("\"spentThisMonth\":{\"text\":\"$12.50\""), bodies[1])
        XCTAssertTrue(bodies[3].contains("Blue Bottle"))
        XCTAssertTrue(bodies[5].contains("Checking"))
        XCTAssertFalse(bodies[5].contains("Old card"), "archived accounts are not listed")
        XCTAssertTrue(bodies[6].contains("Groceries"))
        // A store without a settings row stays without one (no fetchOrCreate on a read).
        let empty = try PersistenceController.makeInMemoryContainer()
        let data = DesktopDataProvider(container: empty, isLocked: { false }, now: { [unowned self] in self.clock })
        _ = try data.dashboard()
        _ = try data.formOptions()
        _ = try data.reportIndex()
        for kind in DesktopReports.Kind.allCases { _ = try data.report(kind, query: [:]) }
        XCTAssertNil(try data.report(.household, query: [:]), "no partner name → no Me & partner")
        XCTAssertEqual(try empty.mainContext.fetch(FetchDescriptor<AppSettingsRecord>()).count, 0)
    }

    func testAddRefusedWhileLockedOrBusyWritesNothing() throws {
        let before = try StoreSnapshot.take(context)
        var (router, auth) = makeRouter(locked: true)
        var s = try pair(router, auth)
        XCTAssertEqual(router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: addBody())).response.status, 423)
        let gate = DataOperationGate()
        let hold = gate.begin()
        (router, auth) = makeRouter(gate: gate)
        s = try pair(router, auth)
        XCTAssertEqual(router.handle(request("POST", "/api/transactions", cookie: s.tokenHex, csrf: s.csrfHex, body: addBody())).response.status, 503)
        hold.end()
        XCTAssertEqual(try StoreSnapshot.take(context), before)
    }

    // MARK: DESKTOP2 — send a file to the phone (upload → the import preview)

    private func uploadRequest(_ query: String, cookie: String?, csrf: String?, body: [UInt8],
                               contentType: String = "application/octet-stream") -> HTTPRequest {
        var headers = [HTTPHeader(name: "Host", value: host),
                       HTTPHeader(name: "User-Agent", value: "Mozilla/5.0 (Macintosh) Version/18 Safari/605"),
                       HTTPHeader(name: "Origin", value: origin),
                       HTTPHeader(name: "Content-Type", value: contentType)]
        if let cookie { headers.append(HTTPHeader(name: "Cookie", value: "\(DesktopRouter.cookieName)=\(cookie)")) }
        if let csrf { headers.append(HTTPHeader(name: "X-CSRF-Token", value: csrf)) }
        return HTTPRequest(method: "POST", target: "/api/import" + query, headers: headers, body: body)
    }

    /// Spins the main run loop until the import flow has settled on a preview, a question or an error.
    private func settle(_ model: ImportFlowModel) async throws {
        for _ in 0..<300 where model.isBusy || (!model.hasActiveImport && model.errorMessage == nil) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The upload opens the phone's import preview and writes NOTHING; a second upload while it is open
    /// is refused (409); the user's confirm writes through the one existing import path.
    func testUploadOpensThePreviewWritesNothingAndConfirmUsesTheImportPath() async throws {
        let importModel = ImportFlowModel()
        let ctx = context
        let (router, auth) = makeRouter(importSink: { importModel.receiveDesktopUpload($0, context: ctx) })
        let s = try pair(router, auth)
        let before = try StoreSnapshot.take(context)
        // A Monarch-style export (an Account column → a multi-account transactions preview).
        let csv = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"
            + "2026-11-01,Coffee,Coffee Shops,Desk Checking,COFFEE,,-4.50,\n"
            + "2026-11-02,Tea,Coffee Shops,Desk Checking,TEA,,-3.00,\n"
        let r = router.handle(uploadRequest("?format=bank-csv&name=statement.csv", cookie: s.tokenHex, csrf: s.csrfHex,
                                            body: Array(csv.utf8))).response
        XCTAssertEqual(r.status, 200, String(decoding: r.body, as: UTF8.self))
        XCTAssertTrue(String(decoding: r.body, as: UTF8.self).contains("check your phone"))
        try await settle(importModel)
        XCTAssertTrue(importModel.hasActiveImport, "a preview or question is shown on the phone")
        XCTAssertNil(importModel.errorMessage)
        XCTAssertEqual(try StoreSnapshot.take(context), before, "the upload itself wrote nothing")
        // A second upload while the preview is open → 409, still nothing written.
        let again = router.handle(uploadRequest("?format=bank-csv&name=s2.csv", cookie: s.tokenHex, csrf: s.csrfHex,
                                                body: Array(csv.utf8))).response
        XCTAssertEqual(again.status, 409)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        // Confirm goes through the one existing import write path (ImportService.apply) — the same
        // entry the preview uses. Nothing else writes to the store.
        let prepared = ImportService.prepare(ImportService.PickedFile(fileName: "statement.csv", data: Data(csv.utf8)),
                                             existing: try ImportService.existing(context: context), now: clock)
        guard case let .transactions(session) = prepared else { return XCTFail("\(prepared)") }
        var choices = session.initialChoices
        for account in session.fileAccounts { choices.targets[account.id] = .new }
        var saves = 0
        let result = try ImportService.apply(session, choices: choices, context: context, now: clock, save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1, "one save, through ImportService")
        XCTAssertGreaterThan(result.inserted, 0)
        XCTAssertGreaterThan(try StoreSnapshot.take(context)["transactions"]!.count, before["transactions"]!.count)
    }

    /// A non-allowlisted format (incl. restore) is refused server-side; a renamed backup declared as
    /// an allowed format is handed over but the phone's detector refuses it — nothing is written.
    func testUploadRefusesNonAllowlistedFormatAndRenamedBackup() async throws {
        let importModel = ImportFlowModel()
        let ctx = context
        var handed = 0
        let (router, auth) = makeRouter(importSink: { handed += 1; return importModel.receiveDesktopUpload($0, context: ctx) })
        let s = try pair(router, auth)
        let before = try StoreSnapshot.take(context)
        for q in ["?name=x", "?format=backup&name=backup.json", "?format=restore", "?format=zip&name=a.zip"] {
            XCTAssertEqual(router.handle(uploadRequest(q, cookie: s.tokenHex, csrf: s.csrfHex, body: Array("{}".utf8))).response.status, 422, q)
        }
        XCTAssertEqual(handed, 0, "a non-allowlisted format never reaches the phone")
        // A renamed backup (content is a backup JSON) declared as bank-csv: handed over, then refused.
        let backup = "{\"schemaVersion\":4,\"transactions\":[],\"accounts\":[],\"categories\":[]}"
        let r = router.handle(uploadRequest("?format=bank-csv&name=statement.csv", cookie: s.tokenHex, csrf: s.csrfHex,
                                            body: Array(backup.utf8))).response
        XCTAssertEqual(r.status, 200)
        try await settle(importModel)
        XCTAssertNotNil(importModel.errorMessage, "a backup is refused in the preview")
        XCTAssertNil(importModel.session)
        XCTAssertEqual(try StoreSnapshot.take(context), before, "a renamed backup writes nothing")
    }

    /// App Lock (423), the gate held (503) and an import already open (409) each refuse at request
    /// time and write nothing; locked / busy refuse before the file ever reaches the phone.
    func testUploadRefusalsWriteNothing() throws {
        let before = try StoreSnapshot.take(context)
        let importModel = ImportFlowModel()
        let ctx = context
        var handed = 0
        let sink: (DesktopUpload.Request) -> DesktopImportOutcome = { handed += 1; return importModel.receiveDesktopUpload($0, context: ctx) }
        let csv = Array("a,b\n1,2\n".utf8)
        // App Lock → 423.
        var (router, auth) = makeRouter(locked: true, importSink: sink)
        var s = try pair(router, auth)
        XCTAssertEqual(router.handle(uploadRequest("?format=bank-csv&name=s.csv", cookie: s.tokenHex, csrf: s.csrfHex, body: csv)).response.status, 423)
        // The gate held → 503.
        let gate = DataOperationGate()
        let hold = gate.begin()
        (router, auth) = makeRouter(gate: gate, importSink: sink)
        s = try pair(router, auth)
        XCTAssertEqual(router.handle(uploadRequest("?format=bank-csv&name=s.csv", cookie: s.tokenHex, csrf: s.csrfHex, body: csv)).response.status, 503)
        hold.end()
        XCTAssertEqual(handed, 0, "locked / busy refuse before the hand-off")
        // An import already open → 409.
        importModel.brokerageQuestion = ImportService.PickedFile(fileName: "x.csv", data: Data("a".utf8))
        (router, auth) = makeRouter(importSink: sink)
        s = try pair(router, auth)
        XCTAssertEqual(router.handle(uploadRequest("?format=bank-csv&name=s.csv", cookie: s.tokenHex, csrf: s.csrfHex, body: csv)).response.status, 409)
        XCTAssertEqual(try StoreSnapshot.take(context), before)
    }

    /// Nearby inputs: no session (before pairing / after Disconnect) → 401; an empty body → 422.
    func testUploadNearbyInputs() throws {
        let importModel = ImportFlowModel()
        let ctx = context
        let (router, auth) = makeRouter(importSink: { importModel.receiveDesktopUpload($0, context: ctx) })
        XCTAssertEqual(router.handle(uploadRequest("?format=bank-csv&name=s.csv", cookie: nil, csrf: "00", body: Array("x".utf8))).response.status, 401)
        let s = try pair(router, auth)
        XCTAssertEqual(router.handle(uploadRequest("?format=bank-csv&name=s.csv", cookie: s.tokenHex, csrf: s.csrfHex, body: [])).response.status, 422,
                       "empty body / Content-Length 0")
        auth.disconnect()
        XCTAssertEqual(router.handle(uploadRequest("?format=bank-csv&name=s.csv", cookie: s.tokenHex, csrf: s.csrfHex, body: Array("x".utf8))).response.status, 401,
                       "the old cookie is refused after Disconnect")
    }

    // MARK: Lifecycle (model level, injectable clock, fake server)

    final class FakeServer: DesktopServing {
        var started = false
        var stopped = false
        var failed: ((String) -> Void)?
        func start(ready: @escaping (UInt16) -> Void, failed: @escaping (String) -> Void,
                   handle: @escaping (HTTPRequest) -> HTTPResponse, bodyLimit: HTTPRequestParser.BodyLimitResolver?) {
            started = true
            self.failed = failed
            ready(50_123)
        }
        func stop() { stopped = true }
    }

    private func makeModel(_ servers: @escaping (FakeServer) -> Void) -> DesktopModel {
        var env = DesktopModel.Environment()
        env.now = { [unowned self] in self.clock }
        env.resolveAddress = { _, done in done("10.0.0.5") }
        env.makeServer = { _, _ in
            let s = FakeServer()
            servers(s)
            return (s, Array(repeating: 0xAB, count: 32))
        }
        env.tickInterval = 3600
        return DesktopModel(environment: env)
    }

    func testServerStopsOnBackgroundIdleAndLock() throws {
        var last: FakeServer?
        let model = makeModel { last = $0 }
        XCTAssertEqual(model.phase, .off, "off by default")
        XCTAssertNil(last, "no server until Start")

        func start() throws -> FakeServer {
            model.start(container: container)
            XCTAssertEqual(model.phase, .running)
            XCTAssertEqual(model.running?.address, "https://10.0.0.5:50123")
            XCTAssertEqual(model.running?.fingerprintShort, "ABAB ABAB ABAB ABAB")
            XCTAssertNotNil(model.running?.code)
            return try XCTUnwrap(last)
        }

        for (phase, reason) in [(DesktopLifecycle.ScenePhase.background, DesktopLifecycle.StopReason.background),
                                (.inactive, .background)] {
            let server = try start()
            model.scenePhaseChanged(.active)
            XCTAssertEqual(model.phase, .running)
            model.scenePhaseChanged(phase)
            XCTAssertTrue(server.stopped)
            XCTAssertEqual(model.phase, .off)
            XCTAssertEqual(model.lastStop, reason)
            XCTAssertNil(model.running, "code, session and address forgotten")
        }

        // Idle: 10 minutes without a session request. Requests without the session (a LAN peer, the
        // page loading before pairing) never move the limit (Guardrails review)…
        var server = try start()
        clock += 400
        XCTAssertEqual(model.handle(request("GET", "/", host: "10.0.0.5:50123")).status, 200)
        XCTAssertEqual(model.handle(request("GET", "/api/dashboard", host: "10.0.0.5:50123")).status, 401)
        clock += 200
        model.tick()
        XCTAssertTrue(server.stopped)
        XCTAssertEqual(model.lastStop, .idle)
        // …the paired browser's requests do.
        server = try start()
        let pairCode = try XCTUnwrap(model.running?.code?.digits)
        let pairing = model.handle(request("POST", "/api/pair", host: "10.0.0.5:50123", body: "{\"code\":\"\(pairCode)\"}"))
        XCTAssertEqual(pairing.status, 200)
        let idleToken = try XCTUnwrap(pairing.header("set-cookie")?.split(separator: ";").first?.split(separator: "=").last.map(String.init))
        clock += 400
        XCTAssertEqual(model.handle(request("GET", "/api/session", host: "10.0.0.5:50123", cookie: idleToken)).status, 200)
        clock += 599
        model.tick()
        XCTAssertEqual(model.phase, .running)
        clock += 1
        model.tick()
        XCTAssertTrue(server.stopped)
        XCTAssertEqual(model.lastStop, .idle)

        // Device lock, App Lock, leaving the screen, Stop.
        server = try start()
        model.deviceWillLock()
        XCTAssertTrue(server.stopped)
        XCTAssertEqual(model.lastStop, .deviceLocked)
        server = try start()
        model.appLockChanged(isLocked: true)
        XCTAssertTrue(server.stopped)
        XCTAssertEqual(model.lastStop, .appLocked)
        model.start(container: container)
        XCTAssertEqual(model.phase, .off, "can't start while App Lock is engaged")
        model.appLockChanged(isLocked: false)
        server = try start()
        model.screenClosed()
        XCTAssertTrue(server.stopped)
        XCTAssertEqual(model.lastStop, .left)
        server = try start()
        model.stop(.user)
        XCTAssertTrue(server.stopped)

        // The Wi-Fi going away (the server reports it) stops too.
        server = try start()
        server.failed?("this iPhone left the Wi-Fi network.")
        XCTAssertEqual(model.phase, .off)
        XCTAssertEqual(model.lastStop, .wifiLost)

        // 5 wrong codes stop it (just after the 5th answer is written).
        server = try start()
        for _ in 0..<5 {
            _ = model.handle(request("POST", "/api/pair", host: "10.0.0.5:50123", body: "{\"code\":\"abc\"}"))
        }
        XCTAssertEqual(model.running?.wrongAttempts, 4)
        let stopped = expectation(description: "stopped")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { stopped.fulfill() }
        wait(for: [stopped], timeout: 3)
        XCTAssertTrue(server.stopped)
        XCTAssertEqual(model.lastStop, .tooManyAttempts)

        // Pairing shows the client; Disconnect invalidates the token and shows a new code.
        server = try start()
        let code = try XCTUnwrap(model.running?.code)
        let paired = model.handle(request("POST", "/api/pair", host: "10.0.0.5:50123", body: "{\"code\":\"\(code.digits)\"}"))
        XCTAssertEqual(paired.status, 200)
        XCTAssertEqual(model.running?.client, "Safari on Mac")
        let token = try XCTUnwrap(paired.header("set-cookie")?.split(separator: ";").first?.split(separator: "=").last.map(String.init))
        XCTAssertEqual(model.handle(request("GET", "/api/dashboard", host: "10.0.0.5:50123", cookie: token)).status, 200)
        model.disconnect()
        XCTAssertNil(model.running?.client)
        XCTAssertNotNil(model.running?.code)
        XCTAssertEqual(model.handle(request("GET", "/api/dashboard", host: "10.0.0.5:50123", cookie: token)).status, 401)
        model.stop(.user)
    }

    // MARK: Certificate and TLS

    func testCertificateParsesAndIsTrustedForItsAddress() throws {
        let identity = try DesktopIdentity.load(ipv4: "127.0.0.1", names: .tests)
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(identity.certificateDER) as CFData), "Security parses it")
        XCTAssertEqual(SecCertificateCopySubjectSummary(certificate) as String?, "My Private Tally on iPhone")
        // The identity's key is the certificate's key.
        var idCert: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(identity.identity, &idCert), errSecSuccess)
        XCTAssertEqual(idCert.map { [UInt8](SecCertificateCopyData($0) as Data) }, identity.certificateDER)
        // Apple's TLS server policy accepts it for its address once the user trusts it (SAN, EKU, validity).
        var trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "127.0.0.1" as CFString), &trust), errSecSuccess)
        let t = try XCTUnwrap(trust)
        SecTrustSetAnchorCertificates(t, [certificate] as CFArray)
        var error: CFError?
        XCTAssertTrue(SecTrustEvaluateWithError(t, &error), "\(String(describing: error))")
        // …and not for another address.
        var other: SecTrust?
        SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, "127.0.0.2" as CFString), &other)
        SecTrustSetAnchorCertificates(other!, [certificate] as CFArray)
        XCTAssertFalse(SecTrustEvaluateWithError(other!, nil))
        // Reused while the address is the same; replaced for a new address (same key).
        let again = try DesktopIdentity.load(ipv4: "127.0.0.1", names: .tests)
        XCTAssertEqual(again.certificateDER, identity.certificateDER)
        let moved = try DesktopIdentity.load(ipv4: "10.1.2.3", names: .tests)
        XCTAssertNotEqual(moved.certificateDER, identity.certificateDER)
        XCTAssertEqual(SelfSignedCertificate.ipv4(of: moved.certificateDER), [10, 1, 2, 3])
        XCTAssertEqual(identity.sha256, Array(SHA256.hash(data: Data(identity.certificateDER))))
    }

    /// The real listener on the simulator's loopback (DEBUG-only interface), a URLSession client that
    /// trusts exactly this certificate: TLS 1.2+, no data before pairing, pairing, data after, stop.
    func testLoopbackServerOverTLS() async throws {
        _ = try DesktopIdentity.load(ipv4: "127.0.0.1", names: .tests) // make sure the test identity exists
        var env = DesktopModel.Environment()
        env.interface = .desktopLoopbackForTestsOnly
        env.makeServer = { ip, interface in
            let identity = try DesktopIdentity.load(ipv4: ip, names: .tests)
            return (DesktopServer(identity: identity.identity, ipv4: ip, interface: interface), identity.sha256)
        }
        let model = DesktopModel(environment: env)
        model.start(container: container)
        for _ in 0..<50 where model.phase != .running { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(model.phase, .running, "\(String(describing: model.lastStop))")
        let running = try XCTUnwrap(model.running)
        let base = try XCTUnwrap(URL(string: running.address))
        XCTAssertTrue(running.address.hasPrefix("https://127.0.0.1:"))
        let expected = try DesktopIdentity.load(ipv4: "127.0.0.1", names: .tests).sha256

        let delegate = PinningDelegate(sha256: expected)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        func send(_ path: String, method: String = "GET", cookie: String? = nil, csrf: String? = nil, body: String? = nil) async throws
            -> (Int, HTTPURLResponse, String) {
            var r = URLRequest(url: URL(string: path, relativeTo: base)!)
            r.httpMethod = method
            if let cookie { r.setValue("\(DesktopRouter.cookieName)=\(cookie)", forHTTPHeaderField: "Cookie") }
            if let csrf { r.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token") }
            if let body {
                r.httpBody = Data(body.utf8)
                r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await session.data(for: r)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            return (http.statusCode, http, String(decoding: data, as: UTF8.self))
        }

        let denied = try await send("/api/dashboard")
        XCTAssertEqual(denied.0, 401)
        XCTAssertFalse(denied.2.contains("Blue Bottle"))
        let page = try await send("/")
        XCTAssertEqual(page.0, 200)
        XCTAssertEqual(page.1.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertTrue(page.1.value(forHTTPHeaderField: "Content-Security-Policy")?.hasPrefix("default-src 'self'") ?? false)
        XCTAssertTrue(page.2.contains("My Private Tally"))

        let code = try XCTUnwrap(running.code)
        let paired = try await send("/api/pair", method: "POST", body: "{\"code\":\"\(code.digits)\"}")
        XCTAssertEqual(paired.0, 200)
        let setCookie = try XCTUnwrap(paired.1.value(forHTTPHeaderField: "Set-Cookie"))
        XCTAssertTrue(setCookie.contains("HttpOnly") && setCookie.contains("Secure") && setCookie.contains("SameSite=Strict"))
        let token = String(setCookie.split(separator: ";")[0].split(separator: "=")[1])
        let data = try await send("/api/transactions?month=2026-11", cookie: token)
        XCTAssertEqual(data.0, 200)
        XCTAssertTrue(data.2.contains("Blue Bottle"))
        XCTAssertNotNil(model.running?.client)
        let version = try XCTUnwrap(delegate.tlsVersion)
        XCTAssertTrue(version == .TLSv13 || version == .TLSv12, "\(version)")

        model.stop(.user)
        try await Task.sleep(nanoseconds: 300_000_000)
        do {
            let after = try await send("/api/transactions", cookie: token)
            XCTFail("still answering after Stop: \(after.0)")
        } catch {
            // Connection refused / reset: the listener is gone.
        }
    }
}

/// Trusts only the server certificate with this SHA-256 (the fingerprint the phone shows).
private final class PinningDelegate: NSObject, URLSessionTaskDelegate {
    let sha256: [UInt8]
    private let lock = NSLock()
    private var version: tls_protocol_version_t?
    var tlsVersion: tls_protocol_version_t? { lock.lock(); defer { lock.unlock() }; return version }

    init(sha256: [UInt8]) { self.sha256 = sha256 }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
              Array(SHA256.hash(data: SecCertificateCopyData(leaf) as Data)) == sha256 else {
            return completionHandler(.cancelAuthenticationChallenge, nil)
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let v = metrics.transactionMetrics.last?.negotiatedTLSProtocolVersion else { return }
        lock.lock()
        version = v
        lock.unlock()
    }
}
