import Foundation
import FinanceCore

// Mapping between SwiftData records and FinanceCore value types.
//
// Direction:
//   record.toDomain()             -> FinanceCore value (for passing into FinanceCore logic)
//   Record(domain)                -> new record to insert
//   record.update(from: domain)   -> overwrite an existing record in place (keeps identity)
//
// FinanceCore symbols relied on (verified against Packages/FinanceCore at time of writing):
//   Account(id:name:type:openingBalance:isArchived:sortOrder:createdAt:owner:investmentKindRaw:
//           positionsImportKey:institution:typeRaw:) — `typeRaw` verbatim (ACC-GR-10)
//   Category(id:name:parentId:symbolName:colorHex:isArchived:sortOrder:)
//   ReceiptAttachment(id:fileName:createdAt:ocrText:)
//   Transaction(id:date:amount:type:categoryId:merchant:accountId:toAccountId:notes:receipt:tags:
//               recurringRuleId:createdAt:updatedAt:)
//   RecurringRule(id:name:amount:type:categoryId:accountId:toAccountId:merchant:frequency:
//                 startDate:endDate:mode:lastProcessedDate:isActive:)
//   Budget(id:categoryId:monthlyLimit:)
//   AccountType / TransactionType / RecurrenceMode: String raw values equal to the case names.
//   Frequency: Codable enum with associated values -> stored as JSON.

// MARK: - Enum helpers

extension AccountRecord {
    /// Unknown raw values (e.g. from a newer backup) READ as `.other` instead of crashing — and are
    /// never rewritten by that (ACC-GR-10): setting the type it already reads as writes nothing, so an
    /// unrelated edit keeps a newer build's type; only a real change writes the new raw value.
    var accountType: AccountType {
        get { AccountType(rawValue: typeRaw) ?? .other }
        set { if newValue != accountType { typeRaw = newValue.rawValue } }
    }

    /// Unknown raw values degrade to `.me`.
    var owner: AccountOwner {
        get { AccountOwner(rawValue: ownerRaw) ?? .me }
        set { ownerRaw = newValue.rawValue }
    }
}

extension TransactionRecord {
    /// Read-only: writes go through `apply(now:_:)` (IMP-GR-15).
    var transactionType: TransactionType { TransactionType(rawValue: typeRaw) ?? .expense }
}

extension RecurringRuleRecord {
    var transactionType: TransactionType {
        get { TransactionType(rawValue: typeRaw) ?? .expense }
        set { typeRaw = newValue.rawValue }
    }

    /// Unknown values degrade to `.remind` — never auto-create money movements from a bad row.
    var mode: RecurrenceMode {
        get { RecurrenceMode(rawValue: modeRaw) ?? .remind }
        set { modeRaw = newValue.rawValue }
    }
}

// MARK: - Account

extension AccountRecord {
    func toDomain() -> Account {
        Account(
            id: id,
            name: name,
            type: accountType,
            openingBalance: openingBalance,
            isArchived: isArchived,
            sortOrder: sortOrder,
            createdAt: createdAt,
            owner: owner,
            investmentKindRaw: investmentKindRaw,
            positionsImportKey: positionsImportKey,
            institution: institution,
            // Verbatim (ACC-GR-10): a type this build doesn't know stays what it is.
            typeRaw: typeRaw
        )
    }

    convenience init(_ account: Account) {
        self.init(
            id: account.id,
            name: account.name,
            typeRaw: account.typeRaw,
            openingBalance: account.openingBalance,
            isArchived: account.isArchived,
            sortOrder: account.sortOrder,
            createdAt: account.createdAt,
            ownerRaw: account.owner.rawValue,
            investmentKindRaw: account.investmentKindRaw,
            positionsImportKey: account.positionsImportKey,
            institution: account.institution
        )
    }

    func update(from account: Account) {
        name = account.name
        // ACC-GR-10: the domain value carries the raw type verbatim (its `type` setter writes only on
        // a real change), so a type this build doesn't know survives every other edit.
        if typeRaw != account.typeRaw { typeRaw = account.typeRaw }
        openingBalance = account.openingBalance
        isArchived = account.isArchived
        sortOrder = account.sortOrder
        createdAt = account.createdAt
        ownerRaw = account.owner.rawValue
        // Verbatim: an unknown kind from a newer build survives an edit (PORT-GR-9).
        investmentKindRaw = account.investmentKindRaw
        positionsImportKey = account.positionsImportKey
        institution = account.institution
    }
}

