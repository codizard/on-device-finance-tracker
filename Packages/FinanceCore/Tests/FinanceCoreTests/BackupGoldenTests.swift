import XCTest
@testable import FinanceCore

/// Golden backup files of every released format (GR-6, PORT-GR-7/10). Written by hand to the
/// documented format (docs/DATA_FORMAT.md) and frozen here: a renamed key or a changed raw value
/// makes one of them stop decoding as written. Never regenerate them from new code.
final class BackupGoldenTests: XCTestCase {
    private func iso(_ s: String) -> Date { BackupCodec.parseISO(s)! }
    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    /// v1 (0.1 / 0.2): no owner, no partnerName, a transaction without needsReview.
    static let v1 = """
    {
      "accounts" : [ { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "11111111-1111-4111-8111-111111111111",
                       "isArchived" : false, "name" : "Chase Checking", "openingBalance" : "1250.10", "sortOrder" : 0,
                       "type" : "checking" } ],
      "budgets" : [ { "categoryId" : "22222222-2222-4222-8222-222222222222", "id" : "33333333-3333-4333-8333-333333333333",
                      "monthlyLimit" : "600" } ],
      "categories" : [ { "colorHex" : "#34C759", "id" : "22222222-2222-4222-8222-222222222222", "isArchived" : false,
                         "name" : "Groceries", "sortOrder" : 0, "symbolName" : "cart.fill" } ],
      "exportedAt" : "2026-09-21T14:13:20.000Z",
      "recurringRules" : [ { "accountId" : "11111111-1111-4111-8111-111111111111", "amount" : "2000",
                             "frequency" : { "custom" : { "every" : 2, "unit" : "week" } },
                             "id" : "44444444-4444-4444-8444-444444444444", "isActive" : true, "merchant" : "Landlord",
                             "mode" : "remind", "name" : "Rent", "startDate" : "2026-01-31T12:00:00.000Z", "type" : "expense" } ],
      "schemaVersion" : 1,
      "settings" : { "appLockEnabled" : "false", "currencyCode" : "USD" },
      "transactions" : [ { "accountId" : "11111111-1111-4111-8111-111111111111", "amount" : "24.82",
                           "categoryId" : "22222222-2222-4222-8222-222222222222", "createdAt" : "2026-09-21T14:13:20.000Z",
                           "date" : "2026-09-21T14:13:20.000Z", "id" : "55555555-5555-4555-8555-555555555555",
                           "merchant" : "Costco", "notes" : "", "tags" : [ "family" ], "type" : "expense",
                           "updatedAt" : "2026-09-21T14:13:20.000Z" } ]
    }
    """

    /// v2 (0.3): owner, partnerName, a twice-a-month rule.
    static let v2 = """
    {
      "accounts" : [ { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "11111111-1111-4111-8111-111111111111",
                       "isArchived" : false, "name" : "Sam's Visa", "openingBalance" : "-200.55", "owner" : "partner",
                       "sortOrder" : 0, "type" : "creditCard" } ],
      "budgets" : [ ],
      "categories" : [ ],
      "exportedAt" : "2026-10-09T08:00:00.125Z",
      "recurringRules" : [ { "accountId" : "11111111-1111-4111-8111-111111111111", "amount" : "3150",
                             "frequency" : { "semiMonthly" : { "firstDay" : 15, "secondDay" : 31 } },
                             "id" : "44444444-4444-4444-8444-444444444444", "isActive" : true, "merchant" : "Payroll",
                             "mode" : "autoCreate", "name" : "Pay", "startDate" : "2026-01-15T12:00:00.000Z", "type" : "income" } ],
      "schemaVersion" : 2,
      "settings" : { "appLockEnabled" : "false", "currencyCode" : "USD", "partnerName" : "Sam" },
      "transactions" : [ ]
    }
    """

