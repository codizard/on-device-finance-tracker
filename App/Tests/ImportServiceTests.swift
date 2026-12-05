import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Import I1a data safety (docs/requirements/IMPORT.md §8, IMP-GR-1…17 that apply to I1a), through
/// the real service the preview calls. Each test is required by name in `scripts/verify.sh`.
@MainActor
final class ImportServiceTests: XCTestCase {
    private var container: ModelContainer?
    private var suite: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        super.setUp()
        suiteName = "ImportServiceTests-\(UUID().uuidString)"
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
    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }
    private var now: Date { day(2026, 10, 16) }

    private func fixture(_ name: String) throws -> String {
        let path = try XCTUnwrap(Bundle(for: Self.self).path(forResource: name, ofType: "csv"), "missing \(name).csv")
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        return container.mainContext
    }

    private struct Store {
        var context: ModelContext
        var checking: AccountRecord
        var brokerage: AccountRecord
        var coffee: TransactionRecord
        var rule: RecurringRuleRecord
    }

    /// A store with every record type: the user's checking (opening balance typed "today", Oct 1)
    /// with one purchase, a brokerage with a value and a holding, a rule, a budget, settings.
    private func richStore() throws -> Store {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let checking = AccountRecord(name: "Chase College Checking", typeRaw: "checking", openingBalance: 1000,
                                     sortOrder: 5, createdAt: day(2025, 10, 1))
        let brokerage = AccountRecord(name: "Brokerage", typeRaw: "investment", sortOrder: 6, createdAt: day(2025, 1, 1),
                                      investmentKindRaw: "brokerage")
        context.insert(checking)
        context.insert(brokerage)
        let coffee = TransactionRecord(date: day(2025, 10, 3), amount: dec("4.50"), typeRaw: "expense", merchant: "Coffee",
                                       accountId: checking.id, createdAt: day(2025, 10, 3, 8), updatedAt: day(2025, 10, 3, 8))
        context.insert(coffee)
        let valuation = Valuation(accountId: brokerage.id, date: day(2025, 9, 30), value: 5000)
        context.insert(ValuationRecord(valuation))
        context.insert(HoldingRecord(Holding(valuationId: valuation.id, accountId: brokerage.id, symbol: "VTI", value: 5000)))
        let rule = try RecurringRuleRecord(RecurringRule(name: "Rent", amount: 1500, type: .expense, accountId: checking.id,
                                                         frequency: .monthly, startDate: day(2025, 10, 1), mode: .remind))
        context.insert(rule)
        let food = try XCTUnwrap(context.fetch(FetchDescriptor<CategoryRecord>()).first { $0.name == "Food" })
        context.insert(BudgetRecord(categoryId: food.id, monthlyLimit: 400))
        AppSettingsRecord.fetchOrCreate(in: context).partnerName = "Priya"
        try context.save()
        return Store(context: context, checking: checking, brokerage: brokerage, coffee: coffee, rule: rule)
    }

    private func session(_ text: String, _ context: ModelContext, fileName: String = "transactions.csv") throws -> ImportService.Session {
        let prepared = ImportService.prepare(ImportService.PickedFile(fileName: fileName, data: Data(text.utf8)),
                                             existing: try ImportService.existing(context: context), now: now)
        guard case let .transactions(s) = prepared else { XCTFail("\(prepared)"); throw ImportService.Failure.nothingToImport }
        return s
    }

    @discardableResult
    private func importMint(_ store: Store, choices: ((inout ImportChoices, [ImportFileAccount]) -> Void)? = nil,
                            at time: Date? = nil) throws -> (ImportService.Session, ImportService.ApplyResult) {
        let s = try session(try fixture("import-mint"), store.context)
        var c = s.initialChoices
        choices?(&c, s.fileAccounts)
        return (s, try ImportService.apply(s, choices: c, context: store.context, now: time ?? now))
    }

    /// The Mint fixture's categories CREATED (as before I1b's mapping to the seeded ones), so the undo
    /// tests see categories the import created.
    private func createMintCategories(_ c: inout ImportChoices, _ accounts: [ImportFileAccount]) {
        for name in ["Coffee Shops", "Paycheck", "Gas & Fuel", "Home"] { c.categoryTargets[CategoryMapper.key(name)] = .create }
    }

    private func transactions(_ context: ModelContext) throws -> [TransactionRecord] {
        try context.fetch(FetchDescriptor<TransactionRecord>())
    }

    // MARK: IMP-GR-1 Preview writes nothing

    /// Reading, detecting, planning, every choice (skip, new, add anyway, the other side of a transfer,
    /// Keep today's balance off) and Cancel leave every record identical and write no UserDefaults key.
    func testImportPreviewWritesNothing() throws {
        let store = try richStore()
        let before = try StoreSnapshot.take(store.context)
        let suiteBefore = suite.dictionaryRepresentation().keys.sorted()
        let appDomain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        let s = try session(try fixture("import-mint"), store.context)
        let category = try XCTUnwrap(s.initialPlan.fileCategories.first)
        for choice in 0..<8 {
            var c = s.initialChoices
            switch choice {
            case 0: c.targets[s.fileAccounts[0].id] = .skip
            case 1: c.targets[s.fileAccounts[1].id] = .new
            case 2: c.addAnyway = Set(s.initialPlan.lookAlikes.map(\.line))
            case 3: c.unpairedAccounts["venmo"] = store.checking.id
            case 4: c.categoryTargets[category.id] = .create
            case 5: c.categoryTargets[category.id] = ImportCategoryTarget.none
            case 6: c.categoryTargets[category.id] = .existing(store.coffee.categoryId ?? UUID())
            default: c.keepTodaysBalance[store.checking.id] = false
            }
            _ = s.planned(c)
        }
        // I1b: several files with a balances file (IMP-45, IMP-38) — planned, never written.
        let several = ImportService.prepare(try ["import-monarch", "import-monarch-part2", "import-monarch-balances"].map(picked),
                                            kinds: [], existing: try ImportService.existing(context: store.context), now: now)
        guard case let .transactions(multi) = several else { return XCTFail("\(several)") }
        _ = multi.planned(multi.initialChoices)
        XCTAssertEqual(try StoreSnapshot.take(store.context), before)
        XCTAssertFalse(store.context.hasChanges)
        XCTAssertEqual(suite.dictionaryRepresentation().keys.sorted(), suiteBefore)
        let appDomainAfter = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        XCTAssertEqual(NSDictionary(dictionary: appDomainAfter), NSDictionary(dictionary: appDomain))
    }

    // MARK: IMP-GR-2 Import scope

    /// Exactly the plan's accounts, categories and transactions are inserted; the only change to an
    /// existing record is the kept opening balance; nothing is deleted.
    func testImportChangesOnlyThePlansRecords() throws {
        let store = try richStore()
        let before = try StoreSnapshot.take(store.context)
        let (s, result) = try importMint(store)
        let plan = s.plan(s.initialChoices)
        XCTAssertEqual(result.inserted, 8)
        let after = try StoreSnapshot.take(ModelContext(store.context.container))
        let created = try transactions(store.context).filter { before["transactions"]?[$0.id.uuidString] == nil }
        let added: [String: Int] = ["accounts": plan.newAccounts.count, "categories": plan.newCategories.count,
                                    "transactions": plan.transactions.count]
        for (entity, rows) in before {
            let now = after[entity] ?? [:]
            XCTAssertEqual(Set(rows.keys).subtracting(now.keys), [], "\(entity): nothing removed")
            XCTAssertEqual(now.count - rows.count, added[entity] ?? 0, entity)
            for (id, fields) in rows {
                let diff = Set(fields.keys.filter { fields[$0] != now[id]?[$0] })
                let expected: Set<String> = entity == "accounts" && id == store.checking.id.uuidString ? ["openingBalance"] : []
                XCTAssertEqual(diff, expected, "\(entity) \(id)")
            }
        }
        XCTAssertEqual(store.checking.openingBalance, -1450, "1000 − (3200 − 500 − 250): today's balance kept")
        XCTAssertEqual(created.count, 8)
        XCTAssertTrue(created.allSatisfy { !$0.isSample && $0.recurringRuleId == nil })
    }

    // MARK: IMP-GR-3 One save, all or nothing

    func testImportFailedSaveWritesNothing() throws {
        let store = try richStore()
        try importMint(store)                                      // an earlier import: its undo must survive a failed one
        let undoBefore = suite.data(forKey: ImportService.undoKey)
        XCTAssertNotNil(undoBefore)
        let before = try StoreSnapshot.take(store.context)
        let text = try fixture("import-monarch")
        let s = try session(text, store.context, fileName: "monarch.csv")
        struct Boom: Error {}
        XCTAssertThrowsError(try ImportService.apply(s, choices: s.initialChoices, context: store.context, now: now,
                                                     save: { _ in throw Boom() }))
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(store.context.container)), before)
        XCTAssertEqual(try StoreSnapshot.take(store.context), before, "rolled back")
        XCTAssertEqual(suite.data(forKey: ImportService.undoKey), undoBefore, "the previous undo record unchanged")
    }

    func testImportIsExactlyOneSave() throws {
        let store = try richStore()
        let s = try session(try fixture("import-mint"), store.context)
        var saves = 0
        try ImportService.apply(s, choices: s.initialChoices, context: store.context, now: now, save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
    }

    // MARK: IMP-GR-4 Never twice

    func testSameFileTwiceAddsNothing() throws {
        let store = try richStore()
        try importMint(store)
        let count = try transactions(store.context).count
        let again = try session(try fixture("import-mint"), store.context)
        XCTAssertEqual(again.initialPlan.transactions.count, 0)
        XCTAssertEqual(again.initialPlan.alreadyThere.count, 8)
        XCTAssertThrowsError(try ImportService.apply(again, choices: again.initialChoices, context: store.context, now: now))
        XCTAssertEqual(try transactions(store.context).count, count, "+0 records")
        // An overlapping file adds only its new row.
        let header = try fixture("import-mint").components(separatedBy: "\r\n")[0]
        let overlap = header + "\n\"9/15/2025\",\"Costco\",\"COSTCO WHSE #0123\",\"80.00\",\"debit\",\"Groceries\",\"Chase Sapphire\",\"\",\"\"\n"
            + "\"9/25/2025\",\"Netflix\",\"NETFLIX.COM\",\"15.49\",\"debit\",\"Entertainment\",\"Chase Sapphire\",\"\",\"\"\n"
        let o = try session(overlap, store.context)
        try ImportService.apply(o, choices: o.initialChoices, context: store.context, now: now.addingTimeInterval(60))
        XCTAssertEqual(try transactions(store.context).count, count + 1)
    }

    // MARK: IMP-GR-5 Undo removes exactly the import

    /// An edited and a marked-reviewed imported row are kept (and keep their account); a user row on a
    /// created account keeps it; a rule on a created category keeps it; a hand entry and a recurring
    /// auto-create in the same second are untouched; the kept opening balance goes back; one save.
    func testUndoRemovesExactlyTheImport() throws {
        let store = try richStore()
        let importTime = now
        let (_, result) = try importMint(store, choices: createMintCategories, at: importTime)
        XCTAssertTrue(result.undoAvailable)
        let ctx = store.context
        let imported = try transactions(ctx).filter { $0.createdAt.timeIntervalSince(importTime) < 1 && $0.createdAt >= importTime }
        XCTAssertEqual(imported.count, 8)
        let accounts = try ctx.fetch(FetchDescriptor<AccountRecord>())
        let sapphire = try XCTUnwrap(accounts.first { $0.name == "Chase Sapphire" })
        let savings = try XCTUnwrap(accounts.first { $0.name == "Ally Savings" })
        let categories = try ctx.fetch(FetchDescriptor<CategoryRecord>())
        let gas = try XCTUnwrap(categories.first { $0.name == "Gas & Fuel" })
        let home = try XCTUnwrap(categories.first { $0.name == "Home" })

        // The user's changes after the import.
        let shell = try XCTUnwrap(imported.first { $0.merchant == "Shell" })
        TransactionEditing.saveForm(shell, .init(amount: dec("45.12"), type: .expense, categoryId: shell.categoryId,
                                                 merchant: "Shell gas", accountId: shell.accountId, toAccountId: nil,
                                                 date: shell.date, notes: "", tags: [], receipt: nil),
                                    now: importTime.addingTimeInterval(120))
        let costco = try XCTUnwrap(imported.first { $0.merchant == "Costco" && $0.amount == 80 })
        TransactionEditing.markReviewed([costco], now: importTime.addingTimeInterval(130))
        let typed = TransactionRecord(date: day(2025, 10, 10), amount: 12, typeRaw: "expense", merchant: "Typed on savings",
                                      accountId: savings.id, createdAt: importTime.addingTimeInterval(0.4),
                                      updatedAt: importTime.addingTimeInterval(0.4))
        let auto = TransactionRecord(date: day(2025, 10, 11), amount: 1500, typeRaw: "expense", merchant: "Rent",
                                     accountId: store.checking.id, recurringRuleId: store.rule.id, needsReview: true,
                                     createdAt: importTime.addingTimeInterval(0.2), updatedAt: importTime.addingTimeInterval(0.2))
        ctx.insert(typed)
        ctx.insert(auto)
        ctx.insert(try RecurringRuleRecord(RecurringRule(name: "Gym", amount: 40, type: .expense, categoryId: home.id,
                                                         accountId: store.checking.id, frequency: .monthly,
                                                         startDate: day(2025, 11, 1), mode: .remind)))
        try ctx.save()
        let keptIds = Set([shell.id, costco.id, typed.id, auto.id, store.coffee.id])

        var saves = 0
        let message = try ImportService.undo(context: ctx, save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(message, "Removed 6 imported transactions. Kept 2 you changed or marked reviewed after importing. "
                       + "Kept the account Chase Sapphire: something else uses it or it changed. "
                       + "Kept the account Ally Savings: something else uses it or it changed. "
                       + "Kept the category Gas & Fuel: something else uses it or it changed. "
                       + "Kept the category Home: something else uses it or it changed.")
        let left = try transactions(ModelContext(ctx.container))
        XCTAssertEqual(Set(left.map(\.id)), keptIds, "exactly the unchanged imported rows are gone")
        let accountsLeft = try ModelContext(ctx.container).fetch(FetchDescriptor<AccountRecord>())
        XCTAssertTrue(accountsLeft.contains { $0.id == sapphire.id }, "kept: the edited and reviewed rows use it")
        XCTAssertTrue(accountsLeft.contains { $0.id == savings.id }, "kept: the user's row uses it")
        let categoriesLeft = Set(try ModelContext(ctx.container).fetch(FetchDescriptor<CategoryRecord>()).map(\.name))
        XCTAssertTrue(categoriesLeft.isSuperset(of: ["Gas & Fuel", "Home"]), "used by a kept row / a rule")
        XCTAssertFalse(categoriesLeft.contains("Paycheck"), "unused created category removed")
        XCTAssertFalse(categoriesLeft.contains("Coffee Shops"))
        XCTAssertTrue(categoriesLeft.contains(gas.name))
        XCTAssertEqual(accountsLeft.first { $0.id == store.checking.id }?.openingBalance, 1000, "Keep today's balance undone")
        XCTAssertNil(ImportService.lastUndo(), "offered once")
    }

    /// (c) A renamed created account is kept; (d) an opening balance changed after the import is kept.
    func testUndoKeepsRenamedAccountAndChangedOpeningBalance() throws {
        let store = try richStore()
        try importMint(store)
        let ctx = store.context
        let savings = try XCTUnwrap(ctx.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Ally Savings" })
        savings.name = "My Savings"
        store.checking.openingBalance = 900
        try ctx.save()
        let message = try ImportService.undo(context: ctx)
        let accounts = try ModelContext(ctx.container).fetch(FetchDescriptor<AccountRecord>())
        XCTAssertTrue(accounts.contains { $0.id == savings.id && $0.name == "My Savings" })
        XCTAssertFalse(accounts.contains { $0.name == "Chase Sapphire" }, "the unchanged created account goes")
        XCTAssertEqual(accounts.first { $0.id == store.checking.id }?.openingBalance, 900)
        XCTAssertTrue(message.contains("Kept Chase College Checking's starting balance: you changed it after importing."), message)
        XCTAssertTrue(message.contains("Kept the account My Savings"), message)
    }

    /// A3 (Guardrails review, ACC-19): an account the import created whose bank name the user typed
    /// afterwards is CHANGED — Undo keeps it (and says so); the untouched created accounts still go.
    /// Negative control (GUARDRAILS.md GR-18): `importSnapshot` without `institution` → this fails.
    func testUndoKeepsACreatedAccountWhoseBankNameWasSet() throws {
        let store = try richStore()
        try importMint(store)
        let ctx = store.context
        let card = try XCTUnwrap(ctx.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Chase Sapphire" })
        let createdIds = try XCTUnwrap(ImportService.lastUndo()).createdAccounts.map(\.id)
        XCTAssertTrue(createdIds.contains(card.id))
        XCTAssertTrue(try XCTUnwrap(ImportService.lastUndo()).createdAccounts.allSatisfy { $0.institution.isEmpty })
        try AccountEditing.update(card, with: AccountEditing.Form(name: card.name, type: card.accountType,
                                                                  openingBalance: card.openingBalance, isArchived: false,
                                                                  owner: card.owner, pickedKind: nil, currentValue: nil,
                                                                  valueDay: now, institution: "Chase", typeChanged: false),
                                  context: ctx)
        let message = try ImportService.undo(context: ctx)
        let accounts = try ModelContext(ctx.container).fetch(FetchDescriptor<AccountRecord>())
        XCTAssertTrue(accounts.contains { $0.id == card.id && $0.institution == "Chase" }, "kept: its bank name was set")
        XCTAssertFalse(accounts.contains { $0.name == "Ally Savings" }, "control: an untouched created account goes")
        XCTAssertTrue(message.contains("Kept the account Chase Sapphire"), message)
    }

    /// ACC-38 (N8) through the preview's own path: with a loan account in the store, a "MORTGAGE PMT"
    /// transfer row from checking is never paired with the loan's row and starts as Leave out with the
    /// D-2 line; the plan writes no transfer to or from the loan.
    func testLoanPaymentGroupIsLeftOutByDefault() throws {
        let store = try richStore()
        let loan = AccountRecord(name: "Rocket Mortgage", typeRaw: "loan", sortOrder: 9, investmentKindRaw: "mortgage")
        store.context.insert(loan)
        try store.context.save()
        let text = """
        "Date","Description","Original Description","Amount","Transaction Type","Category","Account Name","Labels","Notes"
        "10/01/2025","MORTGAGE PMT","ROCKET MORTGAGE","2,150.00","debit","Transfer","Chase College Checking","",""
        "10/01/2025","Payment received","PAYMENT","2,150.00","credit","Transfer","Rocket Mortgage","",""
        "10/02/2025","Costco","COSTCO","50.00","debit","Groceries","Chase College Checking","",""
        """
        let before = try StoreSnapshot.take(store.context)
        let s = try session(text, store.context)
        let plan = s.initialPlan
        XCTAssertEqual(plan.unpairedGroups.count, 2)
        XCTAssertTrue(plan.unpairedGroups.allSatisfy { $0.otherAccountId == nil && $0.aboutALoanOrProperty })
        XCTAssertFalse(plan.transactions.contains { $0.accountId == loan.id || $0.toAccountId == loan.id })
        XCTAssertEqual(try StoreSnapshot.take(store.context), before, "the preview writes nothing")
        _ = try ImportService.apply(s, choices: s.initialChoices, context: store.context, now: now)
        XCTAssertFalse(try transactions(ModelContext(store.context.container))
            .contains { $0.accountId == loan.id || $0.toAccountId == loan.id }, "nothing into or out of the loan")
    }

    /// (a) Refuse and write nothing when the import's rows can't be told apart; skipping the field
    /// check would delete a row from a rule (negative control in GUARDRAILS.md).
    func testUndoRefusesWhenRowsCantBeToldApart() throws {
        let store = try richStore()
        try importMint(store, at: now)
        let ctx = store.context
        let record = try XCTUnwrap(ImportService.lastUndo())
        // A row from a rule with the import's exact time on one of its accounts.
        ctx.insert(TransactionRecord(date: day(2025, 10, 11), amount: 1500, typeRaw: "expense", merchant: "Rent",
                                     accountId: store.checking.id, recurringRuleId: store.rule.id,
                                     createdAt: record.importDate, updatedAt: record.importDate))
        try ctx.save()
        let before = try StoreSnapshot.take(ctx)
        XCTAssertThrowsError(try ImportService.undo(context: ctx)) {
            XCTAssertEqual($0 as? ImportService.Failure, .undoRefused)
            XCTAssertEqual($0.localizedDescription, ImportUndoPlan.refusedMessage)
        }
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(ctx.container)), before, "nothing removed")
        XCTAssertNil(ImportService.lastUndo(), "not offered again")

        // Same count, but one of the import's rows fails the field check (updatedAt before createdAt).
        let other = try richStore()
        try importMint(other, at: now)
        let time = try XCTUnwrap(ImportService.lastUndo()).importDate
        let row = try XCTUnwrap(transactions(other.context).first { $0.createdAt == time })
        row.apply(now: time.addingTimeInterval(-1)) { _ in }
        try other.context.save()
        let otherBefore = try StoreSnapshot.take(other.context)
        XCTAssertThrowsError(try ImportService.undo(context: other.context)) {
            XCTAssertEqual($0 as? ImportService.Failure, .undoRefused)
        }
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(other.context.container)), otherBefore, "nothing removed")
    }

    func testUndoFailedSaveWritesNothing() throws {
        let store = try richStore()
        try importMint(store)
        let before = try StoreSnapshot.take(store.context)
        let record = suite.data(forKey: ImportService.undoKey)
        struct Boom: Error {}
        XCTAssertThrowsError(try ImportService.undo(context: store.context, save: { _ in throw Boom() }))
        XCTAssertEqual(try StoreSnapshot.take(store.context), before)
        XCTAssertEqual(suite.data(forKey: ImportService.undoKey), record, "still offered")
    }

    // MARK: IMP-GR-6 Only explicit changes

    func testKeepTodaysBalanceOffIsByteIdentical() throws {
        let store = try richStore()
        let before = try StoreSnapshot.take(store.context)["accounts"]?[store.checking.id.uuidString]
        try importMint(store) { c, _ in c.keepTodaysBalance[store.checking.id] = false }
        let after = try StoreSnapshot.take(ModelContext(store.context.container))["accounts"]?[store.checking.id.uuidString]
        XCTAssertEqual(after, before, "every field, the opening balance too")
        XCTAssertEqual(ImportService.lastUndo()?.openingBalances, [])
        // On: exactly the set value, and the undo record keeps both values.
        let other = try richStore()
        try importMint(other)
        XCTAssertEqual(other.checking.openingBalance, -1450)
        XCTAssertEqual(ImportService.lastUndo()?.openingBalances.map { [$0.previous, $0.set] }, [["1000", "-1450"]])
    }

    /// ACC-17 / ACC-GR-13 (N9): Keep today's balance is neither offered nor applied for an account
    /// with a balance update ("anchored") — the update already says what the balance is, and moving the
    /// opening balance would only rewrite the past. Through the real service: the update dated after
    /// the file's rows → not offered, the account byte-identical (opening balance too), today's balance
    /// unchanged, the undo record has no opening balance; dated before every row (lead decision, the
    /// safest reading of N9: ANY balance update anchors) → also not offered. Control: no update → on,
    /// as today.
    func testKeepTodaysBalanceNeverAppliesToAnAnchoredAccount() throws {
        for (label, updateDay) in [("after the rows", day(2025, 10, 2)), ("before every row", day(2025, 9, 1))] {
            let store = try richStore()
            try ValuationService.record([.init(accountId: store.checking.id, value: 777)], day: updateDay,
                                        context: store.context, calendar: calendar, now: now)
            let before = try StoreSnapshot.take(store.context)["accounts"]?[store.checking.id.uuidString]
            let balanceBefore = Balances.balance(of: store.checking.toDomain(),
                                                 transactions: try transactions(store.context).toDomain(),
                                                 valuations: try store.context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
                                                 calendar: calendar)
            let (s, _) = try importMint(store) { c, _ in c.keepTodaysBalance[store.checking.id] = true }
            XCTAssertFalse(s.initialPlan.balanceLines.contains { $0.accountId == store.checking.id }, "\(label): not offered")
            XCTAssertEqual(s.initialPlan.anchoredLines.map(\.accountId), [store.checking.id], label)
            XCTAssertFalse(s.initialPlan.openingBalanceChanges.contains { $0.accountId == store.checking.id }, label)
            let after = try StoreSnapshot.take(ModelContext(store.context.container))["accounts"]?[store.checking.id.uuidString]
            XCTAssertEqual(after, before, "\(label): every field, the opening balance too")
            XCTAssertEqual(ImportService.lastUndo()?.openingBalances, [], label)
            let balanceAfter = Balances.balance(of: store.checking.toDomain(),
                                                transactions: try transactions(store.context).toDomain(),
                                                valuations: try store.context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
                                                calendar: calendar)
            if label == "after the rows" {
                XCTAssertEqual(balanceAfter, balanceBefore, "rows before the update don't change today's balance")
                XCTAssertEqual(s.initialPlan.anchoredLines.first?.rowsAfter, 0)
            }
        }
        // Control: the same import without a balance update keeps today's balance by default.
        let control = try richStore()
        let (s, _) = try importMint(control)
        XCTAssertTrue(s.initialPlan.balanceLines.contains { $0.accountId == control.checking.id })
        XCTAssertEqual(control.checking.openingBalance, -1450)
    }

    // MARK: IMP-GR-10 Sample scope

    func testSampleRowsAreNeverMatchedAndClearKeepsImports() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: now)
        let cash = try XCTUnwrap(context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Cash" })
        // A sample row identical to a file row.
        context.insert(TransactionRecord(date: day(2025, 10, 4), amount: dec("4.50"), typeRaw: "expense",
                                         merchant: "BLUE BOTTLE COFFEE #12", accountId: cash.id, isSample: true))
        try context.save()
        let s = try session(try fixture("import-monarch-cash"), context)
        XCTAssertEqual(s.initialPlan.alreadyThere, [], "a sample row is never a duplicate")
        XCTAssertEqual(s.initialPlan.lookAlikes, [])
        try ImportService.apply(s, choices: s.initialChoices, context: context, now: now)
        let imported = try transactions(context).filter { !$0.isSample && ($0.merchant == "BLUE BOTTLE COFFEE #12" || $0.merchant == "Whole Foods") }
        XCTAssertEqual(imported.count, 2)
        XCTAssertNotNil(ImportService.lastUndo())
        try SampleDataService.clear(context: context)
        XCTAssertNil(ImportService.lastUndo(), "Clear sample data clears the undo")
        let left = try transactions(ModelContext(context.container))
        XCTAssertEqual(Set(left.filter { imported.map(\.id).contains($0.id) }.map(\.id)), Set(imported.map(\.id)),
                       "Clear sample data keeps imported rows")
        XCTAssertTrue(left.allSatisfy { !$0.isSample })
    }

    // MARK: IMP-GR-11 Exact amounts

    func testImportedAmountsExactThroughOnDiskStore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString).store")
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let text = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-01,A,,Wallet,,,-0.10,
        2025-09-02,B,,Wallet,,,-0.20,
        2025-09-03,C,,Wallet,,,"-1,234.56",
        2025-09-04,D,,Wallet,,,999999999.99,
        """
        do {
            let container = try PersistenceController.openUncheckedForTests(storeURL: url)
            let ctx = ModelContext(container)
            let s = try session(text, ctx)
            var c = s.initialChoices
            c.newAccounts[s.fileAccounts[0].id]?.balanceToday = dec("0.30")
            try ImportService.apply(s, choices: c, context: ctx, now: now)
        }
        let ctx = ModelContext(try PersistenceController.openUncheckedForTests(storeURL: url))
        let amounts = try ctx.fetch(FetchDescriptor<TransactionRecord>()).map { Valuation.normalize($0.amount) }
        XCTAssertEqual(Set(amounts), Set(["0.1", "0.2", "1234.56", "999999999.99"].map(dec)))
        let wallet = try XCTUnwrap(ctx.fetch(FetchDescriptor<AccountRecord>()).first)
        XCTAssertEqual(Valuation.normalize(wallet.openingBalance), dec("-999998764.83"), "0.30 − (−0.10 −0.20 −1234.56 +999999999.99)")
    }

    // MARK: IMP-GR-12 Stale preview

    func testStalePreviewIsRefused() throws {
        let store = try richStore()
        let s = try session(try fixture("import-mint"), store.context)
        // The Log Expense shortcut writes while the preview is open.
        _ = QuickExpenseLogger.log(amount: 3, merchant: "Shortcut", in: store.context)
        let before = try StoreSnapshot.take(store.context)
        XCTAssertThrowsError(try ImportService.apply(s, choices: s.initialChoices, context: store.context, now: now)) {
            XCTAssertEqual($0 as? ImportService.Failure, .stale)
            XCTAssertEqual($0.localizedDescription, "Your data changed while the preview was open. Open the file again.")
        }
        XCTAssertEqual(try StoreSnapshot.take(store.context), before)
        XCTAssertNil(ImportService.lastUndo())
    }

    // MARK: IMP-GR-16 importUndo lifecycle

    func testUndoRecordLifecycle() throws {
        // A record-write failure after a good save → no undo offered.
        var store = try richStore()
        struct Boom: Error {}
        let s1 = try session(try fixture("import-mint"), store.context)
        let r1 = try ImportService.apply(s1, choices: s1.initialChoices, context: store.context, now: now, writeUndo: { _ in throw Boom() })
        XCTAssertFalse(r1.undoAvailable)
        XCTAssertNil(ImportService.lastUndo())

        // Killed after the save, before the record (simulated: the write never happens) → none offered.
        store = try richStore()
        try importMint(store)                                        // an older record exists…
        let s2 = try session(try fixture("import-monarch"), store.context)
        try ImportService.apply(s2, choices: s2.initialChoices, context: store.context, now: now.addingTimeInterval(5),
                                writeUndo: { _ in })
        XCTAssertNil(ImportService.lastUndo(), "…and was cleared before the save: never a stale one")

        // Restore / erase / Clear sample data with an undo present → none offered, nothing removed by undo.
        store = try richStore()
        try importMint(store)
        let backup = try BackupService.makeDocument(context: store.context, now: now)   // taken AFTER the import
        XCTAssertNotNil(ImportService.lastUndo())
        let receipts = FileManager.default.temporaryDirectory.appendingPathComponent("import-receipts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
        try BackupService.restore(BackupService.BackupPackage(document: backup, receipts: [:], missingReceipts: []),
                                  context: store.context, receiptsDirectory: receipts)
        XCTAssertNil(ImportService.lastUndo(), "restore clears it first")
        let restoredCount = try transactions(store.context).count
        XCTAssertThrowsError(try ImportService.undo(context: store.context))
        XCTAssertEqual(try transactions(store.context).count, restoredCount, "undo after the restore removes nothing")

        store = try richStore()
        try importMint(store)
        try BackupService.eraseAllData(context: store.context)
        XCTAssertNil(ImportService.lastUndo(), "erase clears it")
    }

    // MARK: IMP-GR-17 Look-alikes never touch saved rows

    func testLookAlikesNeverTouchSavedRows() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let cash = try XCTUnwrap(context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Cash" })
        let typed = TransactionRecord(date: day(2025, 10, 3), amount: dec("4.50"), typeRaw: "expense", merchant: "Blue Bottle",
                                      accountId: cash.id, createdAt: day(2025, 10, 3, 9), updatedAt: day(2025, 10, 3, 9))
        context.insert(typed)
        try context.save()
        let savedBefore = try StoreSnapshot.take(context)["transactions"]?[typed.id.uuidString]
        let s = try session(try fixture("import-monarch-cash"), context)
        XCTAssertEqual(s.initialPlan.lookAlikes.map(\.saved.id), [typed.id])
        // Not added (default).
        try ImportService.apply(s, choices: s.initialChoices, context: context, now: now)
        XCTAssertEqual(try StoreSnapshot.take(context)["transactions"]?[typed.id.uuidString], savedBefore)
        XCTAssertEqual(try transactions(context).count, 2, "the typed coffee + Whole Foods")
        // "Add anyway" adds exactly that row, flagged for review, the saved row unchanged.
        try ImportService.undo(context: context)
        let again = try session(try fixture("import-monarch-cash"), context)
        var c = again.initialChoices
        c.addAnyway = [again.initialPlan.lookAlikes[0].line]
        try ImportService.apply(again, choices: c, context: context, now: now.addingTimeInterval(10))
        let rows = try transactions(context)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.filter { $0.merchant == "BLUE BOTTLE COFFEE #12" }.count, 1)
        XCTAssertTrue(rows.first { $0.merchant == "BLUE BOTTLE COFFEE #12" }!.needsReview)
        XCTAssertEqual(try StoreSnapshot.take(context)["transactions"]?[typed.id.uuidString], savedBefore)
    }

    // MARK: IMP-31, IMP-42, IMP-GR-7

    /// The Recurring line shows only when the suggestion count grew.
    func testRecurringLineOnlyWhenSuggestionsGrow() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        var text = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"
        for m in 4...9 { text += "2026-0\(m)-01,Netflix,Entertainment,Card,,,-15.49,\n" }
        let s = try session(text, context)
        let result = try ImportService.apply(s, choices: s.initialChoices, context: context, now: now)
        XCTAssertEqual(result.newRecurringSuggestions, 1)
        XCTAssertEqual(result.recurringLine, "1 bill or paycheck repeats — see Recurring.")
        let quiet = try session("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2026-09-03,Shop,,Card,,,-1,\n", context)
        XCTAssertNil(try ImportService.apply(quiet, choices: quiet.initialChoices, context: context, now: now.addingTimeInterval(9)).recurringLine)
    }

    /// The undo record holds ids, counts, file names and what the import created — never file rows
    /// (descriptions, notes, amounts of transactions).
    func testStoredUndoRecordHoldsNoFileContents() throws {
        let store = try richStore()
        try importMint(store)
        let json = String(decoding: try XCTUnwrap(suite.data(forKey: ImportService.undoKey)), as: UTF8.self)
        for text in ["Blue Bottle", "BLUE BOTTLE", "Employer", "3200", "fill up", "Costco", "Venmo"] {
            XCTAssertFalse(json.contains(text), "\(text) in \(json)")
        }
        XCTAssertLessThan(json.utf8.count, 2048 + 300 * 7, "< 2 KB + ~0.3 KB per created record (§9.1)")
        XCTAssertEqual(Set(suite.dictionaryRepresentation().keys.filter { $0.hasPrefix("import") }), [ImportService.undoKey],
                       "I1a writes no importAccountMap / importLayouts")
    }

    /// IMP-6 timing (not a guardrail): 50,000 rows → prepare (read + plan), the plan for the chosen
    /// choices (the preview makes it off the main actor), apply (the main-actor part: stale check,
    /// inserts, ONE save) and the recurring count (off the main actor after the save). Prints every
    /// time for the report; bounds are generous (shared host, simulator).
    func testFiftyThousandRowsImportTiming() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        var text = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"
        for i in 0..<50_000 {
            let d = calendar.date(byAdding: .day, value: -(30 + i % 1500), to: now)!
            text += "\(ImportService.ymd(d)),Shop \(i % 400),Shopping,\(i % 3 == 0 ? "Checking" : "Card"),,,-\(1 + i % 90).25,\n"
        }
        let start = Date()
        let s = try session(text, context)
        let prepared = Date()
        let planned = s.planned(s.initialChoices)
        let plannedAt = Date()
        var saves = 0
        let (result, check) = try ImportService.apply(s, planned: planned, context: context, now: now,
                                                      save: { saves += 1; try $0.save() })
        let applied = Date()
        _ = ImportService.newRecurringSuggestions(check)
        let counted = Date()
        print("IMPORT-TIMING 50000 rows: prepare \(prepared.timeIntervalSince(start)) s, plan (off main) "
              + "\(plannedAt.timeIntervalSince(prepared)) s, apply on the main actor \(applied.timeIntervalSince(plannedAt)) s "
              + "(one save), recurring count (off main) \(counted.timeIntervalSince(applied)) s")
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(result.inserted + s.initialPlan.notAddedCount, 50_000)
        XCTAssertLessThan(applied.timeIntervalSince(plannedAt), 60)
    }

    // MARK: Review fixes (2026-10-18)

    /// Blocking 1 through the service: transfers the importer before I1a saved as an expense + an
    /// income are not added again as a transfer when the same file is imported.
    func testLegacyTransferRowsAreNotAddedAgain() throws {
        let store = try richStore()
        let ctx = store.context
        let savings = AccountRecord(name: "Ally Savings", typeRaw: "savings", sortOrder: 7, createdAt: day(2025, 1, 1))
        ctx.insert(savings)
        // What the old importer wrote for the Mint fixture's 250 transfer (both sides, flagged).
        ctx.insert(TransactionRecord(date: day(2025, 9, 12), amount: 250, typeRaw: "expense", merchant: "Transfer to Savings",
                                     accountId: store.checking.id, needsReview: true, createdAt: day(2025, 9, 20), updatedAt: day(2025, 9, 20)))
        ctx.insert(TransactionRecord(date: day(2025, 9, 12), amount: 250, typeRaw: "income", merchant: "Transfer from Checking",
                                     accountId: savings.id, needsReview: true, createdAt: day(2025, 9, 20), updatedAt: day(2025, 9, 20)))
        try ctx.save()
        let s = try session(try fixture("import-mint"), ctx)
        XCTAssertFalse(s.initialPlan.transactions.contains { $0.amount == 250 }, "no second copy as a transfer")
        XCTAssertEqual(s.initialPlan.alreadyThere.filter { $0.amount == 250 }.count, 2)
        let before = try transactions(ctx).count
        try ImportService.apply(s, choices: s.initialChoices, context: ctx, now: now)
        XCTAssertEqual(try transactions(ctx).filter { $0.amount == 250 }.count, 2, "still only the two old rows")
        XCTAssertEqual(try transactions(ctx).count, before + s.initialPlan.transactions.count)
    }

    /// Round 3, blocking 2 through the service: the old rows have OTHER text (bank wording) → both
    /// halves are look-alikes, nothing added for them, the saved rows byte-identical.
    func testLegacyTransferWithOtherTextIsNotAddedAgain() throws {
        let store = try richStore()
        let ctx = store.context
        let savings = AccountRecord(name: "Ally Savings", typeRaw: "savings", sortOrder: 7, createdAt: day(2025, 1, 1))
        ctx.insert(savings)
        let a = TransactionRecord(date: day(2025, 9, 12), amount: 250, typeRaw: "expense", merchant: "ONLINE TRANSFER TO SAV",
                                  accountId: store.checking.id, createdAt: day(2025, 9, 20), updatedAt: day(2025, 9, 20))
        let b = TransactionRecord(date: day(2025, 9, 13), amount: 250, typeRaw: "income", merchant: "ONLINE TRANSFER FROM CHK",
                                  accountId: savings.id, createdAt: day(2025, 9, 20), updatedAt: day(2025, 9, 20))
        ctx.insert(a)
        ctx.insert(b)
        try ctx.save()
        let savedBefore = try StoreSnapshot.take(ctx)["transactions"]?.filter { [a.id.uuidString, b.id.uuidString].contains($0.key) }
        let s = try session(try fixture("import-mint"), ctx)
        XCTAssertEqual(Set(s.initialPlan.lookAlikes.map(\.saved.id)), [a.id, b.id], "both halves listed")
        XCTAssertFalse(s.initialPlan.transactions.contains { $0.amount == 250 })
        try ImportService.apply(s, choices: s.initialChoices, context: ctx, now: now)
        XCTAssertEqual(try transactions(ctx).filter { $0.amount == 250 }.count, 2, "only the two old rows")
        let savedAfter = try StoreSnapshot.take(ModelContext(ctx.container))["transactions"]?.filter { [a.id.uuidString, b.id.uuidString].contains($0.key) }
        XCTAssertEqual(savedAfter, savedBefore)
    }

    /// Blocking 3 through the service: Keep today's balance moved checking's opening balance; the user
    /// edits one of the earlier imported rows; undo keeps it and today's balance is what it was
    /// before the import plus nothing else.
    func testPartialUndoKeepsTodaysBalance() throws {
        let store = try richStore()
        let ctx = store.context
        func balance() throws -> Decimal {
            let a = try XCTUnwrap(ctx.fetch(FetchDescriptor<AccountRecord>()).first { $0.id == store.checking.id }).toDomain()
            return Balances.balance(of: a, transactions: try transactions(ctx).toDomain(), valuations: [], calendar: calendar)
        }
        let beforeImport = try balance()
        try importMint(store)
        XCTAssertEqual(try balance(), beforeImport, "Keep today's balance: unchanged by the earlier rows")
        let pay = try XCTUnwrap(transactions(ctx).first { $0.merchant == "Employer Inc" })
        TransactionEditing.markReviewed([pay], now: now.addingTimeInterval(60))     // kept by undo
        try ctx.save()
        try ImportService.undo(context: ctx)
        XCTAssertTrue(try transactions(ctx).contains { $0.id == pay.id })
        XCTAssertEqual(try balance(), beforeImport, "the kept paycheck doesn't move today's balance")
        XCTAssertEqual(store.checking.openingBalance, 1000 - 3200)
    }

    /// The result line says when a file account had nothing to add (Monarch's Ally Savings has only a
    /// balance adjustment).
    func testResultLineCountsAccountsWithNothingToAdd() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let s = try session(try fixture("import-monarch"), context)
        let result = try ImportService.apply(s, choices: s.initialChoices, context: context, now: now)
        XCTAssertEqual(result.resultLine, "Added 7 transactions to 2 accounts (Sep 2025) · 1 account in the file had nothing to add.")
    }

    /// An unreadable stored record is ignored and not rewritten until the next import.
    func testUnreadableUndoRecordIsIgnored() throws {
        let garbage = Data("{not json".utf8)
        suite.set(garbage, forKey: ImportService.undoKey)
        XCTAssertNil(ImportService.lastUndo())
        let context = try makeContext()
        XCTAssertThrowsError(try ImportService.undo(context: context)) { XCTAssertEqual($0 as? ImportService.Failure, .nothingToUndo) }
        XCTAssertEqual(suite.data(forKey: ImportService.undoKey), garbage, "never rewritten by reading")
    }

    // MARK: I1b — several files (IMP-45), categories (IMP-18/19), balances for every account (IMP-38)

    private func picked(_ name: String) throws -> ImportService.PickedFile {
        ImportService.PickedFile(fileName: "\(name).csv", data: Data(try fixture(name).utf8))
    }

    private func prepare(_ names: [String], _ context: ModelContext) throws -> ImportService.Prepared {
        ImportService.prepare(try names.map(picked), kinds: [], existing: try ImportService.existing(context: context), now: now)
    }

    private func session(files names: [String], _ context: ModelContext) throws -> ImportService.Session {
        let prepared = try prepare(names, context)
        guard case let .transactions(s) = prepared else { XCTFail("\(prepared)"); throw ImportService.Failure.nothingToImport }
        return s
    }

    /// IMP-45 through the service: two overlapping Monarch downloads picked together are ONE import —
    /// one plan, one save, one `createdAt`, one undo record naming both files; no row twice; both
    /// again add nothing; Undo returns the store to exactly before.
    func testSeveralFilesAreOneImportOneSaveOneUndo() throws {
        let store = try richStore()
        let ctx = store.context
        let before = try StoreSnapshot.take(ctx)
        let s = try session(files: ["import-monarch", "import-monarch-part2"], ctx)
        XCTAssertEqual(s.initialPlan.inOtherFile.count, 3, "the overlap is counted, not added")
        var saves = 0
        let result = try ImportService.apply(s, choices: s.initialChoices, context: ctx, now: now, save: { saves += 1; try $0.save() })
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(result.inserted, 9, "7 from the first file + Shell and Starbucks from the second")
        let added = try transactions(ctx).filter { before["transactions"]?[$0.id.uuidString] == nil }
        XCTAssertEqual(added.count, 9)
        XCTAssertEqual(Set(added.map(\.createdAt)).count, 1, "one import time")
        XCTAssertEqual(added.filter { $0.merchant == "Amazon" }.count, 2, "the overlapping purchase + refund once each")
        let record = try XCTUnwrap(ImportService.lastUndo())
        XCTAssertEqual(record.fileNames, ["import-monarch.csv", "import-monarch-part2.csv"])
        XCTAssertEqual(record.insertedCount, 9)
        let again = try session(files: ["import-monarch-part2", "import-monarch"], ctx)
        XCTAssertFalse(again.initialPlan.canImport, "both again: nothing twice")
        _ = try ImportService.undo(context: ctx)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(ctx.container)), before)
    }

    /// Several files that can't be one import are refused naming the file, before anything is planned
    /// or written: a positions file among them, an unknown layout, two balances files.
    func testSeveralFilesRefuseWhatCantBeOneImport() throws {
        let store = try richStore()
        let before = try StoreSnapshot.take(store.context)
        guard case let .failed(positions) = try prepare(["import-monarch", "positions-fidelity"], store.context) else { return XCTFail() }
        XCTAssertTrue(positions.hasPrefix("positions-fidelity.csv is a positions or values file"), positions)
        guard case let .failed(unknown) = try prepare(["import-monarch", "positions-bad"], store.context) else { return XCTFail() }
        XCTAssertTrue(unknown.contains("positions-bad.csv"), unknown)
        guard case let .failed(two) = try prepare(["import-monarch", "import-monarch-balances", "import-monarch-balances"],
                                                  store.context) else { return XCTFail() }
        XCTAssertEqual(two, "Pick one Monarch balances file at a time.")
        // One file alone still goes to its own preview (IMP-37 unchanged).
        guard case .values(_, .monarchBalances) = try prepare(["import-monarch-balances"], store.context) else { return XCTFail() }
        XCTAssertEqual(try StoreSnapshot.take(store.context), before)
    }

    /// IMP-38 through the service: a Monarch balances file picked with the transactions sets the
    /// starting balance of every NON-investment account the import creates (oldest row − the rows up
    /// to that day); the investment account gets no value here (values import), existing accounts are
    /// unchanged, nothing else is written.
    func testBalancesFileSetsStartingBalancesOfCreatedAccounts() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let s = try session(files: ["import-monarch", "import-monarch-balances"], context)
        XCTAssertEqual(s.balancesFile?.fileName, "import-monarch-balances.csv")
        XCTAssertEqual(s.initialPlan.unusedBalances, ImportPlan.UnusedBalances(investment: 0, existing: 0, other: 1, otherLooksLikeInvestment: 1),
                       "the brokerage isn't in the transactions file: counted, not created")
        try ImportService.apply(s, choices: s.initialChoices, context: context, now: now)
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        XCTAssertEqual(accounts.first { $0.name == "Chase Checking" }?.openingBalance, 1000)
        XCTAssertEqual(accounts.first { $0.name == "Chase Sapphire" }?.openingBalance, -250)
        XCTAssertEqual(accounts.first { $0.name == "Cash" }?.openingBalance, 0, "the existing account is untouched")
        XCTAssertFalse(accounts.contains { $0.name == "Fidelity Brokerage" })
        XCTAssertEqual(try context.fetch(FetchDescriptor<ValuationRecord>()).count, 0, "no investment value written")
        XCTAssertEqual(ImportService.lastUndo()?.fileNames, ["import-monarch.csv", "import-monarch-balances.csv"])
    }

    /// IMP-18 / IMP-19 through the service, with the seeded categories: Mint's names go to ours where
    /// the table is sure (suggested → flagged), unmatched ones are created, a chosen target moves every
    /// row of that category, and Undo removes only the categories the import created.
    func testCategoryMappingThroughTheService() throws {
        let store = try richStore()
        let ctx = store.context
        let categories = try ctx.fetch(FetchDescriptor<CategoryRecord>())
        func id(_ name: String, parent: String? = nil) -> UUID? {
            categories.first { c in c.name == name && (parent == nil || categories.first(where: { $0.id == c.parentId })?.name == parent) }?.id
        }
        let s = try session(try fixture("import-mint"), ctx)
        let gasRow = try XCTUnwrap(s.initialPlan.fileCategories.first { $0.name == "Gas & Fuel" })
        XCTAssertEqual(gasRow.defaultTarget, .existing(try XCTUnwrap(id("Gas", parent: "Transportation"))))
        XCTAssertTrue(gasRow.suggested)
        var c = s.initialChoices
        let coffeeRow = try XCTUnwrap(s.initialPlan.fileCategories.first { $0.name == "Coffee Shops" })
        c.categoryTargets[coffeeRow.id] = .create
        try ImportService.apply(s, choices: c, context: ctx, now: now)
        let rows = try transactions(ctx).filter { $0.createdAt == now }
        let shell = try XCTUnwrap(rows.first { $0.merchant == "Shell" })
        XCTAssertEqual(shell.categoryId, id("Gas", parent: "Transportation"))
        XCTAssertTrue(shell.needsReview)
        let created = try ctx.fetch(FetchDescriptor<CategoryRecord>()).filter { c in !categories.contains { $0.id == c.id } }
        XCTAssertEqual(created.map(\.name), ["Coffee Shops"])
        XCTAssertEqual(rows.filter { $0.categoryId == created[0].id }.count, 2, "both Blue Bottle rows")
        _ = try ImportService.undo(context: ctx)
        XCTAssertEqual(Set(try ModelContext(ctx.container).fetch(FetchDescriptor<CategoryRecord>()).map(\.id)), Set(categories.map(\.id)))
    }

    /// A plan belongs to its session: one made for another session (even of the same file, on the
    /// same store) is refused as stale and nothing is written.
    func testPlanOfAnotherSessionIsRefused() throws {
        let store = try richStore()
        let before = try StoreSnapshot.take(store.context)
        let first = try session(try fixture("import-mint"), store.context)
        let second = try session(try fixture("import-mint"), store.context)
        XCTAssertThrowsError(try ImportService.apply(second, planned: first.planned(first.initialChoices), context: store.context,
                                                     now: now)) {
            XCTAssertEqual($0 as? ImportService.Failure, .stale)
        }
        XCTAssertEqual(try StoreSnapshot.take(store.context), before)
        XCTAssertFalse(store.context.hasChanges)
        // Its own plan applies.
        XCTAssertNoThrow(try ImportService.apply(second, planned: second.planned(second.initialChoices), context: store.context, now: now))
    }
}