// MARK: - Valuation

extension ValuationRecord {
    func toDomain() -> Valuation {
        Valuation(id: id, accountId: accountId, date: date, value: value, note: note, sourceRaw: sourceRaw,
                  createdAt: createdAt, updatedAt: updatedAt)
    }

    convenience init(_ v: Valuation) {
        self.init(id: v.id, accountId: v.accountId, date: v.date, value: Valuation.normalize(v.value), note: v.note,
                  sourceRaw: v.sourceRaw, createdAt: v.createdAt, updatedAt: v.updatedAt)
    }

    func update(from v: Valuation) {
        accountId = v.accountId
        date = v.date
        value = Valuation.normalize(v.value)
        note = v.note
        sourceRaw = v.sourceRaw
        updatedAt = v.updatedAt
    }
}

// MARK: - Holding

extension HoldingRecord {
    /// Every field as stored: quantity/price/cost basis text and `kindRaw` verbatim (P2-GR-8, -17).
    func toDomain() -> Holding {
        Holding(id: id, valuationId: valuationId, accountId: accountId, symbol: symbol, name: name,
                quantityText: quantityText, priceText: priceText, value: value, costBasisText: costBasisText,
                kindRaw: kindRaw, sortOrder: sortOrder, createdAt: createdAt)
    }

    convenience init(_ h: Holding) {
        self.init(id: h.id, valuationId: h.valuationId, accountId: h.accountId, symbol: h.symbol, name: h.name,
                  quantityText: h.quantityText, priceText: h.priceText, value: h.value, costBasisText: h.costBasisText,
                  kindRaw: h.kindRaw, sortOrder: h.sortOrder, createdAt: h.createdAt)
    }
}

// MARK: - Category

extension CategoryRecord {
    func toDomain() -> FinanceCore.Category {
        FinanceCore.Category(
            id: id,
            name: name,
            parentId: parentId,
            symbolName: symbolName,
            colorHex: colorHex,
            isArchived: isArchived,
            sortOrder: sortOrder
        )
    }

    convenience init(_ category: FinanceCore.Category) {
        self.init(
            id: category.id,
            name: category.name,
            parentId: category.parentId,
            symbolName: category.symbolName,
            colorHex: category.colorHex,
            isArchived: category.isArchived,
            sortOrder: category.sortOrder
        )
    }

    func update(from category: FinanceCore.Category) {
        name = category.name
        parentId = category.parentId
        symbolName = category.symbolName
        colorHex = category.colorHex
        isArchived = category.isArchived
        sortOrder = category.sortOrder
    }
}

// MARK: - Transaction

extension TransactionRecord {
    /// The flattened receipt columns as a value; nil unless id + fileName are both present.
    var receipt: ReceiptAttachment? {
        guard let receiptId, let receiptFileName else { return nil }
        return ReceiptAttachment(
            id: receiptId,
            fileName: receiptFileName,
            createdAt: receiptCreatedAt ?? createdAt,
            ocrText: receiptOCRText
        )
    }