    /// v3 (portfolio P1): investmentKind (incl. one unknown), valuations with every field.
    static let v3 = """
    {
      "accounts" : [ { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "11111111-1111-4111-8111-111111111111",
                       "investmentKind" : "retirement401k", "isArchived" : false, "name" : "Fidelity 401(k)",
                       "openingBalance" : "0", "owner" : "me", "sortOrder" : 0, "type" : "investment" },
                     { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "66666666-6666-4666-8666-666666666666",
                       "investmentKind" : "futureKind", "isArchived" : false, "name" : "Future",
                       "openingBalance" : "0", "owner" : "joint", "sortOrder" : 1, "type" : "investment" } ],
      "budgets" : [ ],
      "categories" : [ ],
      "exportedAt" : "2026-10-12T08:00:00.000Z",
      "recurringRules" : [ ],
      "schemaVersion" : 3,
      "settings" : { "appLockEnabled" : "false", "currencyCode" : "USD", "partnerName" : "" },
      "transactions" : [ ],
      "valuations" : [ { "accountId" : "11111111-1111-4111-8111-111111111111", "createdAt" : "2026-10-01T12:00:00.000Z",
                         "date" : "2026-10-01T12:00:00.000Z", "id" : "77777777-7777-4777-8777-777777777777",
                         "note" : "Q3 – statement", "updatedAt" : "2026-10-02T09:30:00.250Z", "value" : "98400.12" },
                       { "accountId" : "66666666-6666-4666-8666-666666666666", "createdAt" : "2026-10-01T12:00:00.000Z",
                         "date" : "2026-10-01T12:00:00.000Z", "id" : "88888888-8888-4888-8888-888888888888",
                         "source" : "laterSource", "updatedAt" : "2026-10-01T12:00:00.000Z", "value" : "999999999999.99" } ]
    }
    """

    /// v4 (portfolio P2): holdings of every kind (incl. an unknown one), exact long texts, a negative
    /// pending value, cost basis present/absent, an orphan holding, `positionsImportKey`.
    static let v4 = """
    {
      "accounts" : [ { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "11111111-1111-4111-8111-111111111111",
                       "investmentKind" : "brokerage", "isArchived" : false, "name" : "Fidelity Brokerage",
                       "openingBalance" : "0", "owner" : "me", "positionsImportKey" : "fidelity:5678", "sortOrder" : 0,
                       "type" : "investment" } ],
      "budgets" : [ ],
      "categories" : [ ],
      "exportedAt" : "2026-10-13T08:00:00.000Z",
      "holdings" : [ { "accountId" : "11111111-1111-4111-8111-111111111111", "costBasis" : "42000",
                       "createdAt" : "2026-10-12T12:00:00.000Z", "id" : "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                       "kind" : "security", "name" : "VANGUARD INDEX FDS TOTAL STK MKT", "price" : "245.2",
                       "quantity" : "212.5", "sortOrder" : 0, "symbol" : "VTI",
                       "valuationId" : "77777777-7777-4777-8777-777777777777", "value" : "52105" },
                     { "accountId" : "11111111-1111-4111-8111-111111111111",
                       "createdAt" : "2026-10-12T12:00:00.000Z", "id" : "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
                       "kind" : "security", "name" : "Bitcoin", "price" : "61234.5678",
                       "quantity" : "0.123456789012", "sortOrder" : 1, "symbol" : "BTC",
                       "valuationId" : "77777777-7777-4777-8777-777777777777", "value" : "7559.83" },
                     { "accountId" : "11111111-1111-4111-8111-111111111111",
                       "createdAt" : "2026-10-12T12:00:00.000Z", "id" : "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                       "kind" : "cash", "name" : "HELD IN MONEY MARKET", "sortOrder" : 2, "symbol" : "SPAXX",
                       "valuationId" : "77777777-7777-4777-8777-777777777777", "value" : "4210.11" },
                     { "accountId" : "11111111-1111-4111-8111-111111111111",
                       "createdAt" : "2026-10-12T12:00:00.000Z", "id" : "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
                       "kind" : "pending", "name" : "", "sortOrder" : 3, "symbol" : "Pending Activity",
                       "valuationId" : "77777777-7777-4777-8777-777777777777", "value" : "-120.5" },
                     { "accountId" : "11111111-1111-4111-8111-111111111111", "costBasis" : "12345678901234567890.123456789012345678",
                       "createdAt" : "2026-10-12T12:00:00.000Z", "id" : "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
                       "kind" : "futureKind", "name" : "Orphan", "quantity" : "1", "sortOrder" : 4, "symbol" : "",
                       "valuationId" : "99999999-9999-4999-8999-999999999999", "value" : "1" } ],
      "recurringRules" : [ ],
      "schemaVersion" : 4,
      "settings" : { "appLockEnabled" : "false", "currencyCode" : "USD", "partnerName" : "" },
      "transactions" : [ ],
      "valuations" : [ { "accountId" : "11111111-1111-4111-8111-111111111111", "createdAt" : "2026-10-12T12:00:00.000Z",
                         "date" : "2026-10-12T12:00:00.000Z", "id" : "77777777-7777-4777-8777-777777777777",
                         "note" : "Imported from Fidelity file", "source" : "positionsFile",
                         "updatedAt" : "2026-10-12T12:00:00.000Z", "value" : "63754.44" } ]
    }
    """

