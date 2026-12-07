import XCTest
@testable import FinanceCore

/// MOVE1: the checklist's steps per source (the existing hint texts, one source of truth), the progress
/// derived from what imports stored, and the read-only "Check my move" summary.
final class MoveProgressTests: XCTestCase {
    private let calendar = TestSupport.calendar
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date { TestSupport.date(y, m, d) }
    private let now = TestSupport.date(2026, 11, 8)

    private func txn(_ account: UUID, _ day: Date, _ amount: Decimal = 10, merchant: String = "Shop",
                     type: TransactionType = .expense, to: UUID? = nil, created: Date, rule: UUID? = nil) -> Transaction {
        Transaction(date: day, amount: amount, type: type, merchant: merchant, accountId: account, toAccountId: to,
                    recurringRuleId: rule, createdAt: created)
    }

    private func undo(_ time: Date, _ formats: [String]) -> ImportUndoRecord {
        ImportUndoRecord(importTime: time, fileNames: ["f.csv"], formatIds: formats, insertedCount: 0, accountIds: [],
                         createdAccounts: [], createdCategories: [], openingBalances: [], firstDay: "", lastDay: "")
    }

    // MARK: Steps

    func testStepsPerSourceInOrder() {
        let table: [(MoveSource, [MoveStepKind])] = [
            (.monarch, [.transactions, .balances, .positions, .budgets, .startingBalances]),
            (.mint, [.transactions, .positions, .budgets, .startingBalances]),
            (.ynab, [.transactions, .positions, .budgets, .startingBalances]),
            (.copilot, [.transactions, .positions, .budgets, .startingBalances]),
            (.rocketMoney, [.transactions, .positions, .budgets, .startingBalances]),
            (.empower, [.transactions, .positions, .budgets, .startingBalances]),
            (.spreadsheet, [.transactions, .balances, .positions, .budgets, .startingBalances]),
            (.bankFiles, [.transactions, .positions, .startingBalances]),
        ]
        XCTAssertEqual(table.map(\.0), MoveSource.allCases, "every source in the picker's order")
        for (source, kinds) in table {
            XCTAssertEqual(MoveChecklist.steps(for: source).map(\.kind), kinds, source.rawValue)
        }
        XCTAssertEqual(MoveSource.allCases.map(\.displayName),
                       ["Monarch", "Mint", "YNAB", "Copilot", "Rocket Money", "Empower", "A spreadsheet", "My bank's files"])
    }

    /// The hints ARE the existing texts (IMP-39): no second copy to drift.
    func testHintsReuseTheExistingTexts() {
        let monarch = MoveChecklist.steps(for: .monarch)
        XCTAssertEqual(monarch[0].hints.map(\.text), [ImportKind.transactions(.monarch).howToGet])
        XCTAssertEqual(monarch[1].hints.map(\.text), [ImportKind.values(.monarchBalances).howToGet])
        XCTAssertEqual(monarch[2].hints.map(\.text), [ImportKind.positions(nil).howToGet])
        XCTAssertEqual(monarch[0].expected, [.transactions(.monarch)])
        XCTAssertEqual(monarch[1].expected, [.values(.monarchBalances)])
        XCTAssertEqual(monarch[2].expected, [.positions(nil)])
        for source in [MoveSource.mint, .ynab, .copilot, .rocketMoney, .empower] {
            let format = try! XCTUnwrap(source.format)
            XCTAssertEqual(MoveChecklist.steps(for: source)[0].hints.map(\.text), [ImportKind.transactions(format).howToGet])
            XCTAssertFalse(ImportKind.transactions(format).howToGet.isEmpty, source.rawValue)
        }
        let bank = MoveChecklist.steps(for: .bankFiles)[0]
        XCTAssertEqual(bank.hints.map(\.text), [ImportKind.bankFileHints[0].text,
                                                ImportKind.transactions(.chaseCard).howToGet,
                                                ImportKind.transactions(.chaseChecking).howToGet,
                                                ImportKind.transactions(.wellsFargo).howToGet,
                                                ImportKind.mappingHint])
        XCTAssertEqual(bank.expected, [.transactions(.chaseCard), .transactions(.chaseChecking), .transactions(.wellsFargo)])
        let sheet = MoveChecklist.steps(for: .spreadsheet)
        XCTAssertEqual(sheet[0].hints.map(\.text), [ImportKind.mappingHint])
        XCTAssertTrue(sheet[0].offersPaste)
        XCTAssertEqual(sheet[0].expected, [])
    }

