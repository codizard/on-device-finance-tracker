import XCTest
@testable import FinanceCore

/// PORT-P2-10…15, P2-GR-5/7/9: the plan lists exactly what an import changes, and nothing else.
final class PositionsImportPlanTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let day = TestSupport.date(2026, 10, 12, 9)
    private let now = TestSupport.date(2026, 10, 13, 8)
    private let t0 = TestSupport.date(2026, 9, 1)

    private lazy var file = PositionsCSV.parse(text: PositionsFixtures.fidelity, preset: .fidelity, calendar: cal)
    private lazy var brokerage = Account(name: "Fidelity Brokerage", type: .investment, sortOrder: 3, createdAt: t0,
                                         investmentKindRaw: "brokerage")
    private lazy var checking = Account(name: "Checking", type: .checking, sortOrder: 7, createdAt: t0)

    private func valuation(_ account: Account, _ d: Date, _ value: Decimal, note: String = "",
                           source: String = Valuation.manualSource) -> Valuation {
        Valuation(accountId: account.id, date: cal.date(bySettingHour: 12, minute: 0, second: 0, of: d)!, value: value,
                  note: note, sourceRaw: source, createdAt: t0, updatedAt: t0)
    }

    private func holdings(of v: Valuation, _ count: Int) -> [Holding] {
        (0..<count).map { Holding(valuationId: v.id, accountId: v.accountId, symbol: "OLD\($0)", value: 1, sortOrder: $0, createdAt: t0) }
    }

    private func targets(_ first: PositionsImportTarget, _ second: PositionsImportTarget = .skip) -> [String: PositionsImportTarget] {
        [file.accounts[0].id: first, file.accounts[1].id: second]
    }

    private func make(_ targets: [String: PositionsImportTarget], day: Date? = nil, accounts: [Account]? = nil,
                      valuations: [Valuation] = [], holdings: [Holding] = []) -> PositionsImportPlan {
        PositionsImportPlan.make(file: file, targets: targets, day: day ?? self.day,
                                 accounts: accounts ?? [brokerage, checking], valuations: valuations,
                                 holdings: holdings, calendar: cal, now: now)
    }

    /// Lead PM decision (P2a): a new account whose name gives no kind is a Brokerage, never "".
    func testNewAccountKindDefaultsToBrokerage() throws {
        let plan = make(targets(.newAccount(name: "Individual"), .newAccount(name: "ROTH IRA")))
        XCTAssertEqual(plan.newAccounts.map(\.investmentKindRaw), ["brokerage", "rothIRA"])
        XCTAssertEqual(PositionsImportPlan.guessedKind(forNewAccountNamed: "Fidelity Cash Management"), .brokerage)
        XCTAssertEqual(PositionsImportPlan.guessedKind(forNewAccountNamed: "My 401(k)"), .retirement401k)
        XCTAssertEqual(PositionsImportPlan.guessedKind(forNewAccountNamed: "HSA"), .hsa)
    }

    /// Sign-off finding 1: a Generic account column holding a NAME is not an account number — no
    /// import key ("Acme 401k Plan" and "HealthEquity HSA Plan" would both be "generic:Plan"), no
    /// masked id; only a unique name match pre-selects.
    func testGenericNameIsNotAnImportKey() throws {
        let k401 = PositionsCSV.parse(text: "Plan Name,Fund,Balance\nAcme 401k Plan,Target 2050,100\n", preset: .generic, calendar: cal)
        let hsa = PositionsCSV.parse(text: "Plan Name,Fund,Balance\nHealthEquity HSA Plan,S&P 500,50\n", preset: .generic, calendar: cal)
        XCTAssertTrue(k401.accounts[0].idIsName)
        XCTAssertEqual(k401.accounts[0].maskedId, "")
        XCTAssertEqual(k401.accounts[0].fileAccountName, "Acme 401k Plan")
        XCTAssertNil(PositionsImportPlan.importKey(preset: .generic, fileAccount: k401.accounts[0]))
        // Import the 401(k) file into a new account: it gets no key.
        let plan = PositionsImportPlan.make(file: k401, targets: [k401.accounts[0].id: .newAccount(name: "Acme 401k Plan")],
                                            day: day, accounts: [], valuations: [], holdings: [], calendar: cal, now: now)
        let made = try XCTUnwrap(plan.newAccounts.first)
        XCTAssertEqual(made.positionsImportKey, "")
        XCTAssertEqual(made.investmentKind, .retirement401k)
        // The HSA file doesn't pre-select the 401(k); its own name does.
        XCTAssertEqual(PositionsImportPlan.suggestedTargets(for: hsa, accounts: [made]), [hsa.accounts[0].id: .skip])
        XCTAssertEqual(PositionsImportPlan.suggestedTargets(for: k401, accounts: [made]),
                       [k401.accounts[0].id: .existing(accountId: made.id)])
        // A number-like id in an "Account" column still is one.
        let coded = PositionsCSV.parse(text: "Account,Symbol,Value\nX1234,VTI,5\n", preset: .generic, calendar: cal)
        XCTAssertFalse(coded.accounts[0].idIsName)
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .generic, fileAccount: coded.accounts[0]), "generic:1234")
    }

    /// Sign-off finding 5: "HEALTH SAVINGS ACCOUNT" is an HSA.
    func testHealthSavingsIsAnHSA() {
        XCTAssertEqual(PositionsImportPlan.guessedKind(forNewAccountNamed: "HEALTH SAVINGS ACCOUNT"), .hsa)
        XCTAssertEqual(PositionsImportPlan.guessedKind(forNewAccountNamed: "HSA Savings"), .hsa)
        XCTAssertEqual(PositionsImportPlan.guessedKind(forNewAccountNamed: "Savings"), .brokerage)
    }

    /// Sign-off finding 4: facts carry their amounts and days for the app's own formatting.
    func testFactsAreStructured() throws {
        let typed = valuation(brokerage, day, 97000)
        let later = valuation(brokerage, TestSupport.date(2026, 10, 13), 99000)
        let plan = make(targets(.existing(accountId: brokerage.id)), valuations: [typed, later])
        let entry = plan.entries[0]
        XCTAssertEqual(entry.factItems, [.replacesTyped(day: typed.date, value: 97000), .olderThan(day: later.date)])
        XCTAssertEqual(entry.factItems.map { $0.text(money: { "€\($0)" }, day: { _ in "D" }) },
                       ["Replaces the value €97000 you entered for D", "Older than the D value; the account balance won't change"])
        XCTAssertEqual(entry.facts.count, 2)
    }

    func testNewDayExistingAndNewAccount() throws {
        let plan = make(targets(.existing(accountId: brokerage.id), .newAccount(name: "ROTH IRA")))
        XCTAssertTrue(plan.canImport)
        XCTAssertEqual(plan.blockingIssues, [])
        XCTAssertEqual(plan.valuationUpdates, [])
        XCTAssertEqual(plan.holdingDeleteIds, [])
        XCTAssertEqual(plan.valuationInserts.count, 2)

        let new = try XCTUnwrap(plan.newAccounts.first)
        XCTAssertEqual(plan.newAccounts.count, 1)
        XCTAssertEqual(new.name, "ROTH IRA")
        XCTAssertEqual(new.type, .investment)
        XCTAssertEqual(new.investmentKind, .rothIRA)
        XCTAssertEqual(new.owner, .me)
        XCTAssertEqual(new.sortOrder, 8)                    // last
        XCTAssertEqual(new.positionsImportKey, "fidelity:9012")
        XCTAssertEqual(plan.keyUpdates, [.init(accountId: brokerage.id, positionsImportKey: "fidelity:5678")])

        let v = try XCTUnwrap(plan.valuationInserts.first { $0.accountId == brokerage.id })
        XCTAssertEqual(v.value, TestSupport.dec("77327.22"))
        XCTAssertEqual(v.sourceRaw, "positionsFile")
        XCTAssertEqual(v.note, "Imported from Fidelity file")
        XCTAssertEqual(TestSupport.ymd(v.date), "2026-10-12")
        XCTAssertEqual(cal.component(.hour, from: v.date), 12)
        XCTAssertEqual(v.createdAt, now)
        let hs = plan.holdingInserts.filter { $0.valuationId == v.id }
        XCTAssertEqual(hs.map(\.symbol), ["SPAXX", "VTI", "VXUS", "BRK.B", "Pending Activity"])
        XCTAssertEqual(hs.map(\.kindRaw), ["cash", "security", "security", "security", "pending"])
        XCTAssertEqual(hs.map(\.sortOrder), [0, 1, 2, 3, 4])
        XCTAssertTrue(hs.allSatisfy { $0.accountId == brokerage.id && $0.createdAt == now })
        XCTAssertEqual(hs.reduce(Decimal(0)) { $0 + $1.value }, v.value)      // P2-GR-9
        XCTAssertEqual(hs[2].quantityText, "331.12345678")

        let roth = try XCTUnwrap(plan.valuationInserts.first { $0.accountId == new.id })
        XCTAssertEqual(roth.value, 20500)
        XCTAssertEqual(plan.holdingInserts.filter { $0.valuationId == roth.id }.count, 2)
        XCTAssertEqual(plan.entries.map(\.facts), [[], []])
        XCTAssertEqual(plan.resultLine(calendar: cal, day: day), "Imported 7 holdings into 2 accounts for Oct 12.")
    }

    func testSameDayManualValueIsUpdatedInPlace() throws {
        let manual = valuation(brokerage, day, 97_000)
        let other = valuation(brokerage, TestSupport.date(2026, 9, 30), 95_000)
        let plan = make(targets(.existing(accountId: brokerage.id)), valuations: [manual, other])
        XCTAssertEqual(plan.valuationInserts, [])
        let updated = try XCTUnwrap(plan.valuationUpdates.first)
        XCTAssertEqual(plan.valuationUpdates.count, 1)
        XCTAssertEqual(updated.id, manual.id)
        XCTAssertEqual(updated.createdAt, manual.createdAt)
        XCTAssertEqual(updated.date, manual.date)
        XCTAssertEqual(updated.updatedAt, now)
        XCTAssertEqual(updated.value, TestSupport.dec("77327.22"))
        XCTAssertEqual(updated.sourceRaw, Valuation.positionsFileSource)
        XCTAssertEqual(updated.note, "Imported from Fidelity file")
        XCTAssertEqual(plan.entries[0].replaced, manual)
        XCTAssertEqual(plan.entries[0].facts, ["Replaces the value $97,000.00 you entered for Oct 12"])
        XCTAssertTrue(plan.holdingInserts.allSatisfy { $0.valuationId == manual.id })

        // A note the user wrote is kept.
        let noted = valuation(brokerage, day, 97_000, note: "statement")
        XCTAssertEqual(make(targets(.existing(accountId: brokerage.id)), valuations: [noted]).valuationUpdates.first?.note,
                       "statement")
    }

    func testSameDayReimportReplacesOnlyThatValuationsHoldings() throws {
        let previous = valuation(brokerage, day, 70_000, note: "Imported from Fidelity file", source: Valuation.positionsFileSource)
        let older = valuation(brokerage, TestSupport.date(2026, 9, 30), 69_000, source: Valuation.positionsFileSource)
        let otherAccount = Account(name: "Other", type: .investment, createdAt: t0)
        let otherSameDay = valuation(otherAccount, day, 5_000, source: Valuation.positionsFileSource)
        let old = holdings(of: previous, 3), olderHoldings = holdings(of: older, 2), otherHoldings = holdings(of: otherSameDay, 2)
        let orphan = Holding(valuationId: UUID(), accountId: brokerage.id, value: 9, createdAt: t0)
        let plan = make(targets(.existing(accountId: brokerage.id)), accounts: [brokerage, checking, otherAccount],
                        valuations: [previous, older, otherSameDay],
                        holdings: old + olderHoldings + otherHoldings + [orphan])
        XCTAssertEqual(Set(plan.holdingDeleteIds), Set(old.map(\.id)))
        XCTAssertEqual(plan.holdingDeleteIds.count, 3)
        XCTAssertEqual(plan.valuationUpdates.map(\.id), [previous.id])
        XCTAssertEqual(plan.valuationUpdates[0].note, "Imported from Fidelity file")
        XCTAssertEqual(plan.holdingInserts.count, 5)
        XCTAssertTrue(plan.holdingInserts.allSatisfy { $0.valuationId == previous.id })
        XCTAssertEqual(plan.entries[0].replacedHoldingCount, 3)
        XCTAssertEqual(plan.entries[0].facts, ["Replaces the Oct 12 import ($70,000.00, 3 holdings)"])
        XCTAssertEqual(plan.keyUpdates.count, 1)
    }

    func testOlderDateIsHistoryOnly() throws {
        let later = valuation(brokerage, TestSupport.date(2026, 10, 15), 80_000)
        let plan = make(targets(.existing(accountId: brokerage.id)), day: TestSupport.date(2026, 10, 12),
                        valuations: [later])
        XCTAssertTrue(plan.canImport)
        XCTAssertEqual(plan.valuationInserts.count, 1)
        XCTAssertEqual(plan.valuationUpdates, [])
        XCTAssertEqual(plan.entries[0].newerValuation, later)
        XCTAssertEqual(plan.entries[0].facts, ["Older than the Oct 15 value; the account balance won't change"])
    }

    func testTwoFileAccountsIntoOneTargetIsRefused() {
        let plan = make(targets(.existing(accountId: brokerage.id), .existing(accountId: brokerage.id)))
        XCTAssertFalse(plan.canImport)
        XCTAssertEqual(plan.blockingIssues.count, 1)
        XCTAssertTrue(plan.entries.allSatisfy { $0.refusal != nil && $0.accountId == nil })
        assertNoChanges(plan)
    }

    func testSkipAndRefusedTargets() {
        let skip = make([:])
        XCTAssertFalse(skip.canImport)
        XCTAssertEqual(skip.entries.map(\.target), [.skip, .skip])
        assertNoChanges(skip)

        let archived = Account(name: "Old", type: .investment, isArchived: true, createdAt: t0)
        let a = make(targets(.existing(accountId: archived.id)), accounts: [brokerage, checking, archived])
        XCTAssertEqual(a.entries[0].refusal, "Old is archived.")
        XCTAssertFalse(a.canImport)
        assertNoChanges(a)
        let c = make(targets(.existing(accountId: checking.id)))
        XCTAssertEqual(c.entries[0].refusal, "Checking is not an investment account.")
        assertNoChanges(c)
        let gone = make(targets(.existing(accountId: UUID())))
        XCTAssertNotNil(gone.entries[0].refusal)
        assertNoChanges(gone)

        // A refused account doesn't stop the others.
        let mixed = make(targets(.existing(accountId: checking.id), .newAccount(name: "ROTH IRA")))
        XCTAssertTrue(mixed.canImport)
        XCTAssertEqual(mixed.valuationInserts.count, 1)
        XCTAssertEqual(mixed.keyUpdates, [])
    }

    func testFutureDateBlocks() {
        let plan = make(targets(.existing(accountId: brokerage.id)), day: TestSupport.date(2026, 10, 14))
        XCTAssertFalse(plan.canImport)
        XCTAssertEqual(plan.blockingIssues, ["The as-of date can't be in the future."])
        assertNoChanges(plan)
        XCTAssertTrue(make(targets(.existing(accountId: brokerage.id)), day: TestSupport.date(2026, 10, 13, 23)).canImport)
    }

    func testNegativeTotalAccountIsRefused() {
        let negative = PositionsCSV.parse(text: "Account,Symbol,Value\nA1,X,(10)\nB2,Y,5\n", preset: .generic, calendar: cal)
        let plan = PositionsImportPlan.make(file: negative, targets: [negative.accounts[0].id: .newAccount(name: "A"),
                                                                      negative.accounts[1].id: .newAccount(name: "B")],
                                            day: day, accounts: [], valuations: [], holdings: [], calendar: cal, now: now)
        XCTAssertNotNil(plan.entries[0].refusal)
        XCTAssertNil(plan.entries[1].refusal)
        XCTAssertEqual(plan.newAccounts.map(\.name), ["B"])
        XCTAssertEqual(plan.newAccounts[0].positionsImportKey, "generic:B2")
    }

    /// Every change is within §14.4's list: the mapped accounts' valuation of that day, its holdings,
    /// their keys, confirmed new accounts. A populated store with other accounts and days.
    func testNothingOutsideThePlansScope() {
        let other = Account(name: "Schwab", type: .investment, createdAt: t0, positionsImportKey: "schwab:123")
        let vs = [valuation(brokerage, day, 1), valuation(brokerage, TestSupport.date(2026, 10, 1), 2),
                  valuation(other, day, 3), valuation(other, TestSupport.date(2026, 10, 15), 4)]
        let hs = vs.flatMap { holdings(of: $0, 2) }
        let plan = make(targets(.existing(accountId: brokerage.id), .newAccount(name: "")),
                        accounts: [brokerage, checking, other], valuations: vs, holdings: hs)
        let mapped = Set(plan.entries.compactMap(\.accountId))
        let newIds = Set(plan.newAccounts.map(\.id))
        XCTAssertEqual(mapped.subtracting(newIds), [brokerage.id])
        XCTAssertEqual(plan.newAccounts.map(\.name), ["ROTH IRA"])   // empty name → the file's
        // Updates: only same-day valuations of mapped accounts.
        for u in plan.valuationUpdates {
            let original = vs.first { $0.id == u.id }!
            XCTAssertTrue(mapped.contains(original.accountId))
            XCTAssertTrue(cal.isDate(original.date, inSameDayAs: day))
            XCTAssertEqual(u.accountId, original.accountId)
            XCTAssertEqual(u.date, original.date)
        }
        for v in plan.valuationInserts {
            XCTAssertTrue(mapped.contains(v.accountId))
            XCTAssertTrue(cal.isDate(v.date, inSameDayAs: day))
        }
        // Deletes: only holdings of updated valuations.
        let updatedIds = Set(plan.valuationUpdates.map(\.id))
        for id in plan.holdingDeleteIds { XCTAssertTrue(updatedIds.contains(hs.first { $0.id == id }!.valuationId)) }
        XCTAssertEqual(plan.holdingDeleteIds.count, 2)
        let written = updatedIds.union(plan.valuationInserts.map(\.id))
        XCTAssertTrue(plan.holdingInserts.allSatisfy { written.contains($0.valuationId) })
        XCTAssertTrue(plan.keyUpdates.allSatisfy { mapped.contains($0.accountId) })
    }

    private func assertNoChanges(_ plan: PositionsImportPlan, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(plan.newAccounts, [], file: file, line: line)
        XCTAssertEqual(plan.keyUpdates, [], file: file, line: line)
        XCTAssertEqual(plan.valuationInserts, [], file: file, line: line)
        XCTAssertEqual(plan.valuationUpdates, [], file: file, line: line)
        XCTAssertEqual(plan.holdingInserts, [], file: file, line: line)
        XCTAssertEqual(plan.holdingDeleteIds, [], file: file, line: line)
    }

    // MARK: Pre-selection (PORT-P2-12)

    func testPreselectionByKeyThenUniqueNameElseSkip() {
        let fa = file.accounts[0], roth = file.accounts[1]
        var keyed = brokerage
        keyed.positionsImportKey = "fidelity:5678"
        let named = Account(name: "  roth   ira ", type: .investment, createdAt: t0)
        XCTAssertEqual(PositionsImportPlan.suggestedTarget(for: fa, preset: .fidelity, accounts: [keyed, named]),
                       .existing(accountId: keyed.id))
        XCTAssertEqual(PositionsImportPlan.suggestedTarget(for: roth, preset: .fidelity, accounts: [keyed, named]),
                       .existing(accountId: named.id))
        // Same key under another preset doesn't match.
        XCTAssertEqual(PositionsImportPlan.suggestedTarget(for: fa, preset: .schwab, accounts: [keyed]), .skip)
        // Two accounts with the name → Skip; archived and non-investment never offered.
        let twin = Account(name: "ROTH IRA", type: .investment, createdAt: t0)
        XCTAssertEqual(PositionsImportPlan.suggestedTarget(for: roth, preset: .fidelity, accounts: [named, twin]), .skip)
        let archived = Account(name: "ROTH IRA", type: .investment, isArchived: true, createdAt: t0)
        let wrongType = Account(name: "Individual", type: .checking, createdAt: t0)
        XCTAssertEqual(PositionsImportPlan.suggestedTarget(for: roth, preset: .fidelity, accounts: [archived]), .skip)
        XCTAssertEqual(PositionsImportPlan.suggestedTarget(for: fa, preset: .fidelity, accounts: [wrongType]), .skip)

        // A whole file never pre-selects one app account twice.
        let individual = Account(name: "Individual", type: .investment, createdAt: t0, positionsImportKey: "fidelity:9012")
        let all = PositionsImportPlan.suggestedTargets(for: file, accounts: [individual])
        XCTAssertEqual(all[fa.id], .existing(accountId: individual.id))
        XCTAssertEqual(all[roth.id], .skip)
    }

    func testImportKeyAndDefaultNames() {
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .fidelity, fileAccountId: "Z12345678"), "fidelity:5678")
        XCTAssertEqual(PositionsImportPlan.importKey(preset: .schwab, fileAccountId: "123"), "schwab:123")
        XCTAssertNil(PositionsImportPlan.importKey(preset: .generic, fileAccountId: " "))
        let vanguard = PositionsCSV.parse(text: PositionsFixtures.vanguard, preset: .vanguard, calendar: cal)
        XCTAssertEqual(PositionsImportPlan.defaultAccountName(vanguard.accounts[0], preset: .vanguard), "Vanguard …5678")
        XCTAssertEqual(PositionsImportPlan.noteText(.generic), "Imported from a positions file")
    }

    // MARK: Holdings as of / delete cascade

    func testHoldingsAsOfLatestWithHoldingsAndNewerValue() throws {
        let oct12 = valuation(brokerage, TestSupport.date(2026, 10, 12), 30)
        let oct1 = valuation(brokerage, TestSupport.date(2026, 10, 1), 7)
        let oct15 = valuation(brokerage, TestSupport.date(2026, 10, 15), 31)
        let a = Holding(valuationId: oct12.id, accountId: brokerage.id, symbol: "A", value: 10, sortOrder: 0)
        let b = Holding(valuationId: oct12.id, accountId: brokerage.id, symbol: "B", value: 15, sortOrder: 1)
        let c = Holding(valuationId: oct12.id, accountId: brokerage.id, symbol: "C", value: 10, sortOrder: 2)
        let d = Holding(valuationId: oct12.id, accountId: brokerage.id, symbol: "D", value: -5, sortOrder: 3)
        let early = Holding(valuationId: oct1.id, accountId: brokerage.id, symbol: "E", value: 7)
        let orphan = Holding(valuationId: UUID(), accountId: brokerage.id, symbol: "O", value: 99)
        let all = [c, d, early, orphan, a, b]
        let asOf = try XCTUnwrap(ValueHistory.holdingsAsOf(accountId: brokerage.id, valuations: [oct1, oct12, oct15],
                                                           holdings: all, calendar: cal))
        XCTAssertEqual(asOf.valuation, oct12)
        XCTAssertEqual(asOf.holdings.map(\.symbol), ["B", "A", "C", "D"])   // value desc, ties by file order
        XCTAssertEqual(asOf.total, 30)
        XCTAssertFalse(asOf.totalDiffersFromValue)
        XCTAssertEqual(asOf.newerValuation, oct15)

        let noNewer = try XCTUnwrap(ValueHistory.holdingsAsOf(accountId: brokerage.id, valuations: [oct1, oct12],
                                                              holdings: all, calendar: cal))
        XCTAssertNil(noNewer.newerValuation)
        var edited = oct12
        edited.value = 31
        XCTAssertTrue(ValueHistory.holdingsAsOf(accountId: brokerage.id, valuations: [edited], holdings: all,
                                                calendar: cal)?.totalDiffersFromValue == true)
        XCTAssertNil(ValueHistory.holdingsAsOf(accountId: brokerage.id, valuations: [oct15], holdings: all, calendar: cal))
        XCTAssertNil(ValueHistory.holdingsAsOf(accountId: checking.id, valuations: [oct12], holdings: all, calendar: cal))

        XCTAssertEqual(Set(ValueHistory.holdingsToDelete(withValuation: oct12.id, holdings: all).map(\.id)),
                       Set([a, b, c, d].map(\.id)))
        XCTAssertEqual(ValueHistory.holdingsToDelete(withValuation: oct15.id, holdings: all), [])
    }

    func testUpsertKeepsManualSourceByDefault() {
        let v = ValueHistory.upsert(value: 5, day: day, accountId: brokerage.id, existing: [], calendar: cal, now: now)
        XCTAssertEqual(v.sourceRaw, "manual")
        let f = ValueHistory.upsert(value: 5, day: day, accountId: brokerage.id, source: "positionsFile",
                                    existing: [], calendar: cal, now: now)
        XCTAssertEqual(f.sourceRaw, "positionsFile")
    }

    /// ACC-GR-16: a positions import of a day replaces only that day's VALUE. A balance update of the
    /// same account and day (an account whose type changed) is never replaced, compared or counted:
    /// the import inserts a new value and no holdings of the update are deleted.
    func testSameDayBalanceUpdateIsNeverReplaced() throws {
        let balancePoint = valuation(brokerage, day, -1_203.10, source: Valuation.balanceSource)
        let plan = make(targets(.existing(accountId: brokerage.id)), valuations: [balancePoint])
        XCTAssertTrue(plan.canImport)
        XCTAssertEqual(plan.valuationUpdates, [])
        XCTAssertEqual(plan.valuationInserts.count, 1)
        XCTAssertNotEqual(plan.valuationInserts[0].id, balancePoint.id)
        XCTAssertEqual(plan.valuationInserts[0].sourceRaw, Valuation.positionsFileSource)
        XCTAssertNil(plan.entries[0].replaced)
        XCTAssertNil(plan.entries[0].newerValuation)
        XCTAssertEqual(plan.holdingDeleteIds, [])
        // With a value that day too: exactly the value is replaced.
        let valuePoint = valuation(brokerage, day, 70_000, source: Valuation.positionsFileSource)
        let both = make(targets(.existing(accountId: brokerage.id)), valuations: [balancePoint, valuePoint],
                        holdings: holdings(of: valuePoint, 2))
        XCTAssertEqual(both.valuationUpdates.map(\.id), [valuePoint.id])
        XCTAssertEqual(both.holdingDeleteIds.count, 2)
    }
}