    /// v4 written by A2 (ACC-GR-14): balance updates on a checking account and a card (negative, a
    /// credit, 12 integer digits), a same-day value + balance update on an account whose type changed,
    /// a future source. The SAME v4 keys as before (no new key): an older v4 reader (P2a … I1b)
    /// decodes it with its own rules and keeps every balance update verbatim.
    static let v4WithBalanceUpdates = """
    {
      "accounts" : [ { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "11111111-1111-4111-8111-111111111111",
                       "investmentKind" : "", "isArchived" : false, "name" : "Chase Checking",
                       "openingBalance" : "1000", "owner" : "me", "positionsImportKey" : "", "sortOrder" : 0,
                       "type" : "checking" },
                     { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "22222222-2222-4222-8222-222222222222",
                       "investmentKind" : "", "isArchived" : false, "name" : "Sapphire",
                       "openingBalance" : "0", "owner" : "partner", "positionsImportKey" : "", "sortOrder" : 1,
                       "type" : "creditCard" },
                     { "createdAt" : "2026-09-21T14:13:20.000Z", "id" : "33333333-3333-4333-8333-333333333333",
                       "investmentKind" : "brokerage", "isArchived" : false, "name" : "Was checking",
                       "openingBalance" : "0", "owner" : "joint", "positionsImportKey" : "", "sortOrder" : 2,
                       "type" : "investment" } ],
      "budgets" : [ ],
      "categories" : [ ],
      "exportedAt" : "2026-10-24T08:00:00.000Z",
      "holdings" : [ ],
      "recurringRules" : [ ],
      "schemaVersion" : 4,
      "settings" : { "appLockEnabled" : "false", "currencyCode" : "USD", "partnerName" : "Sam" },
      "transactions" : [ ],
      "valuations" : [ { "accountId" : "11111111-1111-4111-8111-111111111111", "createdAt" : "2026-10-22T12:00:00.000Z",
                         "date" : "2026-10-22T12:00:00.000Z", "id" : "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                         "note" : "", "source" : "balance", "updatedAt" : "2026-10-22T18:30:00.000Z", "value" : "558" },
                       { "accountId" : "11111111-1111-4111-8111-111111111111", "createdAt" : "2026-10-01T12:00:00.000Z",
                         "date" : "2026-10-01T12:00:00.000Z", "id" : "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
                         "note" : "overdraft", "source" : "balance", "updatedAt" : "2026-10-01T12:00:00.000Z",
                         "value" : "-999999999999.99" },
                       { "accountId" : "22222222-2222-4222-8222-222222222222", "createdAt" : "2026-10-22T12:00:00.000Z",
                         "date" : "2026-10-22T12:00:00.000Z", "id" : "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                         "note" : "statement", "source" : "balance", "updatedAt" : "2026-10-22T12:00:00.000Z",
                         "value" : "-1203.1" },
                       { "accountId" : "22222222-2222-4222-8222-222222222222", "createdAt" : "2026-10-23T12:00:00.000Z",
                         "date" : "2026-10-23T12:00:00.000Z", "id" : "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
                         "note" : "", "source" : "balance", "updatedAt" : "2026-10-23T12:00:00.000Z", "value" : "25" },
                       { "accountId" : "33333333-3333-4333-8333-333333333333", "createdAt" : "2026-10-20T12:00:00.000Z",
                         "date" : "2026-10-20T12:00:00.000Z", "id" : "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
                         "note" : "", "source" : "balance", "updatedAt" : "2026-10-20T12:00:00.000Z", "value" : "4512.2" },
                       { "accountId" : "33333333-3333-4333-8333-333333333333", "createdAt" : "2026-10-20T12:00:00.000Z",
                         "date" : "2026-10-20T12:00:00.000Z", "id" : "ffffffff-ffff-4fff-8fff-ffffffffffff",
                         "note" : "", "updatedAt" : "2026-10-20T12:00:00.000Z", "value" : "50000" },
                       { "accountId" : "11111111-1111-4111-8111-111111111111", "createdAt" : "2026-10-21T12:00:00.000Z",
                         "date" : "2026-10-21T12:00:00.000Z", "id" : "99999999-9999-4999-8999-999999999999",
                         "note" : "", "source" : "balanceScreenshot", "updatedAt" : "2026-10-21T12:00:00.000Z",
                         "value" : "600" } ]
    }
    """

