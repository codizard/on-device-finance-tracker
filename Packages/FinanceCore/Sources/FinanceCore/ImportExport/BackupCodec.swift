import Foundation

/// Full-fidelity backup (`backup.json`). Decimal amounts are written as strings so values survive
/// exactly; dates are ISO 8601 UTC with milliseconds.
public struct BackupDocument: Hashable, Sendable {
    /// 2 (0.3): account `owner`, `partnerName` setting and `semiMonthly` frequencies. Version 1 files
    /// still load; a 0.2 app refuses a version-2 file with "update the app" instead of a decode error.
    /// 3 (portfolio P1): account `investmentKind` and the `valuations` array. Bumped so a 0.3 app
    /// refuses the file instead of restoring it without the values (silent loss).
    /// 4 (portfolio P2): the `holdings` array and account `positionsImportKey`. Bumped so a P1 app
    /// refuses the file instead of restoring it without the holdings (silent loss).
    /// 5 (accounts & net worth A3): account `institution` (always written) and `type` written VERBATIM
    /// — it may be `loan` / `property` (an `investmentKind` may then hold a `LoanKind` / `PropertyKind`)
    /// or a type from a newer build (kept, shown as Other). Bumped so a v4 reader refuses the file
    /// ("update the app") instead of failing on `loan` or restoring without the bank names.
    public static let currentSchemaVersion = 5

    /// The account types every v1–v4 reader knows (the six released before A3).
    public static let typesBeforeV5: Set<String> = ["checking", "savings", "creditCard", "cash", "investment", "other"]

    /// Accounts whose stored type this build doesn't know (shown as Other, kept verbatim): the restore
    /// summary counts them ("1 account of a type this version doesn't know is shown as Other").
    public var accountsOfUnknownType: Int { accounts.filter { AccountType(rawValue: $0.typeRaw) == nil }.count }

    /// The restore summary's line for them (nil when there are none): the type is kept as it is.
    public var unknownTypeNote: String? {
        switch accountsOfUnknownType {
        case 0: return nil
        case 1: return "1 account of a type this version doesn't know is shown as Other."
        case let n: return "\(n) accounts of a type this version doesn't know are shown as Other."
        }
    }

    public var schemaVersion: Int
    public var exportedAt: Date
    public var accounts: [Account]
    public var categories: [Category]
    public var transactions: [Transaction]
    public var recurringRules: [RecurringRule]
    public var budgets: [Budget]
    public var valuations: [Valuation]
    public var holdings: [Holding]
    public var settings: [String: String]

    public init(schemaVersion: Int = BackupDocument.currentSchemaVersion, exportedAt: Date = Date(),
                accounts: [Account] = [], categories: [Category] = [], transactions: [Transaction] = [],
                recurringRules: [RecurringRule] = [], budgets: [Budget] = [], valuations: [Valuation] = [],
                holdings: [Holding] = [], settings: [String: String] = [:]) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.accounts = accounts
        self.categories = categories
        self.transactions = transactions
        self.recurringRules = recurringRules
        self.budgets = budgets
        self.valuations = valuations
        self.holdings = holdings
        self.settings = settings
    }
}

public enum BackupError: Error, Equatable, LocalizedError {
    /// The file was written by a newer app version.
    case unsupportedSchemaVersion(found: Int, supported: Int)
    case invalidSchemaVersion
    case invalidAmount(String)
    case malformed(String)
    /// Writing an older format (v1–v4) would drop what it can't hold: a loan, a property, a type from a
    /// newer build or a bank name (A3). Refused instead of written without them.
    case cannotWriteOlderVersion(Int, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedSchemaVersion(found, supported):
            return "This backup uses format version \(found), but this app supports up to version \(supported). Update the app to restore it."
        case .invalidSchemaVersion:
            return "This file is not a My Private Tally backup (missing or invalid schemaVersion)."
        case let .invalidAmount(s):
            return "The backup contains an invalid amount: \(s)."
        case let .malformed(detail):
            return "The backup file is damaged or incomplete: \(detail)"
        case let .cannotWriteOlderVersion(version, reason):
            return "A version-\(version) backup can't hold \(reason)."
        }
    }
}

