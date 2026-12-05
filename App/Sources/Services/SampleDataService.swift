import Foundation
import SwiftData
import FinanceCore

/// Loads and clears the "Explore with sample data" set. The data itself (six months of realistic
/// accounts, transactions, recurring rules, budgets, investment values and the Brokerage's holdings) comes from `FinanceCore.SampleData`; this
/// type only maps it into records flagged `isSample = true`, and later removes exactly those.
/// A sample account whose name + type matches one of the user's own accounts is not inserted; the
/// user's account is reused (and never flagged), so the user never sees two "Cash" accounts.
///
/// Not actor-isolated on purpose (same as the other services): callers pass the context they own.
struct SampleDataService {
    enum ServiceError: LocalizedError {
        case alreadyLoaded
        case noCategories

        var errorDescription: String? {
            switch self {
            case .alreadyLoaded: return "Sample data is already loaded."
            case .noCategories: return "Sample data needs the default categories, but none were found."
            }
        }
    }

    /// Fixed seed so every install sees the same sample story.
    static let seed: UInt64 = 20_261_006

    /// True if any record carries the sample flag.
    static func hasSampleData(context: ModelContext) -> Bool {
        if ((try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []).contains(where: \.isSample) { return true }
        if ((try? context.fetch(FetchDescriptor<AccountRecord>())) ?? []).contains(where: \.isSample) { return true }
        if ((try? context.fetch(FetchDescriptor<RecurringRuleRecord>())) ?? []).contains(where: \.isSample) { return true }
        if ((try? context.fetch(FetchDescriptor<BudgetRecord>())) ?? []).contains(where: \.isSample) { return true }
        if ((try? context.fetch(FetchDescriptor<ValuationRecord>())) ?? []).contains(where: \.isSample) { return true }
        if ((try? context.fetch(FetchDescriptor<HoldingRecord>())) ?? []).contains(where: \.isSample) { return true }
        return false
    }

    /// Inserts the sample set using the existing (seeded) categories. Refuses to load twice.
    static func load(context: ModelContext, now: Date = .now) throws {
        guard !hasSampleData(context: context) else { throw ServiceError.alreadyLoaded }

        let categories = try context.fetch(FetchDescriptor<CategoryRecord>()).filter { !$0.isArchived }
        guard !categories.isEmpty else { throw ServiceError.noCategories }

        let set = SampleData.generate(
            asOf: now,
            calendar: RecurringProcessor.calendar,
            categories: categories.toDomain(),
            seed: seed
        )

        let existingAccounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let firstSortOrder = (existingAccounts.map(\.sortOrder).max() ?? -1) + 1
        // One budget per category: never add a second one next to the user's own.
        let budgetedCategories = Set(try context.fetch(FetchDescriptor<BudgetRecord>()).map(\.categoryId))

        // Reuse the user's own account when the sample set has one with the same name (case-insensitive)
        // and type, e.g. the seeded "Cash": no duplicate "Cash" in the account list. The reused account
        // stays un-flagged, so Clear never deletes it; only the sample transactions on it are removed.
        let reusable = existingAccounts.filter { !$0.isSample && !$0.isArchived }
        var accountIdMap: [UUID: UUID] = [:]
        for account in set.accounts {
            let key = Self.accountMatchKey(account.name)
            if let match = reusable.first(where: {
                $0.typeRaw == account.type.rawValue && Self.accountMatchKey($0.name) == key
            }) {
                accountIdMap[account.id] = match.id
            }
        }
        func mapped(_ id: UUID) -> UUID { accountIdMap[id] ?? id }

        do {
            var offset = 0
            for account in set.accounts where accountIdMap[account.id] == nil {
                let record = AccountRecord(account)
                record.sortOrder = firstSortOrder + offset
                record.isSample = true
                context.insert(record)
                offset += 1
            }
            for var transaction in set.transactions {
                transaction.accountId = mapped(transaction.accountId)
                transaction.toAccountId = transaction.toAccountId.map(mapped)
                context.insert(TransactionRecord(transaction, isSample: true))
            }
            for var rule in set.recurringRules {
                rule.accountId = mapped(rule.accountId)
                rule.toAccountId = rule.toAccountId.map(mapped)
                let record = try RecurringRuleRecord(rule)
                record.isSample = true
                // The sample history already contains past occurrences; without this the processor
                // would back-fill (auto-create) or surface (remind) them all again.
                if record.lastProcessedDate == nil { record.lastProcessedDate = now }
                context.insert(record)
            }
            for budget in set.budgets where !budgetedCategories.contains(budget.categoryId) {
                let record = BudgetRecord(budget)
                record.isSample = true
                context.insert(record)
            }
            // Values only on accounts the sample created: a sample value on the user's own account
            // (reused by name) would replace its balance until Clear.
            for valuation in set.valuations where accountIdMap[valuation.accountId] == nil {
                let record = ValuationRecord(valuation)
                record.isSample = true
                context.insert(record)
            }
            // Holdings with their values: only on accounts the sample created (PORT-P2-26, P2-GR-13).
            for holding in set.holdings where accountIdMap[holding.accountId] == nil {
                let record = HoldingRecord(holding)
                record.isSample = true
                context.insert(record)
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        NotificationCenter.default.post(name: .financeDataReplaced, object: nil)
    }

    /// Account names compare case-insensitively with surrounding/repeated whitespace collapsed.
    static func accountMatchKey(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    /// Deletes every sample record and nothing the user made. Two deliberate refinements:
    /// - Transactions created later FROM a sample recurring rule (auto-created / marked paid) are
    ///   sample-derived and go with it; otherwise they would point at a deleted rule and account.
    /// - A sample account that the user's own transactions or rules still use is kept (and
    ///   un-flagged) instead of being deleted out from under that data.
    static func clear(context: ModelContext) throws {
        // A data operation: a running automatic backup is cancelled, none starts (AB-16).
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }
        ImportService.clearUndo()   // before anything changes (IMP-GR-10, IMP-GR-16)
        BudgetImportService.clearUndo()
        BudgetSuggestionService.clearUndo()   // BUDSUG1: the same rule
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        let transactions = try context.fetch(FetchDescriptor<TransactionRecord>())
        let rules = try context.fetch(FetchDescriptor<RecurringRuleRecord>())
        let budgets = try context.fetch(FetchDescriptor<BudgetRecord>())
        let valuations = try context.fetch(FetchDescriptor<ValuationRecord>())
        let holdings = try context.fetch(FetchDescriptor<HoldingRecord>())

        let sampleRuleIds = Set(rules.filter(\.isSample).map(\.id))
        let isSampleTransaction: (TransactionRecord) -> Bool = { record in
            if record.isSample { return true }
            if let ruleId = record.recurringRuleId, sampleRuleIds.contains(ruleId) { return true }
            return false
        }

        let removedTransactions = transactions.filter(isSampleTransaction)
        let keptTransactions = transactions.filter { !isSampleTransaction($0) }
        let keptRules = rules.filter { !$0.isSample }

        var accountsInUse = Set<UUID>()
        for record in keptTransactions {
            accountsInUse.insert(record.accountId)
            if let to = record.toAccountId { accountsInUse.insert(to) }
        }
        for record in keptRules {
            accountsInUse.insert(record.accountId)
            if let to = record.toAccountId { accountsInUse.insert(to) }
        }
        // The user's own value on a sample account keeps that account (PORT-GR-8).
        for record in valuations where !record.isSample { accountsInUse.insert(record.accountId) }
        // …and so does a user's positions import onto it (P2-GR-13).
        for record in holdings where !record.isSample { accountsInUse.insert(record.accountId) }

        let receiptFiles = removedTransactions.compactMap(\.receiptFileName)
        var removedAccountIds = Set<UUID>()
        do {
            for record in removedTransactions { context.delete(record) }
            for record in rules where record.isSample { context.delete(record) }
            for record in budgets where record.isSample { context.delete(record) }
            for record in valuations where record.isSample { context.delete(record) }
            for record in holdings where record.isSample { context.delete(record) }
            for record in accounts where record.isSample {
                if accountsInUse.contains(record.id) {
                    record.isSample = false
                } else {
                    removedAccountIds.insert(record.id)
                    context.delete(record)
                }
            }
            let settings = AppSettingsRecord.fetchOrCreate(in: context)
            if let last = settings.lastUsedAccountId, removedAccountIds.contains(last) {
                settings.lastUsedAccountId = nil
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        // Records are gone from here on: tell screens holding references.
        NotificationCenter.default.post(name: .financeDataReplaced, object: nil)
        ReceiptStore.deleteUnreferenced(Set(receiptFiles), in: context)
    }
}