    func testBudgetsOpenTheBudgetImportAndStartingBalancesOpenNoImport() {
        for source in MoveSource.allCases {
            for step in MoveChecklist.steps(for: source) {
                switch step.kind {
                case .budgets:
                    XCTAssertFalse(step.comingSoon)
                    XCTAssertTrue(step.opensImport)
                    XCTAssertEqual(step.detail, MoveChecklist.budgetsDetail)
                    XCTAssertTrue(step.hints.contains { $0.name.hasPrefix("Budgets from") }, "the sheet hint always")
                    if source == .ynab { XCTAssertTrue(step.hints.contains { $0.name.hasPrefix("YNAB") }) }
                    if source == .monarch { XCTAssertTrue(step.hints.contains { $0.name.hasPrefix("Monarch") }) }
                case .startingBalances:
                    XCTAssertFalse(step.opensImport)
                    XCTAssertFalse(step.comingSoon)
                default:
                    XCTAssertTrue(step.opensImport, "\(source) \(step.kind)")
                    XCTAssertFalse(step.comingSoon)
                }
            }
        }
    }

    // MARK: Progress

    func testNothingImportedYet() {
        let checking = Account(name: "Checking", type: .checking)
        let typed = [txn(checking.id, date(2026, 11, 1), created: date(2026, 11, 1)),
                     txn(checking.id, date(2026, 11, 2), created: date(2026, 11, 2))]
        let p = MoveProgress.make(accounts: [checking], transactions: typed, valuations: [], lastImport: nil, accountMap: nil)
        XCTAssertNil(p.transactions)
        for kind in MoveStepKind.allCases {
            XCTAssertFalse(p.isDone(kind), "\(kind)")
            XCTAssertNil(p.line(kind, calendar: calendar, now: now), "\(kind)")
        }
    }

    func testImportedTransactionsAreRowsSharingTheImportTime() {
        let a = UUID()
        let time = date(2026, 11, 7)
        let rule = UUID()
        let rows = [txn(a, date(2021, 1, 4), created: time), txn(a, date(2026, 11, 3), created: time),
                    txn(a, date(2024, 5, 5), created: time),
                    // typed alone, and two recurring rows auto-created in one pass: not an import
                    txn(a, date(2026, 11, 5), created: date(2026, 11, 5)),
                    txn(a, date(2026, 10, 1), created: now, rule: rule), txn(a, date(2026, 11, 1), created: now, rule: rule)]
        XCTAssertEqual(MoveProgress.importedIds(rows), Set(rows.prefix(3).map(\.id)))
        let account = Account(id: a, name: "Joint Checking", type: .checking, openingBalance: 100)
        let p = MoveProgress.make(accounts: [account], transactions: rows, valuations: [],
                                  lastImport: undo(time, ["monarch", "monarchBalances"]), accountMap: nil)
        XCTAssertEqual(p.transactions?.count, 3)
        XCTAssertEqual(p.transactions?.sources, ["Monarch"])
        XCTAssertEqual(p.line(.transactions, calendar: calendar, now: now), "Transactions: 3 from Monarch, Jan 2021 – Nov 2026")
        XCTAssertTrue(p.isDone(.transactions))
        XCTAssertTrue(p.isDone(.balances), "a balances file picked with the transactions")
        XCTAssertEqual(p.line(.balances, calendar: calendar, now: now), "Balances: starting balances set by the last import")
        XCTAssertEqual(p.line(.startingBalances, calendar: calendar, now: now), "Every imported account has a starting balance")
    }