    /// v5 (accounts & net worth A3): `institution` on every account (empty, non-ASCII, 200
    /// characters), `type` verbatim — loan and property with every kind, a type and a kind from a
    /// newer build — an archived loan and balance updates on a loan (negative) and a property.
    static let v5: String = {
        let long = String(repeating: "Ü", count: 200)
        func account(_ n: Int, _ name: String, _ type: String, _ kind: String?, _ institution: String,
                     archived: Bool = false, opening: String = "0") -> String {
            let k = kind.map { "\"investmentKind\" : \"\($0)\", " } ?? ""
            return """
                { "createdAt" : "2026-10-25T12:00:00.000Z", "id" : "00000000-0000-4000-8000-0000000000\(String(format: "%02d", n))", \
            "institution" : "\(institution)", \(k)"isArchived" : \(archived), "name" : "\(name)", \
            "openingBalance" : "\(opening)", "owner" : "joint", "sortOrder" : \(n), "type" : "\(type)" }
            """
        }
        let accounts = [
            account(1, "Chase Checking", "checking", nil, "Chase"),
            account(2, "Rocket Mortgage", "loan", "mortgage", "Rocket Mortgage"),
            account(3, "Car", "loan", "auto", "Toyota Financial"),
            account(4, "Student", "loan", "student", "Nelnet"),
            account(5, "HELOC", "loan", "heloc", "Wells Fargo"),
            account(6, "Personal", "loan", "personal", "SoFi", archived: true, opening: "-0.01"),
            account(7, "Other loan", "loan", "other", ""),
            account(8, "Home", "property", "home", ""),
            account(9, "Vehicle", "property", "vehicle", ""),
            account(10, "Art", "property", "other", "Crédit Agricole · 共同"),
            account(11, "Spaceship", "futureType", nil, long),
            account(12, "Boat loan", "loan", "futureLoanKind", ""),
            account(13, "Fidelity 401(k)", "investment", "retirement401k", "Fidelity"),
        ].joined(separator: ",\n")
        return """
        {
          "accounts" : [
        \(accounts) ],
          "budgets" : [ ],
          "categories" : [ ],
          "exportedAt" : "2026-10-26T08:00:00.000Z",
          "holdings" : [ ],
          "recurringRules" : [ ],
          "schemaVersion" : 5,
          "settings" : { "appLockEnabled" : "false", "currencyCode" : "USD", "partnerName" : "" },
          "transactions" : [ ],
          "valuations" : [ { "accountId" : "00000000-0000-4000-8000-000000000002", "createdAt" : "2026-10-01T12:00:00.000Z",
                             "date" : "2026-10-01T12:00:00.000Z", "id" : "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                             "source" : "balance", "updatedAt" : "2026-10-01T12:00:00.000Z", "value" : "-312400.00" },
                           { "accountId" : "00000000-0000-4000-8000-000000000008", "createdAt" : "2026-10-01T12:00:00.000Z",
                             "date" : "2026-10-01T12:00:00.000Z", "id" : "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
                             "note" : "Zillow", "source" : "balance", "updatedAt" : "2026-10-01T12:00:00.000Z",
                             "value" : "485000" } ]
        }
        """
    }()

