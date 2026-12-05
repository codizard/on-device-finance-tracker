import Foundation

/// Memoizes a value derived from SwiftData records so a view does not re-map every record to
/// FinanceCore values (and re-run FinanceCore) on each `body` evaluation. `body` runs for every
/// unrelated state change too: a keystroke in the search field, a sheet toggle, a picker change.
///
/// Usage: hold one in `@State` and ask it for the value with a cheap key:
///
///     @State private var cache = RenderCache<Key, Snapshot>()
///     let snapshot = cache.value(for: key) { Snapshot(...) }
///
/// A reference type on purpose: writing the memo during `body` must not invalidate the view
/// (it is not `@Observable`, and `@State` only tracks reassignment of the reference itself).
/// Computing synchronously in `body` (instead of `.task(id:)` / `.onChange`) means the first frame
/// already has data and the behavior is identical to computing in `body` — only cheaper.
final class RenderCache<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?

    func value(for newKey: Key, compute: () -> Value) -> Value {
        if let value, key == newKey { return value }
        let fresh = compute()
        key = newKey
        value = fresh
        return fresh
    }
}

/// Content signatures for record arrays, used as `RenderCache` keys.
///
/// Every field that any cached computation reads is hashed. `count + max(updatedAt)` is NOT enough:
/// `updatedAt` is only bumped by the entry form, so review toggles, recurring "mark paid", category
/// renames, budget edits etc. would serve stale numbers. Hashing is still O(n) property reads, but
/// it skips the value-type allocation and the FinanceCore passes (budgets are O(categories × n)).
/// Long free text that no cached computation reads (receipt OCR text) is left out on purpose.
enum DataSignature {
    static func transactions(_ records: [TransactionRecord]) -> Int {
        var hasher = Hasher()
        hasher.combine(records.count)
        for record in records {
            hasher.combine(record.id)
            hasher.combine(record.date)
            hasher.combine(record.amount)
            hasher.combine(record.typeRaw)
            hasher.combine(record.categoryId)
            hasher.combine(record.accountId)
            hasher.combine(record.toAccountId)
            hasher.combine(record.merchant)
            hasher.combine(record.notes)
            hasher.combine(record.tags)
            hasher.combine(record.receiptId)
            hasher.combine(record.recurringRuleId)
            hasher.combine(record.needsReview)
            hasher.combine(record.createdAt)
            hasher.combine(record.updatedAt)
        }
        return hasher.finalize()
    }

    static func accounts(_ records: [AccountRecord]) -> Int {
        var hasher = Hasher()
        hasher.combine(records.count)
        for record in records {
            hasher.combine(record.id)
            hasher.combine(record.name)
            hasher.combine(record.typeRaw)
            hasher.combine(record.openingBalance)
            hasher.combine(record.isArchived)
            hasher.combine(record.sortOrder)
            hasher.combine(record.createdAt)
            hasher.combine(record.ownerRaw)      // the household filter depends on it
            hasher.combine(record.investmentKindRaw)
            hasher.combine(record.positionsImportKey)
        }
        return hasher.finalize()
    }

    /// Recorded account values: a value update must refresh balances and reports.
    static func valuations(_ records: [ValuationRecord]) -> Int {
        var hasher = Hasher()
        hasher.combine(records.count)
        for record in records {
            hasher.combine(record.id)
            hasher.combine(record.accountId)
            hasher.combine(record.date)
            hasher.combine(record.value)
            hasher.combine(record.note)
            hasher.combine(record.sourceRaw)     // "From file" in the value history
            hasher.combine(record.updatedAt)
        }
        return hasher.finalize()
    }

    /// Holdings (portfolio P2): an import replaces them while the value may stay the same.
    static func holdings(_ records: [HoldingRecord]) -> Int {
        var hasher = Hasher()
        hasher.combine(records.count)
        for record in records {
            hasher.combine(record.id)
            hasher.combine(record.valuationId)
            hasher.combine(record.accountId)
            hasher.combine(record.symbol)
            hasher.combine(record.name)
            hasher.combine(record.quantityText)
            hasher.combine(record.priceText)
            hasher.combine(record.value)
            hasher.combine(record.costBasisText)   // P3 gains read it
            hasher.combine(record.kindRaw)
            hasher.combine(record.sortOrder)
        }
        return hasher.finalize()
    }

    static func categories(_ records: [CategoryRecord]) -> Int {
        var hasher = Hasher()
        hasher.combine(records.count)
        for record in records {
            hasher.combine(record.id)
            hasher.combine(record.name)
            hasher.combine(record.parentId)
            hasher.combine(record.symbolName)
            hasher.combine(record.colorHex)
            hasher.combine(record.isArchived)
            hasher.combine(record.sortOrder)
        }
        return hasher.finalize()
    }

    static func rules(_ records: [RecurringRuleRecord]) -> Int {
        var hasher = Hasher()
        hasher.combine(records.count)
        for record in records {
            hasher.combine(record.id)
            hasher.combine(record.name)
            hasher.combine(record.merchant)
            hasher.combine(record.amount)
            hasher.combine(record.typeRaw)
            hasher.combine(record.categoryId)
            hasher.combine(record.accountId)
            hasher.combine(record.toAccountId)
            hasher.combine(record.frequencyJSON)
            hasher.combine(record.startDate)
            hasher.combine(record.endDate)
            hasher.combine(record.modeRaw)
            hasher.combine(record.lastProcessedDate)
            hasher.combine(record.isActive)
        }
        return hasher.finalize()
    }

    static func budgets(_ records: [BudgetRecord]) -> Int {
        var hasher = Hasher()
        hasher.combine(records.count)
        for record in records {
            hasher.combine(record.id)
            hasher.combine(record.categoryId)
            hasher.combine(record.monthlyLimit)
        }
        return hasher.finalize()
    }
}
