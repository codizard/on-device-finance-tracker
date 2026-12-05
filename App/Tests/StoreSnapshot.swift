import XCTest
import SwiftData
@testable import FinanceTracker

/// Every field of every stored record, as text (entity → id → field → value), for "nothing else
/// changed" checks (P2b values import). Same field lists as `PositionsImportServiceTests.snapshot`.
@MainActor
enum StoreSnapshot {
    static func t(_ v: Any?) -> String {
        guard let v else { return "nil" }
        switch v {
        case let d as Date: return "date:\(d.timeIntervalSinceReferenceDate)"
        case let d as Decimal: return "dec:\(d)"
        case let a as [String]: return "arr:" + a.map { "[\($0)]" }.joined()
        default: return "\(type(of: v)):\(v)"
        }
    }

    /// entity → id → field → value.
    static func take(_ ctx: ModelContext) throws -> [String: [String: [String: String]]] {
        func rows<T: PersistentModel>(_ type: T.Type, id: (T) -> UUID, fields: (T) -> [String: Any?]) throws -> [String: [String: String]] {
            var out: [String: [String: String]] = [:]
            for r in try ctx.fetch(FetchDescriptor<T>()) { out[id(r).uuidString] = fields(r).mapValues(t) }
            return out
        }
        var s: [String: [String: [String: String]]] = [:]
        s["accounts"] = try rows(AccountRecord.self, id: \.id) { r in
            ["name": r.name, "typeRaw": r.typeRaw, "openingBalance": r.openingBalance, "isArchived": r.isArchived,
             "sortOrder": r.sortOrder, "isSample": r.isSample, "createdAt": r.createdAt, "ownerRaw": r.ownerRaw,
             "investmentKindRaw": r.investmentKindRaw, "positionsImportKey": r.positionsImportKey, "institution": r.institution]
        }
        s["categories"] = try rows(CategoryRecord.self, id: \.id) { r in
            ["name": r.name, "parentId": r.parentId, "symbolName": r.symbolName, "colorHex": r.colorHex,
             "isArchived": r.isArchived, "sortOrder": r.sortOrder]
        }
        s["transactions"] = try rows(TransactionRecord.self, id: \.id) { r in
            ["date": r.date, "amount": r.amount, "typeRaw": r.typeRaw, "categoryId": r.categoryId, "merchant": r.merchant,
             "accountId": r.accountId, "toAccountId": r.toAccountId, "notes": r.notes, "receiptId": r.receiptId,
             "receiptFileName": r.receiptFileName, "receiptCreatedAt": r.receiptCreatedAt, "receiptOCRText": r.receiptOCRText,
             "tags": r.tags, "recurringRuleId": r.recurringRuleId, "needsReview": r.needsReview, "isSample": r.isSample,
             "createdAt": r.createdAt, "updatedAt": r.updatedAt]
        }
        s["rules"] = try rows(RecurringRuleRecord.self, id: \.id) { r in
            ["name": r.name, "amount": r.amount, "typeRaw": r.typeRaw, "categoryId": r.categoryId, "accountId": r.accountId,
             "toAccountId": r.toAccountId, "merchant": r.merchant, "frequencyJSON": r.frequencyJSON,
             "startDate": r.startDate, "endDate": r.endDate, "modeRaw": r.modeRaw,
             "lastProcessedDate": r.lastProcessedDate, "isActive": r.isActive, "isSample": r.isSample]
        }
        s["budgets"] = try rows(BudgetRecord.self, id: \.id) { r in
            ["categoryId": r.categoryId, "monthlyLimit": r.monthlyLimit, "isSample": r.isSample, "createdAt": r.createdAt]
        }
        s["settings"] = try rows(AppSettingsRecord.self, id: \.id) { r in
            ["hasSeededDefaults": r.hasSeededDefaults, "currencyCode": r.currencyCode, "appLockEnabled": r.appLockEnabled,
             "lastUsedAccountId": r.lastUsedAccountId, "lastUsedCategoryId": r.lastUsedCategoryId,
             "createdAt": r.createdAt, "partnerName": r.partnerName]
        }
        s["valuations"] = try rows(ValuationRecord.self, id: \.id) { r in
            ["accountId": r.accountId, "date": r.date, "value": r.value, "note": r.note, "sourceRaw": r.sourceRaw,
             "isSample": r.isSample, "createdAt": r.createdAt, "updatedAt": r.updatedAt]
        }
        s["holdings"] = try rows(HoldingRecord.self, id: \.id) { r in
            ["valuationId": r.valuationId, "accountId": r.accountId, "symbol": r.symbol, "name": r.name,
             "quantityText": r.quantityText, "priceText": r.priceText, "value": r.value, "costBasisText": r.costBasisText,
             "kindRaw": r.kindRaw, "sortOrder": r.sortOrder, "isSample": r.isSample, "createdAt": r.createdAt]
        }
        XCTAssertEqual(s.count, PersistenceController.modelTypes.count, "the snapshot covers every stored model")
        return s
    }
}