    /// ACC-GR-11: every account field of the v5 golden file reads as written — the institution
    /// verbatim, every loan and property kind, the unknown type kept (read as Other) and the unknown
    /// kind kept — and re-encodes with the same values.
    func testV5DecodesEveryAccountField() throws {
        let d = try BackupCodec.decode(Data(Self.v5.utf8))
        XCTAssertEqual(d.schemaVersion, 5)
        XCTAssertEqual(d.accounts.count, 13)
        XCTAssertEqual(d.accounts.map(\.typeRaw), ["checking", "loan", "loan", "loan", "loan", "loan", "loan", "property",
                                                  "property", "property", "futureType", "loan", "investment"])
        XCTAssertEqual(d.accounts.map(\.institution), ["Chase", "Rocket Mortgage", "Toyota Financial", "Nelnet",
                                                      "Wells Fargo", "SoFi", "", "", "", "Crédit Agricole · 共同",
                                                      String(repeating: "Ü", count: 200), "", "Fidelity"])
        XCTAssertEqual(Set(d.accounts.compactMap(\.loanKind)), Set(LoanKind.allCases))
        XCTAssertEqual(Set(d.accounts.compactMap(\.propertyKind)), Set(PropertyKind.allCases))
        XCTAssertEqual(d.accounts[10].type, .other, "a type from a newer build reads as Other")
        XCTAssertEqual(d.accounts[11].investmentKindRaw, "futureLoanKind")
        XCTAssertNil(d.accounts[11].loanKind)
        XCTAssertTrue(d.accounts[5].isArchived)
        XCTAssertEqual(d.accounts[5].openingBalance, dec("-0.01"))
        XCTAssertEqual(d.accounts[0].owner, .joint)
        XCTAssertEqual(d.accountsOfUnknownType, 1)
        XCTAssertEqual(d.valuations.map(\.value), [dec("-312400"), 485_000])
        XCTAssertEqual(d.valuations.map(\.family), [.balance, .balance])
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let summary = Balances.summary(accounts: d.accounts, transactions: [], valuations: d.valuations, calendar: cal)
        XCTAssertEqual(summary.loans, dec("-312400"), "the archived loan doesn't count")
        XCTAssertEqual(summary.property, 485_000)
        let json = String(decoding: try BackupCodec.encode(d), as: UTF8.self)
        for key in ["\"type\" : \"futureType\"", "\"investmentKind\" : \"futureLoanKind\"", "\"institution\" : \"Nelnet\"",
                    "\"schemaVersion\" : 5"] {
            XCTAssertTrue(json.contains(key), key)
        }
        XCTAssertEqual(try BackupCodec.decode(BackupCodec.encode(d)), d)
    }

    /// A v5 file without an account's `institution` (a renamed or dropped key) is refused, never
    /// restored as "no bank name"; a v4 file holding a `loan` is refused (v4 has no such type).
    func testV5WithoutInstitutionIsRefused() {
        let renamed = Self.v5.replacingOccurrences(of: "\"institution\" : \"Nelnet\", ", with: "\"bank\" : \"Nelnet\", ")
        XCTAssertNotEqual(renamed, Self.v5)
        XCTAssertThrowsError(try BackupCodec.decode(Data(renamed.utf8))) { error in
            XCTAssertEqual(error as? BackupError, .malformed("missing 'institution' at accounts[3]"))
        }
        let asV4 = Self.v5.replacingOccurrences(of: "\"schemaVersion\" : 5", with: "\"schemaVersion\" : 4")
        XCTAssertThrowsError(try BackupCodec.decode(Data(asV4.utf8))) { error in
            XCTAssertEqual(error as? BackupError, .malformed("account type 'loan' at accounts[1] in a version-4 file"))
        }
    }

