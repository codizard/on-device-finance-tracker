import Foundation
import SwiftData
import FinanceCore

/// The one writer of recorded account points (portfolio P1, docs/requirements/PORTFOLIO.md §6.3):
/// investment values and — Accounts & net worth A2 — balance updates of every other account type
/// (ACCOUNTS_NET_WORTH.md §5.2; `ValuationRecord` with `sourceRaw = "balance"`). Points go in through
/// `ValueHistory.upsert` (one per account per day PER FAMILY, rounded to cents; ACC-GR-16); the
/// only delete is the user's explicit one, by id (PORT-GR-15, ACC-GR-5), which takes the value's
/// holdings with it (P2). A positions or values import writes its values through `stageImported` (no
/// save of its own). Nothing here ever writes a transaction or an opening balance (ACC-GR-4): a
/// balance update's difference is information, never an adjustment. Not actor-isolated, like the
/// other services (ARCHITECTURE.md as-built notes).
enum ValuationService {
    struct Entry: Equatable {
        var accountId: UUID
        var value: Decimal
        var note: String? = nil
        /// A4 (ACC-33): the number was read from a screenshot and saved as filled → the point's source
        /// is `balanceScreenshot` / `valueScreenshot` ("From a screenshot" in the history).
        var fromScreenshot: Bool = false
    }

    enum Failure: LocalizedError, Equatable {
        case negative
        case futureDate
        case unknownAccount
        /// An import tried to write or change a balance update (ACC-GR-13): imports write values only.
        case notAValue

        var errorDescription: String? {
            switch self {
            case .negative: return "A value or an estimate can't be negative."
            case .futureDate: return "The date can't be in the future."
            case .unknownAccount: return "That account is no longer here."
            case .notAValue: return "An import can't change a balance update."
            }
        }
    }

    /// The source a typed point of `account` is written with (§5.2 rule 1): a value ("manual") for an
    /// investment account, a balance update ("balance") for every other type.
    /// A4: a number saved as read from a screenshot gets the screenshot source of its family.
    static func typedSource(for family: ValuationFamily, fromScreenshot: Bool = false) -> String {
        if fromScreenshot {
            return family == .balance ? Valuation.balanceScreenshotSource : Valuation.valueScreenshotSource
        }
        return family == .balance ? Valuation.balanceSource : Valuation.manualSource
    }

