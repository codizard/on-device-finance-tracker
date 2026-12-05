import XCTest
@testable import FinanceCore

final class BackupCodecTests: XCTestCase {
    private func sampleDocument() -> BackupDocument {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000.125) // ms precision survives (binary-exact fraction)
        let checking = Account(name: "Checking", type: .checking, openingBalance: TestSupport.dec("1000.10"), createdAt: t0)
        let card = Account(name: "Card", type: .creditCard, openingBalance: TestSupport.dec("-0.3"), isArchived: true,
                           sortOrder: 1, createdAt: t0)
        let food = Category(name: "Food", symbolName: "fork.knife", colorHex: "#FF9500")
        let groceries = Category(name: "Groceries", parentId: food.id, sortOrder: 2)
        let rule = RecurringRule(name: "Rent", amount: TestSupport.dec("2150.99"), type: .expense, categoryId: food.id,
                                 accountId: checking.id, merchant: "Landlord", frequency: .custom(every: 2, unit: .week),
                                 startDate: TestSupport.date(2026, 1, 31), endDate: TestSupport.date(2027, 1, 31),
                                 mode: .remind, lastProcessedDate: TestSupport.date(2026, 9, 30))
        let txs = [
            // Values that drift through Double: 0.1, 0.3 sums, many digits.
            Transaction(date: TestSupport.date(2026, 10, 4), amount: TestSupport.dec("0.1"), type: .expense,
                        categoryId: groceries.id, merchant: "Whole \"Foods\"", accountId: card.id, notes: "line1\nline2",
                        receipt: ReceiptAttachment(fileName: "r/1.jpg", createdAt: t0, ocrText: "TOTAL 0.10"),
                        tags: ["a", "b"], recurringRuleId: rule.id, createdAt: t0, updatedAt: t0.addingTimeInterval(5)),
            Transaction(date: TestSupport.date(2026, 10, 5), amount: TestSupport.dec("12345678901234.56789"), type: .transfer,
                        accountId: checking.id, toAccountId: card.id, createdAt: t0),
        ]
        return BackupDocument(exportedAt: t0, accounts: [checking, card], categories: [food, groceries], transactions: txs,
                              recurringRules: [rule], budgets: [Budget(categoryId: food.id, monthlyLimit: TestSupport.dec("650.35"))],
                              settings: ["currency": "USD", "appLock": "true"])
    }

    func testRoundTripIsExact() throws {
        let doc = sampleDocument()
        let data = try BackupCodec.encode(doc)
        let back = try BackupCodec.decode(data)
        XCTAssertEqual(back, doc)
        // And re-encoding is byte-identical (stable, sorted keys).
        XCTAssertEqual(try BackupCodec.encode(back), data)
    }

    func testAmountsAreStringsDatesISOAndKeysSorted() throws {
        let json = String(decoding: try BackupCodec.encode(sampleDocument()), as: UTF8.self)
        XCTAssertTrue(json.contains("\"amount\" : \"0.1\""), json)
        XCTAssertTrue(json.contains("\"amount\" : \"12345678901234.56789\""))
        XCTAssertTrue(json.contains("\"openingBalance\" : \"-0.3\""))
        XCTAssertTrue(json.contains("\"monthlyLimit\" : \"650.35\""))
        XCTAssertTrue(json.contains("\"schemaVersion\" : 5"))
        XCTAssertTrue(json.contains("\"exportedAt\" : \"2026-09-21T"), json)
        XCTAssertTrue(json.contains(".125Z\""))
        XCTAssertTrue(json.contains("\n  \"")) // pretty printed
        let keys = ["accounts", "budgets", "categories", "exportedAt", "recurringRules", "schemaVersion", "settings", "transactions"]
        let positions = keys.map { json.range(of: "\n  \"\($0)\"")!.lowerBound }
        XCTAssertEqual(positions, positions.sorted())
    }

    /// v3 (portfolio P1): kinds and values round-trip exactly; unknown kinds and sources are kept.
    func testV3ValuationsAndKindsRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000.125)
        let k = Account(name: "401(k)", type: .investment, createdAt: t0, investmentKindRaw: "retirement401k")
        let future = Account(name: "Future", type: .investment, createdAt: t0, investmentKindRaw: "futureKind")
        let values = [
            Valuation(accountId: k.id, date: t0, value: TestSupport.dec("98400.12"), note: "Q3 – statement", createdAt: t0,
                      updatedAt: t0.addingTimeInterval(1)),
            Valuation(accountId: future.id, date: t0, value: TestSupport.dec("999999999999.99"), sourceRaw: "laterSource",
                      createdAt: t0, updatedAt: t0),
        ]
        let doc = BackupDocument(exportedAt: t0, accounts: [k, future], valuations: values)
        let data = try BackupCodec.encode(doc)
        let back = try BackupCodec.decode(data)
        XCTAssertEqual(back, doc)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"investmentKind\" : \"futureKind\""))
        XCTAssertTrue(json.contains("\"value\" : \"999999999999.99\""))
        XCTAssertTrue(json.contains("\"source\" : \"laterSource\""))
        XCTAssertEqual(json.components(separatedBy: "\"source\"").count, 2, "manual is omitted")
    }

    /// ACC-GR-6 (A2): negative balance updates round-trip exactly through backup v4's money strings
    /// (−1,203.10; −999,999,999,999.99; a +25.00 credit), source verbatim; no new key.
    func testNegativeBalanceUpdatesRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000.125)
        let card = Account(name: "Visa", type: .creditCard, createdAt: t0)
        let checking = Account(name: "Checking", type: .checking, createdAt: t0)
        let points = [
            Valuation(accountId: card.id, date: t0, value: TestSupport.dec("-1203.10"), sourceRaw: Valuation.balanceSource,
                      createdAt: t0, updatedAt: t0),
            Valuation(accountId: checking.id, date: t0, value: TestSupport.dec("-999999999999.99"), note: "overdraft – ünï",
                      sourceRaw: Valuation.balanceSource, createdAt: t0, updatedAt: t0.addingTimeInterval(2)),
            Valuation(accountId: card.id, date: t0.addingTimeInterval(86_400), value: 25, sourceRaw: Valuation.balanceSource,
                      createdAt: t0, updatedAt: t0),
            Valuation(accountId: checking.id, date: t0, value: 7, sourceRaw: "balanceScreenshot", createdAt: t0, updatedAt: t0),
        ]
        let doc = BackupDocument(exportedAt: t0, accounts: [card, checking], valuations: points)
        let data = try BackupCodec.encode(doc)
        XCTAssertEqual(try BackupCodec.decode(data), doc)
        let json = String(decoding: data, as: UTF8.self)
        for key in ["\"value\" : \"-1203.1\"", "\"value\" : \"-999999999999.99\"", "\"value\" : \"25\"",
                    "\"source\" : \"balance\"", "\"source\" : \"balanceScreenshot\"", "\"schemaVersion\" : 5"] {
            XCTAssertTrue(json.contains(key), key)
        }
    }

    /// v4 (portfolio P2): holdings and positionsImportKey round-trip every field, texts exactly.
    func testV4HoldingsRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000.125)
        let a = Account(name: "Brokerage", type: .investment, createdAt: t0, investmentKindRaw: "brokerage",
                        positionsImportKey: "schwab:123")
        let v = Valuation(accountId: a.id, date: t0, value: TestSupport.dec("100.5"), sourceRaw: Valuation.positionsFileSource,
                          createdAt: t0, updatedAt: t0)
        let hs = [
            Holding(valuationId: v.id, accountId: a.id, symbol: "BTC", name: "Bitcoin", quantityText: "0.123456789012",
                    priceText: "100", value: TestSupport.dec("12.35"), costBasisText: "10.10", kindRaw: "security",
                    sortOrder: 0, createdAt: t0),
            Holding(valuationId: v.id, accountId: a.id, symbol: "", name: "Cash", value: TestSupport.dec("88.15"),
                    kindRaw: "cash", sortOrder: 1, createdAt: t0),
        ]
        let doc = BackupDocument(exportedAt: t0, accounts: [a], valuations: [v], holdings: hs)
        let data = try BackupCodec.encode(doc)
        XCTAssertEqual(try BackupCodec.decode(data), doc)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"costBasis\" : \"10.10\""), "text written as stored, not re-formatted")
        XCTAssertTrue(json.contains("\"positionsImportKey\" : \"schwab:123\""))
        XCTAssertEqual(json.components(separatedBy: "\"positionsImportKey\"").count, 2)
        // An account without a key has none on the wire.
        let plain = String(decoding: try BackupCodec.encode(sampleDocument()), as: UTF8.self)
        XCTAssertFalse(plain.contains("positionsImportKey"))
        XCTAssertTrue(plain.contains("\"holdings\" : ["))
    }

    /// A v2 file (0.3 app) has no valuations and no kinds: it loads with none.
    func testV2FileLoadsWithoutValues() throws {
        var doc = sampleDocument()
        doc.schemaVersion = 2
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try BackupCodec.encode(doc)) as? [String: Any])
        object["valuations"] = nil
        let v2 = try JSONSerialization.data(withJSONObject: object)
        XCTAssertFalse(String(decoding: v2, as: UTF8.self).contains("valuations"))
        XCTAssertFalse(String(decoding: v2, as: UTF8.self).contains("investmentKind"))
        let back = try BackupCodec.decode(v2)
        XCTAssertEqual(back.valuations, [])
        XCTAssertEqual(back.accounts.map(\.investmentKindRaw), ["", ""])
        XCTAssertEqual(back.accounts, doc.accounts)
    }

    func testRejectsFutureSchemaVersionWithClearError() throws {
        var doc = sampleDocument()
        doc.schemaVersion = 6
        let data = try BackupCodec.encode(doc)
        XCTAssertThrowsError(try BackupCodec.decode(data)) { error in
            XCTAssertEqual(error as? BackupError, .unsupportedSchemaVersion(found: 6, supported: 5))
            XCTAssertTrue((error as? LocalizedError)?.errorDescription?.contains("version 6") == true)
        }
    }

    /// ACC-GR-11 (A3): v5 round-trips every account field — institution (empty, non-ASCII, 200
    /// characters), loan / property and their kinds, a type and a kind from a newer build — and writes
    /// `type` verbatim and `institution` always.
    func testV5InstitutionAndNewTypesRoundTrip() throws {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000.125)
        let long = String(repeating: "Ü", count: 200)
        let accounts = [
            Account(name: "Chase Checking", type: .checking, createdAt: t0, institution: "Chase"),
            Account(name: "Mortgage", type: .loan, openingBalance: TestSupport.dec("-1.5"), createdAt: t0,
                    investmentKindRaw: LoanKind.mortgage.rawValue, institution: "Rocket Mortgage"),
            Account(name: "Home", type: .property, createdAt: t0, investmentKindRaw: PropertyKind.home.rawValue),
            Account(name: "Car loan", type: .loan, createdAt: t0, investmentKindRaw: "futureLoanKind", institution: long),
            Account(name: "Spaceship", type: .other, createdAt: t0, institution: "Crédit Agricole", typeRaw: "futureType"),
            Account(name: "Cash", type: .cash, createdAt: t0),
        ]
        let doc = BackupDocument(exportedAt: t0, accounts: accounts)
        let data = try BackupCodec.encode(doc)
        let back = try BackupCodec.decode(data)
        XCTAssertEqual(back, doc)
        XCTAssertEqual(back.accounts.map(\.typeRaw), ["checking", "loan", "property", "loan", "futureType", "cash"])
        XCTAssertEqual(back.accounts[4].type, .other, "an unknown type reads as Other")
        XCTAssertEqual(back.accounts.map(\.institution), ["Chase", "Rocket Mortgage", "", long, "Crédit Agricole", ""])
        XCTAssertEqual(back.accountsOfUnknownType, 1)
        XCTAssertEqual(back.unknownTypeNote, "1 account of a type this version doesn't know is shown as Other.")
        XCTAssertNil(sampleDocument().unknownTypeNote)
        var two = back
        two.accounts[0].typeRaw = "laterType"
        XCTAssertEqual(two.unknownTypeNote, "2 accounts of a type this version doesn't know are shown as Other.")
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(json.components(separatedBy: "\"institution\"").count, 7, "institution is always written")
        for key in ["\"type\" : \"futureType\"", "\"type\" : \"loan\"", "\"type\" : \"property\"",
                    "\"investmentKind\" : \"futureLoanKind\"", "\"investmentKind\" : \"home\"", "\"institution\" : \"\"",
                    "\"schemaVersion\" : 5"] {
            XCTAssertTrue(json.contains(key), key)
        }
        XCTAssertEqual(try BackupCodec.encode(back), data, "re-encoding is byte-identical")
    }

    /// ACC-GR-11 (A3): an older format can't hold A3's data, so writing it is refused — never a v4
    /// file without the bank names or with a `loan` a v4 reader fails on. Without them a v4 file is
    /// written as before (no `institution` key).
    func testOlderVersionCannotHoldA3Data() throws {
        let t0 = Date(timeIntervalSince1970: 1_790_000_000.125)
        for (account, reason) in [
            (Account(name: "Mortgage", type: .loan, createdAt: t0), "loans, property or newer account types"),
            (Account(name: "Home", type: .property, createdAt: t0), "loans, property or newer account types"),
            (Account(name: "X", type: .other, createdAt: t0, typeRaw: "futureType"), "loans, property or newer account types"),
            (Account(name: "Chase", type: .checking, createdAt: t0, institution: "Chase"), "bank / brokerage names"),
        ] {
            for version in 1...4 {
                XCTAssertThrowsError(try BackupCodec.encode(BackupDocument(schemaVersion: version, exportedAt: t0,
                                                                           accounts: [account]))) { error in
                    XCTAssertEqual(error as? BackupError, .cannotWriteOlderVersion(version, reason: reason), account.name)
                }
            }
        }
        var doc = sampleDocument()
        doc.schemaVersion = 4
        let v4 = String(decoding: try BackupCodec.encode(doc), as: UTF8.self)
        XCTAssertFalse(v4.contains("institution"))
        XCTAssertEqual(try BackupCodec.decode(Data(v4.utf8)).accounts, doc.accounts)
    }

    func testRejectsNonBackupsAndBadAmounts() throws {
        XCTAssertThrowsError(try BackupCodec.decode(Data("{\"hello\":1}".utf8))) {
            XCTAssertEqual($0 as? BackupError, .invalidSchemaVersion)
        }
        XCTAssertThrowsError(try BackupCodec.decode(Data("not json".utf8))) {
            XCTAssertEqual($0 as? BackupError, .invalidSchemaVersion)
        }
        XCTAssertThrowsError(try BackupCodec.decode(Data("{\"schemaVersion\":0}".utf8))) {
            XCTAssertEqual($0 as? BackupError, .invalidSchemaVersion)
        }
        let bad = String(decoding: try BackupCodec.encode(sampleDocument()), as: UTF8.self)
            .replacingOccurrences(of: "\"650.35\"", with: "\"6x5\"")
        XCTAssertThrowsError(try BackupCodec.decode(Data(bad.utf8))) {
            XCTAssertEqual($0 as? BackupError, .invalidAmount("6x5"))
        }
        let truncated = "{\"schemaVersion\":1,\"exportedAt\":\"2026-10-05T00:00:00Z\"}"
        XCTAssertThrowsError(try BackupCodec.decode(Data(truncated.utf8))) { error in
            guard case .malformed? = error as? BackupError else { return XCTFail("\(error)") }
        }
    }

    func testDecodesV01BackupWithoutNeedsReviewAsFalse() throws {
        // Transaction exactly as written by v0.1.0 (no needsReview key).
        let json = """
        {"schemaVersion":1,"exportedAt":"2026-10-05T12:00:00Z","accounts":[],"categories":[],"recurringRules":[],
         "budgets":[],"settings":{},"transactions":[
          {"id":"11111111-1111-4111-8111-111111111111","date":"2026-10-04T09:00:00.000Z","amount":"24.82","type":"expense",
           "merchant":"Whole Foods","accountId":"22222222-2222-4222-8222-222222222222","notes":"","tags":[],
           "createdAt":"2026-10-04T09:00:00.000Z","updatedAt":"2026-10-04T09:00:00.000Z"}]}
        """
        let doc = try BackupCodec.decode(Data(json.utf8))
        let t = try XCTUnwrap(doc.transactions.first)
        XCTAssertFalse(t.needsReview)
        XCTAssertEqual(t.amount, TestSupport.dec("24.82"))
        XCTAssertNil(t.categoryId)

        // And a flagged transaction survives a round trip.
        var flagged = doc
        flagged.transactions[0].needsReview = true
        XCTAssertTrue(try BackupCodec.decode(BackupCodec.encode(flagged)).transactions[0].needsReview)
    }

    func testAcceptsDatesWithoutFractionalSeconds() throws {
        let json = """
        {"schemaVersion":1,"exportedAt":"2026-10-05T12:00:00Z","accounts":[],"categories":[],"transactions":[],
         "recurringRules":[],"budgets":[],"settings":{}}
        """
        let doc = try BackupCodec.decode(Data(json.utf8))
        XCTAssertEqual(doc.exportedAt, TestSupport.date(2026, 10, 5, 12))
        // A version-1 (0.2) file still loads.
        XCTAssertEqual(doc, BackupDocument(schemaVersion: 1, exportedAt: TestSupport.date(2026, 10, 5, 12)))
    }
}