    func testSourcesFromTheUndoRecordAndRememberedAccounts() {
        let card = Account(name: "Chase card …1234", type: .creditCard)
        let checking = Account(name: "Checking", type: .checking)
        let older = date(2026, 6, 1), newer = date(2026, 10, 1), oldest = date(2026, 1, 1)
        let rows = [txn(card.id, date(2026, 5, 1), created: older), txn(card.id, date(2026, 5, 2), created: older),
                    txn(checking.id, date(2026, 9, 1), created: newer), txn(checking.id, date(2026, 9, 2), created: newer),
                    txn(checking.id, date(2025, 12, 1), created: oldest), txn(checking.id, date(2025, 12, 2), created: oldest)]
        let map = ImportAccountMap(entries: ["chaseCard:1234": card.id])
        let p = MoveProgress.make(accounts: [card, checking], transactions: rows, valuations: [],
                                  lastImport: undo(newer, ["wellsFargo"]), accountMap: map)
        XCTAssertEqual(p.transactions?.sources, ["Chase credit card", "Wells Fargo"])
        XCTAssertEqual(p.transactions?.hasUnknownSource, true)
        XCTAssertEqual(p.line(.transactions, calendar: calendar, now: now),
                       "Transactions: 6 from Chase credit card, Wells Fargo and other files, Dec 2025 – Sep 2026")
        // Nothing recorded at all: "imported"; one month: once.
        let one = MoveProgress.make(accounts: [checking], transactions: Array(rows.suffix(2)), valuations: [], lastImport: nil,
                                    accountMap: nil)
        XCTAssertEqual(one.line(.transactions, calendar: calendar, now: now), "Transactions: 2 imported, Dec 2025")
        XCTAssertEqual(MoveProgress.sourceName(formatId: "native"), "My Private Tally")
        XCTAssertEqual(MoveProgress.sourceName(formatId: "layout-0123456789abcdef"), "your own layout")
        XCTAssertNil(MoveProgress.sourceName(formatId: "monarchBalances"))
    }

    func testBalancesHistoryPositionsAndStartingBalances() {
        let fidelity = Account(name: "Brokerage", type: .investment, positionsImportKey: "fidelity:5678")
        let ira = Account(name: "Sam's IRA", type: .investment, positionsImportKey: "generic:9999")
        let monarchOnly = Account(name: "401k", type: .investment)
        let archived = Account(name: "Old", type: .investment, isArchived: true)
        let card = Account(name: "Card", type: .creditCard)
        let savings = Account(name: "Savings", type: .savings)
        let updated = Account(name: "Checking", type: .checking)
        let house = Account(name: "House", type: .property)
        let time = date(2026, 11, 7)
        let rows = [txn(card.id, date(2026, 10, 1), created: time), txn(savings.id, date(2026, 10, 1), created: time),
                    txn(updated.id, date(2026, 10, 1), created: time),
                    txn(house.id, date(2026, 10, 1), created: time)]
        let values = [
            Valuation(accountId: fidelity.id, date: date(2026, 10, 1), value: 1, sourceRaw: Valuation.positionsFileSource),
            Valuation(accountId: fidelity.id, date: date(2026, 11, 1), value: 2, sourceRaw: Valuation.positionsFileSource),
            Valuation(accountId: ira.id, date: date(2025, 12, 31), value: 3, sourceRaw: Valuation.positionsFileSource),
            Valuation(accountId: monarchOnly.id, date: date(2026, 1, 1), value: 4, sourceRaw: Valuation.valuesFileSource),
            Valuation(accountId: fidelity.id, date: date(2026, 1, 1), value: 5, sourceRaw: Valuation.valuesFileSource),
            Valuation(accountId: archived.id, date: date(2026, 1, 1), value: 6, sourceRaw: Valuation.valuesFileSource),
            Valuation(accountId: updated.id, date: date(2026, 11, 1), value: 7, sourceRaw: Valuation.balanceSource),
        ]
        let p = MoveProgress.make(accounts: [fidelity, ira, monarchOnly, archived, card, savings, updated, house],
                                  transactions: rows, valuations: values, lastImport: nil, accountMap: nil)
        XCTAssertEqual(p.balancesHistoryAccountIds, [fidelity.id, monarchOnly.id], "archived accounts left out")
        XCTAssertEqual(p.line(.balances, calendar: calendar, now: now), "Balances history: 2 accounts")
        XCTAssertEqual(p.line(.positions, calendar: calendar, now: now),
                       "Positions: Fidelity …5678 as of Nov 1; Sam's IRA as of Dec 31, 2025")
        XCTAssertEqual(p.noStartingBalance, [card.id, savings.id], "a balance update or a property needs none")
        XCTAssertEqual(p.line(.startingBalances, calendar: calendar, now: now), "Accounts with no starting balance: 2 — set them")
        XCTAssertFalse(p.isDone(.startingBalances))
        XCTAssertTrue(p.isDone(.positions))
        XCTAssertTrue(p.isDone(.balances))
        XCTAssertFalse(p.isDone(.budgets))
    }