    /// Records every entry for `day` in one save (the Update Values / Update Balances sheet's batch;
    /// ACC-GR-3). Each entry's family is its account's (`Account.valuationFamily`, read from the
    /// store now): an investment gets a value (≥ 0), any other type a balance update (any sign, the
    /// balance itself: a card owing $803.10 is −803.10). An entry for a day that already has a point of
    /// that family updates it in place; a point of the other family that day is never touched
    /// (ACC-GR-16). Nothing is written if any entry is invalid, its account is gone, or the save
    /// fails (rolled back). Touches no transaction, no opening balance, no other account (ACC-GR-4).
    static func record(_ entries: [Entry], day: Date, context: ModelContext, calendar: Calendar,
                       now: Date = Date(), save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) else { throw Failure.futureDate }
        // One entry per account (the last one wins): one point per account per day.
        var unique: [Entry] = []
        for entry in entries {
            unique.removeAll { $0.accountId == entry.accountId }
            unique.append(entry)
        }
        let accounts = Dictionary(try context.fetch(FetchDescriptor<AccountRecord>()).map { ($0.id, $0) },
                                  uniquingKeysWith: { a, _ in a })
        var families: [UUID: ValuationFamily] = [:]
        for entry in unique {
            guard let account = accounts[entry.accountId], !account.isGone else { throw Failure.unknownAccount }
            let family = account.toDomain().valuationFamily
            // A value and a property's estimate are ≥ 0 (§5.2 rule 4); every other balance any sign.
            if (family == .value || account.accountType == .property) && entry.value < 0 { throw Failure.negative }
            families[entry.accountId] = family
        }
        let records = try context.fetch(FetchDescriptor<ValuationRecord>())
        let existing = records.toDomain()
        do {
            for entry in unique {
                let v = ValueHistory.upsert(value: entry.value, day: day, accountId: entry.accountId, note: entry.note,
                                            source: typedSource(for: families[entry.accountId] ?? .value,
                                                                fromScreenshot: entry.fromScreenshot),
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
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Edits one saved point (value, day, note) by id; its family (source) stays. A value can't be
    /// negative; a balance update can. Moving it onto a day that already has a point of the same
    /// account AND family is refused (one per day per family, ACC-GR-16; a point of the other family
    /// that day doesn't clash and is never touched); returns false when nothing was changed.
    @discardableResult
    static func edit(id: UUID, value: Decimal, day: Date, note: String, context: ModelContext,
                     calendar: Calendar, now: Date = Date()) throws -> Bool {
        guard calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) else { throw Failure.futureDate }
        let records = try context.fetch(FetchDescriptor<ValuationRecord>())
        guard let record = records.first(where: { $0.id == id }) else { return false }
        let family = Valuation.family(ofSource: record.sourceRaw)
        let isProperty = try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.id == record.accountId }?
            .accountType == .property
        guard (family == .balance && !isProperty) || value >= 0 else { throw Failure.negative }
        let clash = records.contains {
            $0.id != id && $0.accountId == record.accountId && Valuation.family(ofSource: $0.sourceRaw) == family
                && calendar.isDate($0.date, inSameDayAs: day)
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

    /// Stages a positions / values import's values (`PositionsImportPlan.valuationInserts` /
    /// `valuationUpdates`, `ValuesImportPlan.Changes`) in `context` WITHOUT saving. Every check runs
    /// before the first change, so a throw changes nothing: imports write VALUES only — an insert or
    /// update of the balance family, or an update of a stored balance update, is refused (ACC-GR-13);
    /// an update must still exist for the same account and day; an insert must not meet an existing
    /// value of that account and day (one per account per day per family: a balance update of that
    /// day is no clash and stays untouched, ACC-GR-16). An updated value becomes the user's
    /// (`isSample = false`), like a typed one.
    static func stageImported(inserts: [Valuation], updates: [Valuation], adopt: [UUID] = [], context: ModelContext,
                              calendar: Calendar) throws {
        let records = try context.fetch(FetchDescriptor<ValuationRecord>())
        let byId = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for v in inserts + updates where v.family != .value { throw Failure.notAValue }
        for v in updates {
            guard let r = byId[v.id], r.accountId == v.accountId, calendar.isDate(r.date, inSameDayAs: v.date) else {
                throw StaleImport(detail: "a value it replaces is gone")
            }
            guard Valuation.family(ofSource: r.sourceRaw) == .value else { throw Failure.notAValue }
        }
        for v in inserts {
            if byId[v.id] != nil || records.contains(where: {
                $0.accountId == v.accountId && Valuation.family(ofSource: $0.sourceRaw) == .value
                    && calendar.isDate($0.date, inSameDayAs: v.date)
            }) {
                throw StaleImport(detail: "a value for that day was added")
            }
            guard v.value >= 0 else { throw Failure.negative }
        }
        for v in updates {
            guard v.value >= 0 else { throw Failure.negative }
        }
        // A values file that has a sample value's exact value (backlog 7): that value is still a
        // sample VALUE of the value family, else the preview is stale.
        for id in adopt {
            guard let r = byId[id], r.isSample, Valuation.family(ofSource: r.sourceRaw) == .value else {
                throw StaleImport(detail: "a sample value it keeps as yours changed")
            }
        }
        // Only the flag: the value, day, note, source and dates stay as they are.
        for id in adopt { byId[id]?.isSample = false }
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

    /// Every recorded point (values and balance updates), as values — read only. Import planning
    /// reads them through here so the import files never name the record type (G5).
    static func allPoints(context: ModelContext) throws -> [Valuation] {
        try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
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
