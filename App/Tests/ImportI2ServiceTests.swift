import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Import I2 "Any file" data safety (docs/requirements/IMPORT.md §8 as it applies to I2), through the
/// real service the screens call: column mapping (IMP-33), remembered layouts (IMP-34) and accounts
/// (IMP-9, `importLayouts` / `importAccountMap`, IMP-GR-7), paste (IMP-35), pending rows (IMP-14), the
/// balance check (IMP-11) and wide values sheets through the unchanged values rules (IMP-46, GR-14).
/// Each test is required by name in `scripts/verify.sh`. Fixtures are dated 2025, `now` is fixed.
@MainActor
final class ImportI2ServiceTests: XCTestCase {
    private var container: ModelContainer?
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "ImportI2ServiceTests-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        ImportService.defaults = suite
    }

    override func tearDown() {
        ImportService.defaults = .standard
        suite.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var calendar: Calendar { ImportService.calendar }
    private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    private var now: Date { day(2026, 10, 16) }

    private func fixture(_ name: String) throws -> String {
        let path = try XCTUnwrap(Bundle(for: Self.self).path(forResource: name, ofType: "csv"), "missing \(name).csv")
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    private func picked(_ name: String) throws -> ImportService.PickedFile {
        ImportService.PickedFile(fileName: "\(name).csv", data: Data(try fixture(name).utf8))
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try context.save()
        return context
    }

    private func table(_ file: ImportService.PickedFile) throws -> ImportTable {
        guard case let .success(t) = ImportReader.read(file.data, fileName: file.fileName) else { throw ImportService.Failure.unreadableFile }
        return t
    }

    /// The credit-union file's suggestion, purchases negative (the user's sign choice).
    private func creditUnionLayout(_ file: ImportService.PickedFile) throws -> ImportLayout {
        var l = ImportLayout.suggest(for: try table(file), calendar: calendar, now: now)
        l.purchases = .negative
        return l
    }

    private func mappedSession(_ context: ModelContext, _ file: ImportService.PickedFile, layout: ImportLayout? = nil,
                               remembered: ImportService.Remembered = ImportService.Remembered()) throws -> ImportService.Session {
        let kinds: [ImportKind?] = [try .layout(layout ?? creditUnionLayout(file))]
        let prepared = ImportService.prepare([file], kinds: kinds, existing: try ImportService.existing(context: context), now: now,
                                             remembered: remembered)
        guard case let .transactions(s) = prepared else { XCTFail("\(prepared)"); throw ImportService.Failure.nothingToImport }
        return s
    }

    /// "Which account?" answered with `target` (a new account named "Credit Union" for `.new`).
    private func answered(_ s: ImportService.Session, _ target: ImportAccountTarget) throws -> ImportService.Session {
        let q = try XCTUnwrap(s.accountQuestions.first)
        var c = s.initialChoices
        c.targets[q.fileAccountId] = target
        c.newAccounts[q.fileAccountId] = ImportNewAccount(name: "Credit Union", type: .checking)
        return s.answering(c)
    }

    private func transactions(_ context: ModelContext) throws -> [TransactionRecord] {
        try context.fetch(FetchDescriptor<TransactionRecord>())
    }

    private func appDomain() -> NSDictionary {
        NSDictionary(dictionary: Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:])
    }

    // MARK: IMP-GR-1 — mapping, Which account?, day-first, paste and a wide sheet write nothing

    func testMappingAndWhichAccountWriteNothingUntilImport() throws {
        let context = try makeContext()
        let checking = AccountRecord(name: "My Credit Union", typeRaw: "checking", openingBalance: 1000, sortOrder: 5,
                                     createdAt: day(2025, 9, 1))
        context.insert(checking)
        try context.save()
        let before = try StoreSnapshot.take(context)
        let suiteBefore = suite.dictionaryRepresentation().keys.sorted()
        let domainBefore = appDomain()
        let existing = try ImportService.existing(context: context)

        // An unknown layout asks; a wide values sheet goes to the mapping screen; a pasted block too.
        let file = try picked("import-credit-union")
        guard case let .ask(_, candidates, _) = ImportService.prepare(file, existing: existing, now: now) else { return XCTFail("asks") }
        XCTAssertEqual(candidates, [])
        guard case let .mapping(_, wideTable, wideLayout) = ImportService.prepare(try picked("values-wide"), existing: existing, now: now)
        else { return XCTFail("a wide sheet maps") }
        let pasted = ImportService.PickedFile(fileName: ImportFlowModel.pastedFileName,
                                              data: Data("Date\tFidelity\n2025-01-31\t100\n2025-02-28\t110\n".utf8))
        guard case .mapping = ImportService.prepare(pasted, existing: existing, now: now) else { return XCTFail("pasted sheet maps") }
        // A layout without the date order an ambiguous file needs goes back to the mapping screen.
        let dayFirst = try picked("import-day-first")
        var dl = ImportLayout.suggest(for: try table(dayFirst), calendar: calendar, now: now)
        dl.purchases = .negative
        guard case .mapping = ImportService.prepare(dayFirst, kind: .layout(dl), existing: existing, now: now) else {
            return XCTFail("asks the day-first question")
        }
        dl.dateOrder = .dayFirst
        _ = try mappedSession(context, dayFirst, layout: dl)
        // Which account? answered every way, re-planned.
        let s = try mappedSession(context, file)
        for target in [ImportAccountTarget.new, .existing(checking.id), .skip] {
            let a = try answered(s, target)
            _ = a.planned(a.initialChoices)
        }
        // The wide sheet planned against the store (reads only).
        let values = WideSheet.values(wideTable, layout: wideLayout, calendar: calendar, now: now)
        let plan = try ValuesImportService.plan(for: values, context: context, calendar: calendar)
        _ = plan.changes(accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(), calendar: calendar, now: now)

        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(suite.dictionaryRepresentation().keys.sorted(), suiteBefore, "no remembered choice before an import")
        XCTAssertEqual(appDomain(), domainBefore)
    }

    // MARK: IMP-GR-2/-3 + IMP-34/-9: one save, then (only then) remembered

    func testMappedImportRemembersLayoutAndAccountOnlyAfterTheSave() throws {
        let context = try makeContext()
        let file = try picked("import-credit-union")
        let s = try mappedSession(context, file)
        let q = try XCTUnwrap(s.accountQuestions.first)
        XCTAssertNil(q.preselected, "nothing preselected by guess")
        XCTAssertEqual(s.initialPlan.transactions.count, 0, "unanswered: nothing goes anywhere")
        let a = try answered(s, .new)
        XCTAssertEqual(a.initialPlan.transactions.count, 5)
        XCTAssertEqual(a.initialPlan.pending.count, 1)

        // A failed save writes nothing — and remembers nothing.
        let before = try StoreSnapshot.take(context)
        struct Boom: Error {}
        XCTAssertThrowsError(try ImportService.apply(a, choices: a.initialChoices, context: context, now: now,
                                                     save: { _ in throw Boom() }))
        XCTAssertEqual(try StoreSnapshot.take(context), before)
        XCTAssertNil(suite.data(forKey: ImportService.layoutsKey))
        XCTAssertNil(suite.data(forKey: ImportService.accountMapKey))

        let result = try ImportService.apply(a, choices: a.initialChoices, context: context, now: now)
        XCTAssertEqual(result.inserted, 5)
        let created = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Credit Union" })
        XCTAssertEqual(created.openingBalance, Decimal(string: "1235.49"), "from the file's balance column (IMP-10a)")
        let store = try XCTUnwrap(ImportLayoutStore.read(suite.data(forKey: ImportService.layoutsKey)).value)
        XCTAssertEqual(store.layouts.map(\.signature), [ImportLayout.signature(of: try table(file))])
        XCTAssertEqual(store.layouts.first?.savedAt, try XCTUnwrap(ImportService.lastUndo()).importTime)
        let map = try XCTUnwrap(ImportAccountMap.read(suite.data(forKey: ImportService.accountMapKey)).value)
        XCTAssertEqual(map.entries, [q.sourceKey: created.id])
        // Only ids, layout ids and header names are kept — never rows (IMP-42).
        let stored = String(decoding: suite.data(forKey: ImportService.layoutsKey)! + suite.data(forKey: ImportService.accountMapKey)!,
                            as: UTF8.self)
        for text in ["STARBUCKS", "PAYROLL", "3612.40", "-4.50"] { XCTAssertFalse(stored.contains(text), text) }

        // Next time: no mapping, the account preselected (and said why), nothing added twice.
        let again = ImportService.prepare(file, existing: try ImportService.existing(context: context), now: now.addingTimeInterval(60),
                                          remembered: ImportService.rememberedChoices())
        guard case let .transactions(next) = again else { return XCTFail("\(again)") }
        XCTAssertEqual(next.layouts.first??.signature, store.layouts.first?.signature)
        XCTAssertEqual(next.accountQuestions.first?.preselected, created.id)
        XCTAssertEqual(next.accountQuestions.first?.preselection, .remembered)
        XCTAssertEqual(next.initialPlan.transactions.count, 0)
        XCTAssertEqual(next.initialPlan.alreadyThere.count, 5)
    }

    /// IMP-9: a remembered account that is archived (or gone) is asked again, never used.
    func testRememberedAccountArchivedOrGoneIsAskedAgain() throws {
        let context = try makeContext()
        let target = AccountRecord(name: "Checking", typeRaw: "checking", sortOrder: 5, createdAt: day(2025, 1, 1))
        context.insert(target)
        try context.save()
        let file = try picked("import-credit-union")
        let a = try answered(try mappedSession(context, file), .existing(target.id))
        try ImportService.apply(a, choices: a.initialChoices, context: context, now: now)
        XCTAssertEqual(try mappedSession(context, file, remembered: ImportService.rememberedChoices()).accountQuestions.first?.preselected,
                       target.id)
        target.isArchived = true
        try context.save()
        XCTAssertNil(try mappedSession(context, file, remembered: ImportService.rememberedChoices()).accountQuestions.first?.preselected)
        // Gone: an id no account has.
        let gone = ImportAccountMap(entries: [a.accountQuestions[0].sourceKey: UUID()])
        XCTAssertNil(try mappedSession(context, file, remembered: ImportService.Remembered(accountMap: gone)).accountQuestions.first?.preselected)
    }

    /// IMP-GR-7: an unreadable remembered value is ignored (never rewritten by reading or previewing);
    /// a damaged one is replaced at the next import; a newer build's is never rewritten.
    func testUnreadableRememberedChoicesAreIgnoredAndKept() throws {
        let context = try makeContext()
        let damaged = Data("not json".utf8)
        let newer = Data(#"{"entries":{"x":"00000000-0000-0000-0000-000000000001"},"future":true,"version":2}"#.utf8)
        suite.set(damaged, forKey: ImportService.layoutsKey)
        suite.set(newer, forKey: ImportService.accountMapKey)
        let file = try picked("import-credit-union")
        let remembered = ImportService.rememberedChoices()
        XCTAssertNil(remembered.layouts)
        XCTAssertNil(remembered.accountMap)
        guard case .ask = ImportService.prepare(file, existing: try ImportService.existing(context: context), now: now,
                                                remembered: remembered) else { return XCTFail("ignored: asks again") }
        let a = try answered(try mappedSession(context, file, remembered: remembered), .new)
        _ = a.planned(a.initialChoices)
        XCTAssertEqual(suite.data(forKey: ImportService.layoutsKey), damaged, "not rewritten by reading")
        XCTAssertEqual(suite.data(forKey: ImportService.accountMapKey), newer)
        try ImportService.apply(a, choices: a.initialChoices, context: context, now: now)
        XCTAssertNotNil(ImportLayoutStore.read(suite.data(forKey: ImportService.layoutsKey)).value, "damaged → replaced at the import")
        XCTAssertEqual(suite.data(forKey: ImportService.accountMapKey), newer, "a newer build's map is never rewritten")
        // Undo leaves the newer map alone too.
        _ = try ImportService.undo(context: context)
        XCTAssertEqual(suite.data(forKey: ImportService.accountMapKey), newer)
    }

    /// IMP-30 (e): Undo removes the remembered answer that points at the account it removed, nothing else.
    func testUndoPrunesRememberedAccount() throws {
        let context = try makeContext()
        let other = UUID()
        suite.set(ImportAccountMap(entries: ["layout-other": other]).encoded(), forKey: ImportService.accountMapKey)
        let file = try picked("import-credit-union")
        let a = try answered(try mappedSession(context, file, remembered: ImportService.rememberedChoices()), .new)
        try ImportService.apply(a, choices: a.initialChoices, context: context, now: now)
        XCTAssertEqual(ImportAccountMap.read(suite.data(forKey: ImportService.accountMapKey)).value?.entries.count, 2)
        let message = try ImportService.undo(context: context)
        XCTAssertTrue(message.hasPrefix("Removed 5 imported transactions"), message)
        XCTAssertEqual(ImportAccountMap.read(suite.data(forKey: ImportService.accountMapKey)).value?.entries, ["layout-other": other])
        XCTAssertNotNil(suite.data(forKey: ImportService.layoutsKey), "the layout stays remembered")
    }

    // MARK: IMP-46 — a wide sheet goes through the values preview's rules unchanged (GR-14)

    func testWideSheetGoesThroughTheValuesRules() throws {
        let context = try makeContext()
        let fidelity = AccountRecord(name: "Fidelity 401k", typeRaw: "investment", sortOrder: 5, createdAt: day(2024, 1, 1),
                                     investmentKindRaw: "retirement401k")
        let vanguard = AccountRecord(name: "Vanguard IRA", typeRaw: "investment", sortOrder: 6, createdAt: day(2024, 1, 1),
                                     investmentKindRaw: "ira")
        context.insert(fidelity)
        context.insert(vanguard)
        let mine = Valuation(accountId: fidelity.id, date: day(2025, 2, 28), value: 53000, note: "my note")
        let withHoldings = Valuation(accountId: vanguard.id, date: day(2025, 1, 31), value: 18000)
        context.insert(ValuationRecord(mine))
        context.insert(ValuationRecord(withHoldings))
        context.insert(HoldingRecord(Holding(valuationId: withHoldings.id, accountId: vanguard.id, symbol: "VTI", value: 18000)))
        try context.save()

        let file = try picked("values-wide")
        guard case let .mapping(_, t, layout) = ImportService.prepare(file, existing: try ImportService.existing(context: context), now: now)
        else { return XCTFail("maps") }
        XCTAssertEqual(layout.kind, .valuesByAccount)
        XCTAssertEqual(layout.skipped, ["Total"], "a total is off by default")
        let values = WideSheet.values(t, layout: layout, calendar: calendar, now: now)
        XCTAssertFalse(values.rows.contains { $0.accountName == "Total" })
        let plan = try ValuesImportService.plan(for: values, context: context, calendar: calendar)
        XCTAssertEqual(plan.differences.map(\.accountName), ["Fidelity 401k"], "differs: Keep yours by default")
        XCTAssertTrue(plan.skipped.contains { $0.reason.hasPrefix("Has holdings") }, "a value with holdings is never replaced")
        XCTAssertEqual(plan.newAccounts.map(\.name), ["Robinhood"])
        let changes = plan.changes(useFileFor: ValuesImportFlow.defaultUseFile(), accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
                                   calendar: calendar, now: now)
        XCTAssertEqual(changes.updates, [])
        var saves = 0
        let summary = try ValuesImportService.apply(changes, context: context, calendar: calendar, save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1, "one save")
        XCTAssertEqual(summary.accountsCreated, 1)
        let stored = try context.fetch(FetchDescriptor<ValuationRecord>())
        XCTAssertEqual(stored.first { $0.id == mine.id }?.value, 53000, "yours kept")
        XCTAssertEqual(stored.first { $0.id == mine.id }?.note, "my note")
        XCTAssertEqual(stored.first { $0.id == withHoldings.id }?.value, 18000)
        XCTAssertEqual(stored.count, 2 + summary.added)
        XCTAssertFalse(stored.contains { $0.value == 0 }, "an empty cell is never 0")
        let robinhood = try XCTUnwrap(try context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Robinhood" })
        XCTAssertEqual(robinhood.accountType, .investment)

        // Remembered after the import → next time straight to the values preview, same layout.
        ImportService.rememberLayouts([layout], at: now)
        let again = ImportService.prepare(file, existing: try ImportService.existing(context: context), now: now,
                                          remembered: ImportService.rememberedChoices())
        guard case let .wideValues(_, remembered, againValues) = again else { return XCTFail("\(again)") }
        XCTAssertEqual(remembered.skipped, ["Total"])
        XCTAssertGreaterThan(remembered.savedAt, 0)
        XCTAssertEqual(againValues.rows.count, values.rows.count)
    }

    // MARK: IMP-14 pending, IMP-11 balance check — information only

    func testPendingRowsAndBalanceCheckChangeNothing() throws {
        let context = try makeContext()
        let mine = AccountRecord(name: "My Credit Union", typeRaw: "checking", openingBalance: 1000, sortOrder: 5,
                                 createdAt: day(2025, 9, 1))
        context.insert(mine)
        try context.save()
        let a = try answered(try mappedSession(context, try picked("import-credit-union")), .existing(mine.id))
        let plan = a.initialPlan
        XCTAssertEqual(plan.pending.map(\.description), ["CORNER CAFE"])
        let check = try XCTUnwrap(plan.balanceChecks.first)
        XCTAssertEqual(check.fileBalance, Decimal(string: "3612.40"))
        XCTAssertEqual(plan.openingBalanceChanges, [])
        try ImportService.apply(a, choices: a.initialChoices, context: context, now: now)
        XCTAssertEqual(mine.openingBalance, 1000, "the check changes nothing")
        XCTAssertEqual(try transactions(context).count, 5)
        XCTAssertFalse(try transactions(context).contains { $0.merchant == "CORNER CAFE" }, "pending: not added")
    }

    // MARK: IMP-35 — pasted rows are a file named "Pasted rows"

    func testPastedRowsReadLikeAFile() throws {
        let context = try makeContext()
        let csv = try fixture("import-credit-union")
        let tsv = csv.split(separator: "\r\n").map { line in
            var fields: [String] = []
            var current = "", quoted = false
            for ch in line {
                if ch == "\"" { quoted.toggle(); continue }
                if ch == ",", !quoted { fields.append(current); current = ""; continue }
                current.append(ch)
            }
            fields.append(current)
            return fields.joined(separator: "\t")
        }.joined(separator: "\n")
        let pasted = ImportService.PickedFile(fileName: ImportFlowModel.pastedFileName, data: Data(tsv.utf8))
        guard case .ask(_, [], _) = ImportService.prepare(pasted, existing: try ImportService.existing(context: context), now: now) else {
            return XCTFail("an unknown layout asks, as a file does")
        }
        var layout = ImportLayout.suggest(for: try table(pasted), calendar: calendar, now: now)
        layout.purchases = .negative
        let fromPaste = try answered(try mappedSession(context, pasted, layout: layout), .new).initialPlan
        let fromFile = try answered(try mappedSession(context, try picked("import-credit-union")), .new).initialPlan
        XCTAssertEqual(fromPaste.transactions.map(\.amount), fromFile.transactions.map(\.amount))
        XCTAssertEqual(fromPaste.transactions.map(\.merchant), fromFile.transactions.map(\.merchant))
        XCTAssertEqual(fromPaste.transactions.map(\.date), fromFile.transactions.map(\.date))
        XCTAssertNotEqual(ImportLayout.signature(of: try table(pasted)), ImportLayout.signature(of: try table(try picked("import-credit-union"))),
                          "tab-separated is its own layout")
    }

    // MARK: I2 review — a remembered layout of only generic columns asks the sign again

    /// Date, Description, Amount could be any bank's: next time the sign is asked again with that
    /// file's own rows — unless the file's last 4 match the remembered source.
    func testGenericRememberedLayoutAsksTheSignAgain() throws {
        let context = try makeContext()
        let text = "Date,Description,Amount\n2025-09-02,Coffee,-4.50\n2025-09-03,Refund,12.00\n"
        func file(_ name: String) -> ImportService.PickedFile { ImportService.PickedFile(fileName: name, data: Data(text.utf8)) }
        for name in ["statement.csv", "Card1234_statement.csv"] {
            var l = ImportLayout.suggest(for: try table(file(name)), calendar: calendar, now: now)
            l.purchases = .negative
            let a = try answered(try mappedSession(context, file(name), layout: l, remembered: ImportService.rememberedChoices()), .new)
            try ImportService.apply(a, choices: a.initialChoices, context: context, now: now.addingTimeInterval(name.count == 13 ? 0 : 10))
        }
        let existing = try ImportService.existing(context: context)
        // No last 4: the remembered layout opens the mapping with the sign to choose again.
        let generic = ImportService.prepare(file("other-bank.csv"), existing: existing, now: now, remembered: ImportService.rememberedChoices())
        guard case let .mapping(_, _, layout) = generic else { return XCTFail("\(generic)") }
        XCTAssertNil(layout.purchases, "the sign is asked again")
        XCTAssertGreaterThan(layout.savedAt, 0)
        // The same last 4 as a remembered source: read as before, the account preselected.
        let same = ImportService.prepare(file("Card1234_october.csv"), existing: existing, now: now, remembered: ImportService.rememberedChoices())
        guard case let .transactions(s) = same else { return XCTFail("\(same)") }
        XCTAssertEqual(s.layouts.first??.purchases, .negative)
        XCTAssertEqual(s.accountQuestions.first?.preselection, .remembered)
        // Another last 4: asked again.
        guard case .mapping = ImportService.prepare(file("Card9876_october.csv"), existing: existing, now: now,
                                                    remembered: ImportService.rememberedChoices()) else { return XCTFail("asks") }
    }
}
