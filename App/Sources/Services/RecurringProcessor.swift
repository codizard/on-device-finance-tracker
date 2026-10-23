import Foundation
import SwiftData
import FinanceCore

/// Applies recurring rules to the store. All schedule math is FinanceCore's `RecurrenceEngine`; this
/// type only maps records <-> domain values, inserts what the engine returns, and advances each rule's
/// `lastProcessedDate` (the engine never mutates rules).
///
/// ## lastProcessedDate semantics
/// `RecurrenceEngine.dueItems` treats every occurrence `<= lastProcessedDate` as handled.
///
/// - Auto-create rules (`run`): after inserting the engine's generated transactions, the rule's
///   `lastProcessedDate` becomes `now` (never moved backwards). Generation is also deduplicated by
///   the engine (ruleId + calendar day against existing transactions), so running twice — or a crash
///   between insert and the rule update — never double-creates.
/// - Remind rules are never touched by `run`. The user resolves the OLDEST due occurrence at a time
///   (`markPaid` / `skip`); that sets `lastProcessedDate` to exactly that occurrence's date, so the
///   next missed occurrence (if any) is still due and surfaces next. Resolving any occurrence other
///   than the oldest is refused, which keeps "handled" a simple prefix of the schedule.
/// - Pausing then resuming a rule (`setActive`) restarts it from `now`: occurrences that fell inside
///   the pause are neither back-filled (auto-create) nor surfaced as reminders.
/// - A brand-new rule has `lastProcessedDate == nil`: an auto-create rule whose start date is in the
///   past back-fills from its start date (deliberate — the user picked that date).
///
/// Not actor-isolated on purpose: callers pass the context they own (the main context from views).
/// Under the iOS 17 SDK, View helper methods are nonisolated, so a `@MainActor` type here would make
/// every call from such a method a compile error.
struct RecurringProcessor {
    /// Gregorian in the device's current time zone, matching how dates are entered and displayed.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar
    }

    static var engine: RecurrenceEngine { RecurrenceEngine(calendar: calendar) }

    /// Generates due transactions for every active auto-create rule and advances those rules.
    /// Safe to call repeatedly (launch, every foreground).
    static func run(context: ModelContext, now: Date = .now) {
        guard let ruleRecords = try? context.fetch(FetchDescriptor<RecurringRuleRecord>()) else { return }

        // Only active auto-create rules with a readable frequency are processed.
        var processed: [(record: RecurringRuleRecord, rule: RecurringRule)] = []
        for record in ruleRecords where record.mode == .autoCreate && record.isActive {
            if let rule = record.toDomain() { processed.append((record, rule)) }
        }
        guard !processed.isEmpty else { return }

        let existing = existingRecurringTransactions(in: context)
        let generated = engine.transactionsToGenerate(processed.map { $0.rule }, existing: existing, asOf: now)
        for transaction in generated {
            // Auto-created without the user looking at it: queue it for review (Monarch-style).
            var flagged = transaction
            flagged.needsReview = true
            context.insert(TransactionRecord(flagged))
        }
        for item in processed {
            item.record.lastProcessedDate = advanced(item.record.lastProcessedDate, to: now)
        }
        try? context.save()
    }

    // MARK: - Remind-mode actions

    /// The oldest unresolved due occurrence of a remind rule, or nil if nothing is due.
    static func oldestDueDate(for record: RecurringRuleRecord, now: Date = .now) -> Date? {
        guard record.mode == .remind, let rule = record.toDomain() else { return nil }
        return engine.dueItems([rule], asOf: now).first?.date
    }

    /// Records a remind occurrence as paid: inserts its transaction (dated on the occurrence) and marks
    /// that occurrence handled. `occurrence` must be the oldest due date; otherwise nothing happens.
    /// Returns true when the occurrence was resolved.
    @discardableResult
    static func markPaid(_ record: RecurringRuleRecord, occurrence: Date, context: ModelContext, now: Date = .now) -> Bool {
        guard let rule = record.toDomain(), oldestDueDate(for: record, now: now) == occurrence else { return false }

        // Field mapping mirrors RecurrenceEngine.transactionsToGenerate so both modes produce the same
        // shape of transaction. Skip the insert if one already exists for that rule on that day.
        let alreadyRecorded = existingRecurringTransactions(in: context).contains {
            $0.recurringRuleId == rule.id && calendar.isDate($0.date, inSameDayAs: occurrence)
        }
        if !alreadyRecorded {
            let transaction = FinanceCore.Transaction(
                date: occurrence,
                amount: rule.amount,
                type: rule.type,
                categoryId: rule.type == .transfer ? nil : rule.categoryId,
                merchant: rule.merchant.isEmpty ? rule.name : rule.merchant,
                accountId: rule.accountId,
                toAccountId: rule.type == .transfer ? rule.toAccountId : nil,
                recurringRuleId: rule.id,
                createdAt: now,
                updatedAt: now
            )
            guard Validation.isValid(transaction) else { return false }
            context.insert(TransactionRecord(transaction))
        }
        record.lastProcessedDate = advanced(record.lastProcessedDate, to: occurrence)
        try? context.save()
        return true
    }

    /// Marks the oldest due remind occurrence handled without creating a transaction.
    @discardableResult
    static func skip(_ record: RecurringRuleRecord, occurrence: Date, context: ModelContext, now: Date = .now) -> Bool {
        guard oldestDueDate(for: record, now: now) == occurrence else { return false }
        record.lastProcessedDate = advanced(record.lastProcessedDate, to: occurrence)
        try? context.save()
        return true
    }

    // MARK: - Pause / resume

    /// Pauses or resumes a rule. Resuming restarts the schedule from `now` (see type docs).
    static func setActive(_ record: RecurringRuleRecord, _ active: Bool, context: ModelContext, now: Date = .now) {
        if active && !record.isActive {
            record.lastProcessedDate = advanced(record.lastProcessedDate, to: now)
        }
        record.isActive = active
        try? context.save()
        if active { run(context: context, now: now) }
    }

    // MARK: - Helpers

    /// `lastProcessedDate` only moves forward (guards against device clock changes).
    static func advanced(_ current: Date?, to date: Date) -> Date {
        guard let current else { return date }
        return max(current, date)
    }

    /// Transactions that came from a rule. Filtered in memory: optional-UUID predicates are avoided.
    private static func existingRecurringTransactions(in context: ModelContext) -> [FinanceCore.Transaction] {
        let records = (try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []
        return records.filter { $0.recurringRuleId != nil }.map { $0.toDomain() }
    }
}
