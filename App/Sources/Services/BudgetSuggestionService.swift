import Foundation
import SwiftData
import FinanceCore

/// BUDSUG1 "Suggest budgets from my spending": the store → FinanceCore `BudgetSuggestions` → the preview →
/// ONE save. No stored-schema change and no new write path:
/// - `prepare` reads only (every transaction — budgets are household-wide, the person filter is never
///   applied; sample transactions only when there is nothing else).
/// - `apply`: checks the store's budgets and categories are what the preview read, then writes exactly the
///   plan — new budgets through `BudgetEditing.insert`, and only the limits the user chose "Use $…" for
///   through `BudgetEditing.setLimit` — in ONE save, rolled back on failure. "Keep yours" (the default)
///   never changes a budget. Nothing is deleted and no category is created.
/// - `undo`: takes back what the last Apply wrote and nobody changed since, through BUDIMP1's
///   `BudgetImportService.undo(_:context:save:)` (the one place budget writes are taken back). The Undo
///   record is kept in memory for this session (like BUDIMP1's) and forgotten on restore, erase and clear
///   sample data (`clearUndo`, called next to `BudgetImportService.clearUndo`).
///
/// Not actor-isolated (same as the other services): call it with the context you own.
enum BudgetSuggestionService {
    enum Failure: LocalizedError, Equatable {
        case stale
        case nothingToSave
        case saveFailed(String)
        case nothingToUndo

        var errorDescription: String? {
            switch self {
            case .stale: return "Your budgets or categories changed while the suggestions were open. Open them again."
            case .nothingToSave: return "Nothing to save: every ticked row keeps your budget."
            case let .saveFailed(reason): return "Nothing was saved. \(reason). Your budgets are as they were."
            case .nothingToUndo: return "There are no suggested budgets to undo."
            }
        }
    }

    /// The name on the Undo record (`BudgetImportUndo.fileName`).
    static let undoName = "Suggested from your spending"

    /// The preview's state: the store as read, the suggestions, and the seed of the new budgets' ids.
    struct Session: Identifiable, Sendable {
        let id = UUID()
        var existing: BudgetImportService.Existing
        var suggestions: BudgetSuggestionSet
        var now: Date

        func plan(_ choices: [UUID: BudgetSuggestionChoice]) -> BudgetSuggestionPlan {
            BudgetSuggestions.plan(suggestions, choices: choices, idSeed: id)
        }
    }

    /// Reads the store and suggests. Writes nothing.
    static func prepare(context: ModelContext, now: Date = Date(), currencyCode: String? = nil,
                        calendar: Calendar = DashboardSnapshot.calendar) throws -> Session {
        let existing = try BudgetImportService.existing(context: context)
        let records = try context.fetch(FetchDescriptor<TransactionRecord>())
        let sampleIds = Set(records.filter(\.isSample).map(\.id))
        let set = BudgetSuggestions.suggest(transactions: records.toDomain(), categories: existing.categories,
                                            budgets: existing.budgets, sampleTransactionIds: sampleIds,
                                            asOf: now, calendar: calendar, currencyCode: currencyCode)
        return Session(existing: existing, suggestions: set, now: now)
    }

    // MARK: - Apply (one save)

    /// Writes exactly `session.plan(choices)` in one save and keeps its Undo for the session. Returns the
    /// result line. `save` is injectable so tests can count or fail it.
    @discardableResult
    static func apply(_ session: Session, choices: [UUID: BudgetSuggestionChoice], context: ModelContext,
                      now: Date = Date(), save: (ModelContext) throws -> Void = { try $0.save() }) throws -> String {
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }
        guard try BudgetImportService.existing(context: context).fingerprint == session.existing.fingerprint else {
            throw Failure.stale
        }
        let plan = session.plan(choices)
        guard !plan.writesNothing else { throw Failure.nothingToSave }
        let records = try context.fetch(FetchDescriptor<BudgetRecord>())
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let budgeted = Set(records.map(\.categoryId))
        for change in plan.changes {
            guard let record = byId[change.budgetId], record.monthlyLimit == change.from else { throw Failure.stale }
        }
        // One budget per category, ever.
        guard plan.newBudgets.allSatisfy({ !budgeted.contains($0.categoryId) }) else { throw Failure.stale }
        do {
            for budget in plan.newBudgets { BudgetEditing.insert(budget, createdAt: now, context: context) }
            for change in plan.changes { if let record = byId[change.budgetId] { BudgetEditing.setLimit(change.to, on: record) } }
            try save(context)
        } catch {
            context.rollback()
            throw Failure.saveFailed(error.localizedDescription)
        }
        lastUndo = plan.undoRecord(name: undoName, time: now)
        return resultLine(plan)
    }

    /// "Added 5 budgets from your spending; changed 1; kept 2 of yours. Undo is available until you close the app."
    static func resultLine(_ plan: BudgetSuggestionPlan) -> String {
        var parts: [String] = []
        if !plan.newBudgets.isEmpty { parts.append("added \(ImportText.plural(plan.newBudgets.count, "budget")) from your spending") }
        if !plan.changes.isEmpty { parts.append("changed \(ImportText.plural(plan.changes.count, "budget")) to the suggestion") }
        if plan.keptCount > 0 { parts.append("kept \(plan.keptCount) of yours") }
        let text = parts.joined(separator: "; ")
        return text.prefix(1).uppercased() + text.dropFirst() + ". Undo is available until you close the app."
    }

    // MARK: - Undo (session memory)

    /// The last Apply of this session. Not stored (no schema change): gone when the app quits.
    static var lastUndo: BudgetImportUndo?

    /// Forgets the Undo: restore, erase all data and clear sample data replace or remove the records it
    /// refers to, so it goes before they change (like `BudgetImportService.clearUndo`).
    static func clearUndo() { lastUndo = nil }

    static let undoTitle = "Undo suggested budgets"

    /// Takes back the last Apply: budgets it added and nobody changed are removed, limits it changed and
    /// nobody changed again get their old amount back. One save. Returns the result line.
    @discardableResult
    static func undo(context: ModelContext, save: (ModelContext) throws -> Void = { try $0.save() }) throws -> String {
        guard let undo = lastUndo else { throw Failure.nothingToUndo }
        let plan: BudgetUndoPlan
        do {
            plan = try BudgetImportService.undo(undo, context: context, save: save)
        } catch let BudgetImportService.Failure.saveFailed(reason) {
            throw Failure.saveFailed(reason)
        }
        lastUndo = nil
        var done: [String] = []
        if !plan.deleteBudgets.isEmpty { done.append("removed \(ImportText.plural(plan.deleteBudgets.count, "budget"))") }
        if !plan.restore.isEmpty { done.append("put back \(plan.restore.count) of your amounts") }
        var line = "Undid the suggested budgets: " + (done.isEmpty ? "nothing left to take back." : done.joined(separator: ", ") + ".")
        if !plan.kept.isEmpty { line += " " + plan.kept.joined(separator: " ") }
        return line
    }
}