    func toDomain() -> FinanceCore.Transaction {
        FinanceCore.Transaction(
            id: id,
            date: date,
            amount: amount,
            type: transactionType,
            categoryId: categoryId,
            merchant: merchant,
            accountId: accountId,
            toAccountId: toAccountId,
            notes: notes,
            receipt: receipt,
            tags: tags,
            recurringRuleId: recurringRuleId,
            needsReview: needsReview,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    convenience init(_ transaction: FinanceCore.Transaction, isSample: Bool = false) {
        self.init(
            id: transaction.id,
            date: transaction.date,
            amount: transaction.amount,
            typeRaw: transaction.type.rawValue,
            categoryId: transaction.categoryId,
            merchant: transaction.merchant,
            accountId: transaction.accountId,
            toAccountId: transaction.toAccountId,
            notes: transaction.notes,
            receiptId: transaction.receipt?.id,
            receiptFileName: transaction.receipt?.fileName,
            receiptCreatedAt: transaction.receipt?.createdAt,
            receiptOCRText: transaction.receipt?.ocrText,
            tags: transaction.tags,
            recurringRuleId: transaction.recurringRuleId,
            needsReview: transaction.needsReview,
            isSample: isSample,
            createdAt: transaction.createdAt,
            updatedAt: transaction.updatedAt
        )
    }
    // No `update(from:)` for transactions: every write goes through `apply(now:_:)` (IMP-GR-15).
}

// MARK: - Recurring rule

extension RecurringRuleRecord {
    /// Returns nil only if the stored frequency JSON is unreadable (corrupt row); callers skip it.
    func toDomain() -> RecurringRule? {
        do {
            return RecurringRule(
                id: id,
                name: name,
                amount: amount,
                type: transactionType,
                categoryId: categoryId,
                accountId: accountId,
                toAccountId: toAccountId,
                merchant: merchant,
                frequency: try JSONStorage.decode(frequencyJSON),
                startDate: startDate,
                endDate: endDate,
                mode: mode,
                lastProcessedDate: lastProcessedDate,
                isActive: isActive
            )
        } catch {
            return nil
        }
    }

    /// Throws only if FinanceCore's Codable conformance fails to encode (should never happen).
    convenience init(_ rule: RecurringRule) throws {
        self.init(
            id: rule.id,
            name: rule.name,
            amount: rule.amount,
            typeRaw: rule.type.rawValue,
            categoryId: rule.categoryId,
            accountId: rule.accountId,
            toAccountId: rule.toAccountId,
            merchant: rule.merchant,
            frequencyJSON: try JSONStorage.encode(rule.frequency),
            startDate: rule.startDate,
            endDate: rule.endDate,
            modeRaw: rule.mode.rawValue,
            lastProcessedDate: rule.lastProcessedDate,
            isActive: rule.isActive
        )
    }

    func update(from rule: RecurringRule) throws {
        let frequency = try JSONStorage.encode(rule.frequency)
        name = rule.name
        amount = rule.amount
        typeRaw = rule.type.rawValue
        categoryId = rule.categoryId
        accountId = rule.accountId
        toAccountId = rule.toAccountId
        merchant = rule.merchant
        frequencyJSON = frequency
        startDate = rule.startDate
        endDate = rule.endDate
        modeRaw = rule.mode.rawValue
        lastProcessedDate = rule.lastProcessedDate
        isActive = rule.isActive
    }
}

// MARK: - Budget

extension BudgetRecord {
    func toDomain() -> Budget {
        Budget(id: id, categoryId: categoryId, monthlyLimit: monthlyLimit)
    }

    convenience init(_ budget: Budget) {
        self.init(id: budget.id, categoryId: budget.categoryId, monthlyLimit: budget.monthlyLimit)
    }

    func update(from budget: Budget) {
        categoryId = budget.categoryId
        monthlyLimit = budget.monthlyLimit
    }
}

// MARK: - Bulk helpers

extension Sequence where Element == TransactionRecord {
    func toDomain() -> [FinanceCore.Transaction] { map { $0.toDomain() } }
}

extension Sequence where Element == AccountRecord {
    func toDomain() -> [Account] { map { $0.toDomain() } }
}

extension Sequence where Element == ValuationRecord {
    func toDomain() -> [Valuation] { map { $0.toDomain() } }
}

extension Sequence where Element == HoldingRecord {
    func toDomain() -> [Holding] { map { $0.toDomain() } }
}

extension Sequence where Element == CategoryRecord {
    func toDomain() -> [FinanceCore.Category] { map { $0.toDomain() } }
}

// MARK: - JSON storage for Codable enums with associated values

/// Stores small Codable values (e.g. `Frequency`) as a UTF-8 JSON string column.
/// Generic so the concrete FinanceCore type is inferred from the call site.
enum JSONStorage {
    struct InvalidJSONString: Error {}

    static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        guard let string = String(data: data, encoding: .utf8) else { throw InvalidJSONString() }
        return string
    }

    static func decode<T: Decodable>(_ string: String) throws -> T {
        guard let data = string.data(using: .utf8) else { throw InvalidJSONString() }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

// MARK: - Editing helpers on the write path's value (IMP-GR-15)

extension TransactionRecord.Fields {
    var transactionType: TransactionType {
        get { TransactionType(rawValue: typeRaw) ?? .expense }
        set { typeRaw = newValue.rawValue }
    }

    mutating func setReceipt(_ receipt: ReceiptAttachment?) {
        receiptId = receipt?.id
        receiptFileName = receipt?.fileName
        receiptCreatedAt = receipt?.createdAt
        receiptOCRText = receipt?.ocrText
    }
}