    // MARK: Check my move

    func testBalanceDriftAfterTheLastImportedValue() {
        let brokerage = Account(name: "Fidelity", type: .investment)
        let ira = Account(name: "IRA", type: .investment)
        let manual = Account(name: "HSA", type: .investment)
        let checking = Account(name: "Checking", type: .checking, openingBalance: 500)
        let values = [
            Valuation(accountId: brokerage.id, date: date(2026, 11, 1), value: 50_000, sourceRaw: Valuation.valuesFileSource),
            Valuation(accountId: ira.id, date: date(2026, 11, 1), value: 9_000, sourceRaw: Valuation.positionsFileSource),
            Valuation(accountId: manual.id, date: date(2026, 10, 1), value: 100, sourceRaw: Valuation.valuesFileSource),
            Valuation(accountId: manual.id, date: date(2026, 11, 2), value: 300, sourceRaw: Valuation.manualSource),
        ]
        let rows = [
            // Two contributions after the imported value: the balance today is $2,100 more.
            txn(checking.id, date(2026, 11, 3), 2_000, type: .transfer, to: brokerage.id, created: date(2026, 11, 3)),
            txn(brokerage.id, date(2026, 11, 4), 100, type: .income, created: date(2026, 11, 4)),
            // On the imported day itself: inside the value.
            txn(ira.id, date(2026, 11, 1), 50, type: .income, created: date(2026, 11, 1)),
            txn(manual.id, date(2026, 11, 5), 20, type: .income, created: date(2026, 11, 5)),
        ]
        let check = MoveCheck.make(accounts: [brokerage, ira, manual, checking], transactions: rows, valuations: values,
                                   calendar: calendar, now: now)
        XCTAssertEqual(check.balances.map(\.accountName), ["Fidelity"], "IRA matches; HSA's anchor is a typed value")
        let drift = try! XCTUnwrap(check.balances.first)
        XCTAssertEqual(drift.imported, 50_000)
        XCTAssertEqual(drift.today, 52_100)
        XCTAssertEqual(drift.difference, 2_100)
        XCTAssertEqual(drift.rowsAfter, 2)
        XCTAssertEqual(drift.importedDay, date(2026, 11, 1))
    }

    func testGapsAreEmptyMonthsInsideTheImportedRange() {
        let card = Account(name: "Card", type: .creditCard)
        let brokerage = Account(name: "Brokerage", type: .investment)
        let checking = Account(name: "Checking", type: .checking)
        let time = date(2026, 11, 7)
        let rows = [
            txn(card.id, date(2025, 1, 15), created: time), txn(card.id, date(2025, 2, 3), created: time),
            txn(card.id, date(2025, 6, 30), created: time),
            // March is covered by a typed row; April and May are empty.
            txn(card.id, date(2025, 3, 9), created: date(2025, 3, 9)),
            // A transfer INTO the card counts for it (a payment).
            txn(checking.id, date(2025, 5, 2), 100, type: .transfer, to: card.id, created: time),
            txn(brokerage.id, date(2025, 1, 1), created: time), txn(brokerage.id, date(2025, 12, 1), created: time),
            // Typed rows outside the imported range don't widen it.
            txn(card.id, date(2026, 10, 1), created: date(2026, 10, 1)),
        ]
        let check = MoveCheck.make(accounts: [card, brokerage, checking], transactions: rows, valuations: [],
                                   calendar: calendar, now: now)
        XCTAssertEqual(check.gaps.map(\.accountName), ["Card"], "investments may go quiet; checking has one month")
        XCTAssertEqual(check.gaps.first?.months, [date(2025, 4, 1).startOfMonth(calendar)])
        XCTAssertEqual(MoveCheck.monthsText([date(2023, 3, 1), date(2024, 7, 1)], calendar: calendar), "Mar 2023, Jul 2024")
        let many = (1...6).map { date(2024, $0, 1) }
        XCTAssertEqual(MoveCheck.monthsText(many, calendar: calendar), "Jan 2024, Feb 2024, Mar 2024, Apr 2024 and 2 more")
    }

