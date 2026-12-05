import Foundation
import SwiftData
import FinanceCore

/// BUDIMP1 "Bring your budgets": a YNAB `Plan.csv`, a Monarch budget export (best known layout) or any
/// sheet with a category and a monthly amount column → the preview → ONE save. Reading, the month,
/// matching and the plan are FinanceCore (`BudgetImport`); this type takes a snapshot of the store,
/// and is the ONLY writer of a budget import and of its Undo:
/// - `apply`: checks the store didn't change since the preview, then writes exactly the plan — the new
///   categories, the new budgets (through `BudgetEditing`) and only the existing budgets the user chose
///   "Use file's" for — in ONE save, rolled back on failure. "Keep yours" (the default) never changes a
///   budget.
/// - `undo`: takes back what the last budget import wrote and nobody changed since (`BudgetUndoPlan`),
///   in ONE save. The Undo record is kept in memory for this session only: storing it would need a new
///   stored record or key (no stored-schema change in BUDIMP1), so it is gone when the app quits — the
///   result line says so.
///
/// Not actor-isolated (same as the other services): call `apply` / `undo` with the context you own.
enum BudgetImportService {
    enum Failure: LocalizedError, Equatable {
        case stale
        case nothingToImport
        case saveFailed(String)
        case nothingToUndo

        var errorDescription: String? {
            switch self {
            case .stale: return "Your budgets or categories changed while the preview was open. Open the file again."
            case .nothingToImport: return "Everything in this file is already in your budgets. Nothing to import."
            case let .saveFailed(reason): return "Nothing was imported. \(reason). Your budgets are as they were."
            case .nothingToUndo: return "There is no budget import to undo."
            }
        }
    }

    /// The store as values, for planning. Reads only.
    struct Existing: Sendable, Equatable {
        var categories: [FinanceCore.Category]
        var budgets: [Budget]

        /// Order-free, so a re-fetch in another order is the same store.
        var fingerprint: Set<String> {
            Set(categories.map { "c\($0.id)|\($0.name)|\($0.parentId?.uuidString ?? "")|\($0.isArchived)" }
                + budgets.map { "b\($0.id)|\($0.categoryId)|\($0.monthlyLimit)" })
        }
    }

    static func existing(context: ModelContext) throws -> Existing {
        Existing(categories: try context.fetch(FetchDescriptor<CategoryRecord>()).toDomain(),
                 budgets: try context.fetch(FetchDescriptor<BudgetRecord>()).map { $0.toDomain() })
    }

    /// One budget file, read, with the user's column choice (a sheet) — the preview's state.
    struct Session: Identifiable, Sendable {
        let id = UUID()
        var fileName: String
        var table: ImportTable
        var layout: BudgetLayout
        var existing: Existing
        var file: BudgetFile
        var now: Date

        /// The header cells, for "Which column is the category / the monthly amount?".
        var columnNames: [String] { BudgetImport.columnNames(table) }

        func plan(useFile: Set<Int> = []) -> BudgetImportPlan {
            BudgetImport.plan(file, categories: existing.categories, budgets: existing.budgets, useFile: useFile, idSeed: id)
        }

        /// The same file read with other columns (a sheet's mapping). Pure.
        func with(layout: BudgetLayout) -> Session {
            var copy = self
            copy.layout = layout
            copy.file = BudgetImport.read(table, layout: layout, calendar: ImportService.calendar, now: now)
            return copy
        }
    }

    /// A read table as a budget session: `layout` (detected), else a suggestion for the user to confirm. Pure.
    static func prepare(fileName: String, table: ImportTable, layout: BudgetLayout?, existing: Existing,
                        now: Date = Date()) -> Session {
        let layout = layout ?? BudgetImport.suggest(table)
        return Session(fileName: fileName, table: table, layout: layout, existing: existing,
                       file: BudgetImport.read(table, layout: layout, calendar: ImportService.calendar, now: now), now: now)
    }

    /// Bytes → a budget session (Budgets → Import budgets…: every file is read as budgets). Pure.
    static func prepare(_ file: ImportService.PickedFile, existing: Existing, now: Date = Date()) -> Result<Session, ImportRefusal> {
        ImportReader.read(file.data, fileName: file.fileName, sheet: file.sheet).flatMap { table in
            guard table.bankFile == nil, table.rows.count > 1 else { return .failure(.empty) }
            return .success(prepare(fileName: file.fileName, table: table, layout: BudgetImport.detect(table),
                                    existing: existing, now: now))
        }
    }

    // MARK: - Apply (one save)