public enum BackupCodec {
    public static let fileName = "backup.json"

    /// Pretty-printed, sorted-keys JSON.
    public static func encode(_ document: BackupDocument) throws -> Data {
        if document.schemaVersion < 5 {
            if document.accounts.contains(where: { !BackupDocument.typesBeforeV5.contains($0.typeRaw) }) {
                throw BackupError.cannotWriteOlderVersion(document.schemaVersion, reason: "loans, property or newer account types")
            }
            if document.accounts.contains(where: { !$0.institution.isEmpty }) {
                throw BackupError.cannotWriteOlderVersion(document.schemaVersion, reason: "bank / brokerage names")
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(formatISO(date))
        }
        return try encoder.encode(Wire(document))
    }

    public static func decode(_ data: Data) throws -> BackupDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let s = try c.decode(String.self)
            guard let d = parseISO(s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid ISO 8601 date '\(s)'")
            }
            return d
        }
        // Check the version first so a future format gives a clear error instead of a field mismatch.
        let version: Int
        do {
            version = try decoder.decode(VersionProbe.self, from: data).schemaVersion
        } catch {
            throw BackupError.invalidSchemaVersion
        }
        guard version >= 1 else { throw BackupError.invalidSchemaVersion }
        guard version <= BackupDocument.currentSchemaVersion else {
            throw BackupError.unsupportedSchemaVersion(found: version, supported: BackupDocument.currentSchemaVersion)
        }
        do {
            let wire = try decoder.decode(Wire.self, from: data)
            // From v3 the values are part of the format: a file without them is damaged (or renamed
            // the key), never "an account with no values" — that would restore as silent loss.
            if version >= 3, wire.valuations == nil {
                throw BackupError.malformed("missing 'valuations' at root")
            }
            // Same for holdings from v4: a missing array would restore every import without its parts.
            if version >= 4, wire.holdings == nil {
                throw BackupError.malformed("missing 'holdings' at root")
            }
            for (i, a) in wire.accounts.enumerated() {
                // From v5 every account carries its bank name: a missing key is damage (or a renamed
                // key), never "no bank" — that would restore as silent loss.
                if version >= 5, a.institution == nil {
                    throw BackupError.malformed("missing 'institution' at accounts[\(i)]")
                }
                // v1–v4 hold only the six released types (their readers decode `type` strictly).
                if version < 5, !BackupDocument.typesBeforeV5.contains(a.type) {
                    throw BackupError.malformed("account type '\(a.type)' at accounts[\(i)] in a version-\(version) file")
                }
            }
            return wire.document()
        } catch let e as BackupError {
            throw e
        } catch let DecodingError.keyNotFound(key, ctx) {
            throw BackupError.malformed("missing '\(key.stringValue)' at \(path(ctx))")
        } catch let DecodingError.typeMismatch(_, ctx), let DecodingError.valueNotFound(_, ctx),
                let DecodingError.dataCorrupted(ctx) {
            throw BackupError.malformed("\(ctx.debugDescription) at \(path(ctx))")
        } catch {
            throw BackupError.malformed(String(describing: error))
        }
    }

    private static func path(_ ctx: DecodingError.Context) -> String {
        let p = ctx.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        return p.isEmpty ? "root" : p
    }

    static func formatISO(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    static func parseISO(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: - Wire format (Decimal -> String)

    private struct VersionProbe: Decodable { var schemaVersion: Int }

    private struct Money: Codable, Hashable {
        var value: Decimal
        init(_ v: Decimal) { value = v }
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let v = Decimal(string: s, locale: TextParsing.posix), TextParsing.decimal(s) != nil else {
                throw BackupError.invalidAmount(s)
            }
            value = v
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(TextParsing.string(value))
        }
    }

    private struct WireAccount: Codable {
        /// The stored raw type, VERBATIM (v5; ACC-GR-10): `loan`, `property` or a newer build's type are
        /// written and read as they are. v1–v4 files hold only the six released types (checked on read).
        var id: UUID, name: String, type: String, openingBalance: Money, isArchived: Bool, sortOrder: Int, createdAt: Date
        var owner: AccountOwner?   // optional on the wire: absent before 0.3 (= me)
        /// Raw `InvestmentKind` (v3) — from v5 also a `LoanKind` / `PropertyKind` — absent when none. A
        /// string on the wire so an unknown kind from a newer app is kept verbatim (PORT-GR-9).
        var investmentKind: String?
        /// `Account.positionsImportKey`, absent when "" (v4).
        var positionsImportKey: String?
        /// `Account.institution` (v5): ALWAYS written ("" = none), so a missing key is damage. Absent
        /// in v1–v4 (= "").
        var institution: String?
        init(_ a: Account, version: Int) {
            id = a.id; name = a.name; type = a.typeRaw; openingBalance = Money(a.openingBalance)
            isArchived = a.isArchived; sortOrder = a.sortOrder; createdAt = a.createdAt; owner = a.owner
            investmentKind = a.investmentKindRaw.isEmpty ? nil : a.investmentKindRaw
            positionsImportKey = a.positionsImportKey.isEmpty ? nil : a.positionsImportKey
            institution = version >= 5 ? a.institution : nil
        }
        func model(version: Int) -> Account {
            Account(id: id, name: name, type: AccountType(rawValue: type) ?? .other, openingBalance: openingBalance.value,
                    isArchived: isArchived, sortOrder: sortOrder, createdAt: createdAt, owner: owner ?? .me,
                    investmentKindRaw: investmentKind ?? "", positionsImportKey: positionsImportKey ?? "",
                    institution: version >= 5 ? (institution ?? "") : "", typeRaw: type)
        }
    }

    private struct WireTransaction: Codable {
        var id: UUID, date: Date, amount: Money, type: TransactionType, categoryId: UUID?, merchant: String
        var accountId: UUID, toAccountId: UUID?, notes: String, receipt: ReceiptAttachment?, tags: [String]
        var recurringRuleId: UUID?, createdAt: Date, updatedAt: Date
        var needsReview: Bool?   // optional on the wire: absent in pre-0.2 backups
        init(_ t: Transaction) {
            id = t.id; date = t.date; amount = Money(t.amount); type = t.type; categoryId = t.categoryId
            merchant = t.merchant; accountId = t.accountId; toAccountId = t.toAccountId; notes = t.notes
            receipt = t.receipt; tags = t.tags; recurringRuleId = t.recurringRuleId
            createdAt = t.createdAt; updatedAt = t.updatedAt; needsReview = t.needsReview
        }
        var model: Transaction {
            Transaction(id: id, date: date, amount: amount.value, type: type, categoryId: categoryId, merchant: merchant,
                        accountId: accountId, toAccountId: toAccountId, notes: notes, receipt: receipt, tags: tags,
                        recurringRuleId: recurringRuleId, needsReview: needsReview ?? false,
                        createdAt: createdAt, updatedAt: updatedAt)
        }
    }

    private struct WireRule: Codable {
        var id: UUID, name: String, amount: Money, type: TransactionType, categoryId: UUID?, accountId: UUID
        var toAccountId: UUID?, merchant: String, frequency: Frequency, startDate: Date, endDate: Date?
        var mode: RecurrenceMode, lastProcessedDate: Date?, isActive: Bool
        init(_ r: RecurringRule) {
            id = r.id; name = r.name; amount = Money(r.amount); type = r.type; categoryId = r.categoryId
            accountId = r.accountId; toAccountId = r.toAccountId; merchant = r.merchant; frequency = r.frequency
            startDate = r.startDate; endDate = r.endDate; mode = r.mode; lastProcessedDate = r.lastProcessedDate
            isActive = r.isActive
        }
        var model: RecurringRule {
            RecurringRule(id: id, name: name, amount: amount.value, type: type, categoryId: categoryId, accountId: accountId,
                          toAccountId: toAccountId, merchant: merchant, frequency: frequency, startDate: startDate,
                          endDate: endDate, mode: mode, lastProcessedDate: lastProcessedDate, isActive: isActive)
        }
    }

    private struct WireBudget: Codable {
        var id: UUID, categoryId: UUID, monthlyLimit: Money
        init(_ b: Budget) { id = b.id; categoryId = b.categoryId; monthlyLimit = Money(b.monthlyLimit) }
        var model: Budget { Budget(id: id, categoryId: categoryId, monthlyLimit: monthlyLimit.value) }
    }

    private struct WireValuation: Codable {
        var id: UUID, accountId: UUID, date: Date, value: Money, createdAt: Date, updatedAt: Date
        var note: String?     // omitted when empty
        var source: String?   // omitted when "manual"; unknown strings kept verbatim
        init(_ v: Valuation) {
            id = v.id; accountId = v.accountId; date = v.date; value = Money(v.value)
            createdAt = v.createdAt; updatedAt = v.updatedAt
            note = v.note.isEmpty ? nil : v.note
            source = v.sourceRaw == Valuation.manualSource ? nil : v.sourceRaw
        }
        var model: Valuation {
            Valuation(id: id, accountId: accountId, date: date, value: value.value, note: note ?? "",
                      sourceRaw: source ?? Valuation.manualSource, createdAt: createdAt, updatedAt: updatedAt)
        }
    }

    /// v4. Quantity, price and cost basis are written byte for byte as stored (never re-formatted)
    /// and omitted when empty; `kind` is kept verbatim (P2-GR-8, P2-GR-17).
    private struct WireHolding: Codable {
        var id: UUID, valuationId: UUID, accountId: UUID, symbol: String, name: String
        var quantity: String?, price: String?, value: Money, costBasis: String?
        var kind: String, sortOrder: Int, createdAt: Date
        init(_ h: Holding) {
            id = h.id; valuationId = h.valuationId; accountId = h.accountId; symbol = h.symbol; name = h.name
            quantity = h.quantityText.isEmpty ? nil : h.quantityText
            price = h.priceText.isEmpty ? nil : h.priceText
            value = Money(h.value)
            costBasis = h.costBasisText.isEmpty ? nil : h.costBasisText
            kind = h.kindRaw; sortOrder = h.sortOrder; createdAt = h.createdAt
        }
        var model: Holding {
            Holding(id: id, valuationId: valuationId, accountId: accountId, symbol: symbol, name: name,
                    quantityText: quantity ?? "", priceText: price ?? "", value: value.value,
                    costBasisText: costBasis ?? "", kindRaw: kind, sortOrder: sortOrder, createdAt: createdAt)
        }
    }

    private struct Wire: Codable {
        var schemaVersion: Int
        var exportedAt: Date
        var accounts: [WireAccount]
        var categories: [Category]
        var transactions: [WireTransaction]
        var recurringRules: [WireRule]
        var budgets: [WireBudget]
        var valuations: [WireValuation]?   // v3; absent in v1/v2 (= none)
        var holdings: [WireHolding]?       // v4; absent in v1–v3 (= none)
        var settings: [String: String]

        init(_ d: BackupDocument) {
            schemaVersion = d.schemaVersion; exportedAt = d.exportedAt
            accounts = d.accounts.map { WireAccount($0, version: d.schemaVersion) }; categories = d.categories
            transactions = d.transactions.map(WireTransaction.init); recurringRules = d.recurringRules.map(WireRule.init)
            budgets = d.budgets.map(WireBudget.init); valuations = d.valuations.map(WireValuation.init)
            holdings = d.holdings.map(WireHolding.init)
            settings = d.settings
        }

        func document() -> BackupDocument {
            BackupDocument(schemaVersion: schemaVersion, exportedAt: exportedAt,
                           accounts: accounts.map { $0.model(version: schemaVersion) },
                           categories: categories, transactions: transactions.map(\.model),
                           recurringRules: recurringRules.map(\.model), budgets: budgets.map(\.model),
                           valuations: (valuations ?? []).map(\.model), holdings: (holdings ?? []).map(\.model),
                           settings: settings)
        }
    }
}