    /// ACC-GR-11: v1–v4 files still load — every account with institution "" and only the six
    /// released types (no loan, no property).
    func testOlderFilesLoadWithNoInstitution() throws {
        for golden in [Self.v1, Self.v2, Self.v3, Self.v4, Self.v4WithBalanceUpdates] {
            let d = try BackupCodec.decode(Data(golden.utf8))
            XCTAssertTrue(d.accounts.allSatisfy { $0.institution.isEmpty }, "v\(d.schemaVersion)")
            XCTAssertTrue(d.accounts.allSatisfy { BackupDocument.typesBeforeV5.contains($0.typeRaw) }, "v\(d.schemaVersion)")
            XCTAssertEqual(d.accountsOfUnknownType, 0)
            XCTAssertFalse(String(decoding: try BackupCodec.encode(d), as: UTF8.self).contains("institution"),
                           "re-encoded as its own version: no v5 key")
        }
    }

    /// ACC-GR-14 (B3): the v4 file with balance updates decodes with the v4 wire rules — every field
    /// verbatim (sign, 12 integer digits, unknown source) — and re-encodes to an equal document with
    /// exactly v4's keys (no new key; an older v4 reader keeps every balance update). The balance rule
    /// on the decoded data: the checking account follows its latest update, the investment its value.
    func testV4WithBalanceUpdatesRoundTrips() throws {
        let d = try BackupCodec.decode(Data(Self.v4WithBalanceUpdates.utf8))
        XCTAssertEqual(d.schemaVersion, 4)
        XCTAssertEqual(d.valuations.count, 7)
        let byId = Dictionary(d.valuations.map { ($0.id.uuidString.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byId["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"]?.value, dec("-999999999999.99"))
        XCTAssertEqual(byId["bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"]?.note, "overdraft")
        XCTAssertEqual(byId["cccccccc-cccc-4ccc-8ccc-cccccccccccc"]?.value, dec("-1203.10"))
        XCTAssertEqual(byId["dddddddd-dddd-4ddd-8ddd-dddddddddddd"]?.value, 25)
        XCTAssertEqual(byId["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"]?.updatedAt, iso("2026-10-22T18:30:00.000Z"))
        XCTAssertEqual(byId["99999999-9999-4999-8999-999999999999"]?.sourceRaw, "balanceScreenshot")
        XCTAssertEqual(byId["ffffffff-ffff-4fff-8fff-ffffffffffff"]?.sourceRaw, "manual", "no source = manual (v3 rule)")
        XCTAssertEqual(d.valuations.filter { $0.family == .balance }.count, 6)
        // Re-encode: equal document, the same key set as the original v4 golden file.
        let encoded = try BackupCodec.encode(d)
        XCTAssertEqual(try BackupCodec.decode(encoded), d)
        func keys(_ data: Data) throws -> Set<String> {
            var out = Set<String>()
            func walk(_ any: Any, _ path: String) {
                if let o = any as? [String: Any] { for (k, v) in o { out.insert(path + "." + k); walk(v, path + "." + k) } }
                if let a = any as? [Any] { for v in a { walk(v, path + "[]") } }
            }
            walk(try JSONSerialization.jsonObject(with: data), "")
            return out
        }
        let extra = try keys(encoded).subtracting(try keys(Data(Self.v4.utf8)))
        XCTAssertEqual(extra, [], "no key a v4 reader doesn't know")
        // The balance rule on it: checking = its latest balance update (Oct 22: 558), the card's
        // latest (Oct 23: +25 credit), the type-changed investment = its value, not the update.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let balances = Balances.balances(accounts: d.accounts, transactions: d.transactions, valuations: d.valuations, calendar: cal)
        XCTAssertEqual(balances[d.accounts[0].id], 558)
        XCTAssertEqual(balances[d.accounts[1].id], 25)
        XCTAssertEqual(balances[d.accounts[2].id], 50_000)
    }

    func testV1Decodes() throws {
        let d = try BackupCodec.decode(Data(Self.v1.utf8))
        XCTAssertEqual(d.schemaVersion, 1)
        XCTAssertEqual(d.accounts.map(\.name), ["Chase Checking"])
        XCTAssertEqual(d.accounts[0].openingBalance, dec("1250.10"))
        XCTAssertEqual(d.accounts[0].owner, .me)
        XCTAssertEqual(d.accounts[0].investmentKindRaw, "")
        XCTAssertEqual(d.transactions[0].amount, dec("24.82"))
        XCTAssertFalse(d.transactions[0].needsReview)
        XCTAssertEqual(d.recurringRules[0].frequency, .custom(every: 2, unit: .week))
        XCTAssertEqual(d.budgets[0].monthlyLimit, 600)
        XCTAssertEqual(d.valuations, [])
    }

    func testV2Decodes() throws {
        let d = try BackupCodec.decode(Data(Self.v2.utf8))
        XCTAssertEqual(d.accounts[0].owner, .partner)
        XCTAssertEqual(d.accounts[0].type, .creditCard)
        XCTAssertEqual(d.accounts[0].openingBalance, dec("-200.55"))
        XCTAssertEqual(d.settings["partnerName"], "Sam")
        XCTAssertEqual(d.recurringRules[0].frequency, .semiMonthly(firstDay: 15, secondDay: 31))
        XCTAssertEqual(d.valuations, [])
    }

    func testV3DecodesEveryValuationField() throws {
        let d = try BackupCodec.decode(Data(Self.v3.utf8))
        XCTAssertEqual(d.accounts.map(\.investmentKindRaw), ["retirement401k", "futureKind"])
        XCTAssertEqual(d.accounts[0].investmentKind, .retirement401k)
        XCTAssertNil(d.accounts[1].investmentKind)
        XCTAssertEqual(d.accounts[1].owner, .joint)
        XCTAssertEqual(d.valuations, [
            Valuation(id: UUID(uuidString: "77777777-7777-4777-8777-777777777777")!,
                      accountId: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
                      date: iso("2026-10-01T12:00:00.000Z"), value: dec("98400.12"), note: "Q3 – statement",
                      sourceRaw: "manual", createdAt: iso("2026-10-01T12:00:00.000Z"),
                      updatedAt: iso("2026-10-02T09:30:00.250Z")),
            Valuation(id: UUID(uuidString: "88888888-8888-4888-8888-888888888888")!,
                      accountId: UUID(uuidString: "66666666-6666-4666-8666-666666666666")!,
                      date: iso("2026-10-01T12:00:00.000Z"), value: dec("999999999999.99"), note: "",
                      sourceRaw: "laterSource", createdAt: iso("2026-10-01T12:00:00.000Z"),
                      updatedAt: iso("2026-10-01T12:00:00.000Z")),
        ])
        // Re-encoding keeps the unknown kind and source verbatim, and the key names.
        let json = String(decoding: try BackupCodec.encode(d), as: UTF8.self)
        for key in ["\"valuations\"", "\"accountId\"", "\"value\" : \"98400.12\"", "\"note\"", "\"source\" : \"laterSource\"",
                    "\"investmentKind\" : \"futureKind\"", "\"schemaVersion\" : 3"] {
            XCTAssertTrue(json.contains(key), key)
        }
    }

    /// A v3 file without its values (a renamed or dropped key) is refused, never restored as "no values".
    func testV3WithoutValuationsIsRefused() {
        let renamed = Self.v3.replacingOccurrences(of: "\"valuations\"", with: "\"values\"")
        XCTAssertThrowsError(try BackupCodec.decode(Data(renamed.utf8))) { error in
            XCTAssertEqual(error as? BackupError, .malformed("missing 'valuations' at root"))
        }
        let renamedField = Self.v3.replacingOccurrences(of: "\"accountId\"", with: "\"account\"")
        XCTAssertThrowsError(try BackupCodec.decode(Data(renamedField.utf8)))
    }

    func testV3LoadsWithNoHoldings() throws {
        let d = try BackupCodec.decode(Data(Self.v3.utf8))
        XCTAssertEqual(d.holdings, [])
        XCTAssertEqual(d.accounts.map(\.positionsImportKey), ["", ""])
        XCTAssertEqual(try BackupCodec.decode(Data(Self.v1.utf8)).holdings, [])
        XCTAssertEqual(try BackupCodec.decode(Data(Self.v2.utf8)).holdings, [])
    }

    func testV4DecodesEveryHoldingField() throws {
        let d = try BackupCodec.decode(Data(Self.v4.utf8))
        XCTAssertEqual(d.schemaVersion, 4)
        XCTAssertEqual(d.accounts[0].positionsImportKey, "fidelity:5678")
        XCTAssertEqual(d.valuations[0].sourceRaw, "positionsFile")
        let id = { (s: String) in UUID(uuidString: s)! }
        let created = iso("2026-10-12T12:00:00.000Z")
        let account = id("11111111-1111-4111-8111-111111111111"), valuation = id("77777777-7777-4777-8777-777777777777")
        XCTAssertEqual(d.holdings, [
            Holding(id: id("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"), valuationId: valuation, accountId: account, symbol: "VTI",
                    name: "VANGUARD INDEX FDS TOTAL STK MKT", quantityText: "212.5", priceText: "245.2",
                    value: dec("52105"), costBasisText: "42000", kindRaw: "security", sortOrder: 0, createdAt: created),
            Holding(id: id("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"), valuationId: valuation, accountId: account, symbol: "BTC",
                    name: "Bitcoin", quantityText: "0.123456789012", priceText: "61234.5678", value: dec("7559.83"),
                    costBasisText: "", kindRaw: "security", sortOrder: 1, createdAt: created),
            Holding(id: id("cccccccc-cccc-4ccc-8ccc-cccccccccccc"), valuationId: valuation, accountId: account, symbol: "SPAXX",
                    name: "HELD IN MONEY MARKET", value: dec("4210.11"), kindRaw: "cash", sortOrder: 2, createdAt: created),
            Holding(id: id("dddddddd-dddd-4ddd-8ddd-dddddddddddd"), valuationId: valuation, accountId: account,
                    symbol: "Pending Activity", name: "", value: dec("-120.5"), kindRaw: "pending", sortOrder: 3,
                    createdAt: created),
            Holding(id: id("eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"), valuationId: id("99999999-9999-4999-8999-999999999999"),
                    accountId: account, symbol: "", name: "Orphan", quantityText: "1", value: 1,
                    costBasisText: "12345678901234567890.123456789012345678", kindRaw: "futureKind", sortOrder: 4,
                    createdAt: created),
        ])
        XCTAssertEqual(d.holdings[4].kind, .security)     // unknown kind reads as security, kept verbatim
        // Re-encoding writes the texts byte for byte, omits empty ones, keeps the unknown kind.
        let json = String(decoding: try BackupCodec.encode(d), as: UTF8.self)
        for key in ["\"quantity\" : \"0.123456789012\"", "\"price\" : \"61234.5678\"", "\"kind\" : \"futureKind\"",
                    "\"costBasis\" : \"12345678901234567890.123456789012345678\"", "\"value\" : \"-120.5\"",
                    "\"positionsImportKey\" : \"fidelity:5678\"", "\"schemaVersion\" : 4"] {
            XCTAssertTrue(json.contains(key), key)
        }
        XCTAssertEqual(json.components(separatedBy: "\"quantity\"").count, 4, "empty quantity omitted")
        XCTAssertEqual(json.components(separatedBy: "\"costBasis\"").count, 3, "empty cost basis omitted")
        XCTAssertEqual(try BackupCodec.decode(BackupCodec.encode(d)), d)
    }

    /// A v4 file without its holdings is refused, never restored as "no holdings".
    func testV4WithoutHoldingsIsRefused() {
        let renamed = Self.v4.replacingOccurrences(of: "\"holdings\"", with: "\"positions\"")
        XCTAssertThrowsError(try BackupCodec.decode(Data(renamed.utf8))) { error in
            XCTAssertEqual(error as? BackupError, .malformed("missing 'holdings' at root"))
        }
        let v6 = Self.v4.replacingOccurrences(of: "\"schemaVersion\" : 4", with: "\"schemaVersion\" : 6")
        XCTAssertThrowsError(try BackupCodec.decode(Data(v6.utf8))) { error in
            XCTAssertEqual(error as? BackupError, .unsupportedSchemaVersion(found: 6, supported: 5))
        }
    }
}