    /// Writes exactly `session.plan(useFile:)` in one save and keeps its Undo for the session.
    /// Returns the result line. `save` is injectable so tests can count or fail it.
    @discardableResult
    static func apply(_ session: Session, useFile: Set<Int>, context: ModelContext, now: Date = Date(),
                      save: (ModelContext) throws -> Void = { try $0.save() }) throws -> String {
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }
        // The store must be what the preview planned against.
        guard try existing(context: context).fingerprint == session.existing.fingerprint else { throw Failure.stale }
        let plan = session.plan(useFile: useFile)
        guard !plan.writesNothing else { throw Failure.nothingToImport }
        let records = try context.fetch(FetchDescriptor<BudgetRecord>())
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for change in plan.changes {
            guard let record = byId[change.budgetId], record.monthlyLimit == change.from else { throw Failure.stale }
        }
        do {
            for category in plan.newCategories { context.insert(CategoryRecord(category)) }
            for budget in plan.newBudgets { BudgetEditing.insert(budget, createdAt: now, context: context) }
            for change in plan.changes { if let record = byId[change.budgetId] { BudgetEditing.setLimit(change.to, on: record) } }
            try save(context)
        } catch {
            context.rollback()
            throw Failure.saveFailed(error.localizedDescription)
        }
        lastUndo = BudgetImportUndo(fileName: session.fileName, time: now, plan: plan)
        return resultLine(plan)
    }

    /// "Added 5 budgets (2 new categories) from Plan.csv; changed 1; kept 2 of yours. Undo is available until you close the app."
    static func resultLine(_ plan: BudgetImportPlan) -> String {
        var parts: [String] = []
        if !plan.newBudgets.isEmpty {
            var add = "Added \(ImportText.plural(plan.newBudgets.count, "budget"))"
            if !plan.newCategories.isEmpty {
                add += " (\(plan.newCategories.count) new \(plan.newCategories.count == 1 ? "category" : "categories"))"
            }
            parts.append(add)
        }
        if !plan.changes.isEmpty { parts.append("changed \(ImportText.plural(plan.changes.count, "budget")) to the file's amount") }
        if plan.keptCount > 0 { parts.append("kept \(plan.keptCount) of yours") }
        let text = parts.joined(separator: "; ")
        return text.prefix(1).uppercased() + text.dropFirst() + ". Undo is available until you close the app."
    }

    // MARK: - Undo (session memory)

    /// The last budget import of this session. Not stored (no schema change): gone when the app quits.
    static var lastUndo: BudgetImportUndo?

    /// Forgets the budget Undo: restore, erase all data and clear sample data replace or remove the
    /// records it refers to, so it goes before they change (like `ImportService.clearUndo`, IMP-GR-16).
    static func clearUndo() { lastUndo = nil }

    /// "Undo budget import (Plan.csv)".
    static func undoTitle(_ undo: BudgetImportUndo) -> String { "Undo budget import (\(undo.fileName))" }

    /// Takes back the last budget import: budgets it added and nobody changed are removed, budgets it
    /// changed and nobody changed again get their old amount back, categories it created are removed
    /// when unchanged and nothing uses them. One save. Returns the result line.
    @discardableResult
    static func undo(context: ModelContext, save: (ModelContext) throws -> Void = { try $0.save() }) throws -> String {
        guard let undo = lastUndo else { throw Failure.nothingToUndo }
        let plan = try self.undo(undo, context: context, save: save)
        lastUndo = nil
        var line = "Undid the budget import from \(undo.fileName): "
        var done: [String] = []
        if !plan.deleteBudgets.isEmpty { done.append("removed \(ImportText.plural(plan.deleteBudgets.count, "budget"))") }
        if !plan.restore.isEmpty { done.append("put back \(plan.restore.count) of your amounts") }
        if !plan.deleteCategories.isEmpty {
            done.append("removed \(plan.deleteCategories.count) new \(plan.deleteCategories.count == 1 ? "category" : "categories")")
        }
        line += done.isEmpty ? "nothing left to take back." : done.joined(separator: ", ") + "."
        if !plan.kept.isEmpty { line += " " + plan.kept.joined(separator: " ") }
        return line
    }

    /// Takes back `undo` (a budget import's, or BUDSUG1's suggestions'): what it wrote and nobody changed
    /// since (`BudgetUndoPlan`), in ONE save, rolled back on failure. The only place a budget write is
    /// taken back; the callers keep and forget their own Undo record.
    @discardableResult
    static func undo(_ undo: BudgetImportUndo, context: ModelContext,
                     save: (ModelContext) throws -> Void = { try $0.save() }) throws -> BudgetUndoPlan {
        let hold = DataOperationGate.shared.begin()
        defer { hold.end() }
        let categoryRecords = try context.fetch(FetchDescriptor<CategoryRecord>())
        let budgetRecords = try context.fetch(FetchDescriptor<BudgetRecord>())
        var used = Set(try context.fetch(FetchDescriptor<TransactionRecord>()).compactMap(\.categoryId))
        used.formUnion(try context.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap(\.categoryId))
        let plan = BudgetUndoPlan.make(undo, categories: categoryRecords.toDomain(), budgets: budgetRecords.map { $0.toDomain() },
                                       usedCategoryIds: used)
        let deleteBudgets = Set(plan.deleteBudgets)
        let deleteCategories = Set(plan.deleteCategories)
        let restore = Dictionary(plan.restore.map { ($0.budgetId, $0.from) }, uniquingKeysWith: { a, _ in a })
        do {
            for record in budgetRecords {
                if deleteBudgets.contains(record.id) { context.delete(record) }
                else if let from = restore[record.id] { BudgetEditing.setLimit(from, on: record) }
            }
            for record in categoryRecords where deleteCategories.contains(record.id) { context.delete(record) }
            try save(context)
        } catch {
            context.rollback()
            throw Failure.saveFailed(error.localizedDescription)
        }
        return plan
    }
}