    func testLookAlikesAcrossFilesOrTypedButNotWithinOneFile() {
        let card = Account(name: "Chase card", type: .creditCard)
        let joint = Account(name: "Joint", type: .checking)
        let monarch = date(2026, 11, 1), chase = date(2026, 11, 2)
        let rows = [
            // Same purchase from Monarch and from the Chase download.
            txn(card.id, date(2026, 10, 3), TestSupport.dec("5.75"), merchant: "Starbucks", created: monarch),
            txn(card.id, date(2026, 10, 3), TestSupport.dec("5.75"), merchant: "STARBUCKS ", created: chase),
            // Two equal coffees in one file: two coffees.
            txn(card.id, date(2026, 10, 4), 4, merchant: "Cafe", created: monarch),
            txn(card.id, date(2026, 10, 4), 4, merchant: "Cafe", created: monarch),
            // Typed by hand and imported (another account).
            txn(joint.id, date(2026, 9, 1), 1_200, merchant: "Landlord", created: date(2026, 9, 1)),
            txn(card.id, date(2026, 9, 1), 1_200, merchant: "Landlord", created: chase),
            txn(card.id, date(2026, 9, 2), 1, merchant: "Filler", created: chase),
            // Two typed by hand: the entry form's own warning, not the move's.
            txn(joint.id, date(2026, 8, 1), 9, merchant: "Gas", created: date(2026, 8, 1)),
            txn(joint.id, date(2026, 8, 1), 9, merchant: "Gas", created: date(2026, 8, 2)),
            // Transfers are never look-alikes (DuplicateFinder).
            txn(joint.id, date(2026, 7, 1), 50, merchant: "Move", type: .transfer, to: card.id, created: monarch),
            txn(joint.id, date(2026, 7, 1), 50, merchant: "Move", type: .transfer, to: card.id, created: chase),
        ]
        let check = MoveCheck.make(accounts: [card, joint], transactions: rows, valuations: [], calendar: calendar, now: now)
        XCTAssertEqual(check.lookAlikes.map(\.merchant), ["Starbucks", "Landlord"], "newest first")
        XCTAssertEqual(check.lookAlikes[0].transactionIds, [rows[0].id, rows[1].id])
        XCTAssertEqual(check.lookAlikes[1].accountNames, ["Joint", "Chase card"])
        XCTAssertFalse(check.isClear)
        XCTAssertTrue(MoveCheck.make(accounts: [], transactions: [], valuations: [], calendar: calendar, now: now).isClear)
    }

    /// The look-alike key is DuplicateFinder's own rule: equal keys ⇔ `matches` pairs them.
    func testDuplicateKeyAgreesWithMatches() {
        let a = UUID()
        let base = txn(a, date(2026, 10, 3), TestSupport.dec("12.76"), merchant: "Shell", created: now)
        let others = [
            txn(a, TestSupport.date(2026, 10, 3, 22), TestSupport.dec("12.7599999999999998"), merchant: " shell", created: now),
            txn(a, date(2026, 10, 3), TestSupport.dec("12.77"), merchant: "Shell", created: now),
            txn(a, date(2026, 10, 4), TestSupport.dec("12.76"), merchant: "Shell", created: now),
            txn(a, date(2026, 10, 3), TestSupport.dec("12.76"), merchant: "Shell", type: .income, created: now),
            txn(a, date(2026, 10, 3), TestSupport.dec("12.76"), merchant: "Chevron", created: now),
        ]
        for other in others {
            let matched = !DuplicateFinder.matches(amount: other.amount, merchant: other.merchant, date: other.date,
                                                   type: other.type, in: [base], calendar: calendar).isEmpty
            let sameKey = DuplicateFinder.key(of: other, calendar: calendar) == DuplicateFinder.key(of: base, calendar: calendar)
            XCTAssertEqual(matched, sameKey, "\(other.merchant) \(other.amount) \(other.date)")
        }
        XCTAssertNil(DuplicateFinder.key(of: txn(a, now, merchant: " ", created: now), calendar: calendar))
        XCTAssertNil(DuplicateFinder.key(of: txn(a, now, type: .transfer, to: UUID(), created: now), calendar: calendar))
    }
}

private extension Date {
    func startOfMonth(_ calendar: Calendar) -> Date { calendar.dateInterval(of: .month, for: self)!.start }
}
