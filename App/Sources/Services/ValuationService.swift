import Foundation
import SwiftData
import FinanceCore

/// The one writer of recorded account values (portfolio P1, docs/requirements/PORTFOLIO.md §6.3).
/// Values go in through `ValueHistory.upsert` (one per account per day, rounded to cents); the
/// only delete is the user's explicit one, by id (PORT-GR-15), which takes the value's holdings with
/// it (P2). A positions import writes its values through `stageImported` (no save of its own:
/// `PositionsImportService` saves the values and holdings together). Not actor-isolated, like the
/// other services (ARCHITECTURE.md as-built notes).
enum ValuationService {
    struct Entry: Equatable {
        var accountId: UUID
        var value: Decimal
        var note: String? = nil
    }

    enum Failure: LocalizedError, Equatable {
        case negative
        case futureDate

        var errorDescription: String? {
            switch self {
            case .negative: return "A value can't be negative."
            case .futureDate: return "The date can't be in the future."
            }
        }
    }

    /// Records every entry for `day` in one save (the Update Values sheet's batch). An entry for a
    /// day that already has a value updates it in place. Nothing is written if any entry is invalid
    /// or the save fails (rolled back). Touches no transaction.
    static func record(_ entries: [Entry], day: Date, context: ModelContext, calendar: Calendar,
                       now: Date = Date()) throws {
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) else { throw Failure.futureDate }
        guard entries.allSatisfy({ $0.value >= 0 }) else { throw Failure.negative }
        // One entry per account (the last one wins): one value per account per day.
        var unique: [Entry] = []
        for entry in entries {
            unique.removeAll { $0.accountId == entry.accountId }
            unique.append(entry)
        }
        let records = try context.fetch(FetchDescriptor<ValuationRecord>())
        let existing = records.toDomain()
        do {
            for entry in unique {
                let v = ValueHistory.upsert(value: entry.value, day: day, accountId: entry.accountId, note: entry.note,
                                            existing: existing, calendar: calendar, now: now)
                if let record = records.first(where: { $0.id == v.id }) {
                    record.update(from: v)
                    // The user's value now: a sample value of that day becomes theirs, so Clear
                    // sample data and backups keep it (Guardrails review, P1).
                    record.isSample = false
                } else {
                    context.insert(ValuationRecord(v))
                }
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Edits one saved value (value, day, note) by id. Moving it onto a day that already has a value
    /// of the same account is refused (one value per day); returns false when nothing was changed.
    @discardableResult
    static func edit(id: UUID, value: Decimal, day: Date, note: String, context: ModelContext,
                     calendar: Calendar, now: Date = Date()) throws -> Bool {
        guard value >= 0 else { throw Failure.negative }
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) else { throw Failure.futureDate }
        let records = try context.fetch(FetchDescriptor<ValuationRecord>())
        guard let record = records.first(where: { $0.id == id }) else { return false }
        let clash = records.contains {
            $0.id != id && $0.accountId == record.accountId && calendar.isDate($0.date, inSameDayAs: day)
        }
        guard !clash else { return false }
        let start = calendar.startOfDay(for: day)
        record.date = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start) ?? start
        record.value = Valuation.normalize(value)
        record.note = note
        record.updatedAt = now
        record.isSample = false   // edited by the user: theirs from now on
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        return true
    }

    /// The store changed since a positions import plan was made (it would write a second value for a
    /// day, or update a value that is gone): nothing is changed; the user imports again.
    struct StaleImport: LocalizedError, Equatable {
        var detail: String
        var errorDescription: String? { "The data changed while the preview was open (\(detail)). Open the file again." }
    }

    /// Stages a positions import's values (`PositionsImportPlan.valuationInserts` / `valuationUpdates`)
    /// in `context` WITHOUT saving. Every check runs before the first change, so a throw changes
    /// nothing: an update must still exist for the same account and day; an insert must not meet an
    /// existing value of that account and day (one value per account per day). An updated value
    /// becomes the user's (`isSample = false`), like a typed one.
    static func stageImported(inserts: [Valuation], updates: [Valuation], context: ModelContext,
                              calendar: Calendar) throws {
        let records = try context.fetch(FetchDescriptor<ValuationRecord>())
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for v in updates {
            guard let r = byId[v.id], r.accountId == v.accountId, calendar.isDate(r.date, inSameDayAs: v.date) else {
                throw StaleImport(detail: "a value it replaces is gone")
            }
        }
        for v in inserts {
            if byId[v.id] != nil || records.contains(where: { $0.accountId == v.accountId && calendar.isDate($0.date, inSameDayAs: v.date) }) {
                throw StaleImport(detail: "a value for that day was added")
            }
            guard v.value >= 0 else { throw Failure.negative }
        }
        for v in updates {
            guard v.value >= 0 else { throw Failure.negative }
        }
        for v in updates {
            byId[v.id]?.update(from: v)
            byId[v.id]?.isSample = false
        }
        for v in inserts { context.insert(ValuationRecord(v)) }
    }

    /// How many holdings `delete(id:)` removes with the value (the confirmation names them).
    /// Accounts that have a recorded value or a holding (reads only). Import undo keeps such an
    /// account (IMP-30c) without naming the value records itself.
    static func accountIdsWithValuesOrHoldings(context: ModelContext) throws -> Set<UUID> {
        var ids = Set(try context.fetch(FetchDescriptor<ValuationRecord>()).map(\.accountId))
        ids.formUnion(try context.fetch(FetchDescriptor<HoldingRecord>()).map(\.accountId))
        return ids
    }

    static func holdingCount(ofValuation id: UUID, context: ModelContext) -> Int {
        let holdings = ((try? context.fetch(FetchDescriptor<HoldingRecord>())) ?? []).toDomain()
        return ValueHistory.holdingsToDelete(withValuation: id, holdings: holdings).count
    }

    /// Deletes exactly the value with `id` and its holdings (portfolio P2, P2-GR-12) in ONE save;
    /// a no-op (false) when it isn't there. Holdings of any other value, and orphan holdings, stay.
    @discardableResult
    static func delete(id: UUID, context: ModelContext) throws -> Bool {
        let records = try context.fetch(FetchDescriptor<ValuationRecord>())
        guard let record = records.first(where: { $0.id == id }) else { return false }
        let holdings = try context.fetch(FetchDescriptor<HoldingRecord>())
        let doomed = Set(ValueHistory.holdingsToDelete(withValuation: id, holdings: holdings.toDomain()).map(\.id))
        for holding in holdings where doomed.contains(holding.id) { context.delete(holding) }
        context.delete(record)
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        return true
    }
}
