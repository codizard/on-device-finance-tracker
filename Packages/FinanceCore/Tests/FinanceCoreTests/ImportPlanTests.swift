import XCTest
@testable import FinanceCore

/// IMP-21 transfer pairing.
final class TransferMatcherTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID()

    func testPairsOppositeSignsSameCentsDifferentAccounts() {
        let pairs = TransferMatcher.pair([(-500, 10, a), (500, 11, b), (-250, 12, a), (250, 12, c), (-75, 20, a)])
        XCTAssertEqual(pairs.map { [$0.0, $0.1] }, [[0, 1], [2, 3]])
    }

    func testSameAccountIsNeverAPair() {
        XCTAssertTrue(TransferMatcher.pair([(-500, 10, a), (500, 10, a)]).isEmpty)
    }

    func testFourDaysPairFiveDaysDont() {
        XCTAssertEqual(TransferMatcher.pair([(-10, 0, a), (10, 4, b)]).count, 1)
        XCTAssertEqual(TransferMatcher.pair([(-10, 0, a), (10, 5, b)]).count, 0)
    }

    func testClosestDateFirst() {
        // The out-row at day 0 has ins at day 3 and day 1: day 1 wins; the day-3 one stays unpaired.
        let pairs = TransferMatcher.pair([(-10, 0, a), (10, 3, b), (10, 1, c)])
        XCTAssertEqual(pairs.map { [$0.0, $0.1] }, [[0, 2]])
    }

    /// Two equally good partners: the row stays unpaired (never one picked).
    func testNearTieStaysUnpaired() {
        XCTAssertTrue(TransferMatcher.pair([(-10, 5, a), (10, 4, b), (10, 6, c)]).isEmpty)
        // …and the cents must match exactly.
        XCTAssertTrue(TransferMatcher.pair([(-10, 5, a), (TestSupport.dec("10.01"), 5, b)]).isEmpty)
    }

    func testIdenticalSameDayTransfersPairInFileOrder() {
        let a = UUID(), b = UUID()
        // Two identical $50 transfers A → B on one day: interchangeable partners, both pair, in file order.
        let pairs = TransferMatcher.pair([(-50, 3, a), (-50, 3, a), (50, 3, b), (50, 3, b)])
        XCTAssertEqual(pairs.map { [$0.0, $0.1] }, [[0, 2], [1, 3]])
    }

}

/// IMP-7, -8, -10, -15, -22, -24…27, -29 and IMP-GR-4/-10/-11 through `ImportPlan`.
final class ImportPlanTests: XCTestCase {
    typealias F = ImportFixtures
    let empty = ImportExisting(accounts: [], categories: [], transactions: [])

    func mintText() throws -> String { String(decoding: try F.data("mint.csv"), as: UTF8.self) }

    // MARK: Counts, transfers, categories (IMP-21, -22, -27)

    func testMintPlanAddsRowsPairsTransfersAndCountsWhatIsLeftOut() throws {
        let plan = F.plan(try mintText(), .mint)
        XCTAssertEqual(plan.fileAccounts.map(\.name), ["Chase Sapphire", "Chase College Checking", "Ally Savings"])
        XCTAssertEqual(plan.fileAccounts.map(\.guessedType), [.creditCard, .checking, .savings],
                       "card payments into an account make it a credit card")
        XCTAssertEqual(plan.newAccounts.count, 3)
        XCTAssertEqual(plan.transactions.count, 8)
        XCTAssertEqual(plan.summary.transferCount, 2)
        XCTAssertEqual(plan.summary.spending, F.dec("174.12"))
        XCTAssertEqual(plan.summary.income, 3200)
        XCTAssertEqual(plan.summary.transactionCount, plan.transactions.count)
        XCTAssertEqual(plan.summary.firstDay.map(TestSupport.ymd), "2025-09-02")
        XCTAssertEqual(plan.summary.lastDay.map(TestSupport.ymd), "2025-09-15")
        // The card payment pair: one transfer, checking → card, the earlier date, the money-out row's text.
        let names = Dictionary(plan.newAccounts.map { ($0.account.id, $0.account.name) }, uniquingKeysWith: { a, _ in a })
        let payment = try XCTUnwrap(plan.transactions.first { $0.type == .transfer && $0.amount == 500 })
        XCTAssertEqual(names[payment.accountId], "Chase College Checking")
        XCTAssertEqual(names[payment.toAccountId!], "Chase Sapphire")
        XCTAssertEqual(TestSupport.ymd(payment.date), "2025-09-10")
        XCTAssertEqual(payment.merchant, "Chase Card Payment")
        XCTAssertNil(payment.categoryId)
        // Spending and income exclude transfers: nothing counts twice.
        XCTAssertFalse(plan.transactions.contains { $0.type != .transfer && ($0.amount == 500 || $0.amount == 250) })
        // Venmo has no other side in the file: left out by default (IMP-22).
        XCTAssertEqual(plan.unpairedGroups.map(\.description), ["Venmo"])
        XCTAssertEqual(plan.unpairedGroups[0].leftOutCount, 1)
        XCTAssertEqual(plan.unreadable.count, 2)
        XCTAssertEqual(plan.notAddedCount, 3)
        // Categories as today: single names created as top-level ones, only for rows that are added.
        XCTAssertEqual(Set(plan.newCategories.map(\.name)), ["Coffee Shops", "Paycheck", "Gas & Fuel", "Groceries", "Home"])
        XCTAssertTrue(plan.newCategories.allSatisfy(\.isParent))
        // Splits are separate rows (IMP-16); within-file duplicates are kept (IMP-26).
        XCTAssertEqual(plan.transactions.filter { $0.merchant == "Costco" }.count, 2)
        XCTAssertEqual(plan.transactions.filter { $0.merchant == "Blue Bottle" }.count, 2)
        XCTAssertEqual(plan.accountIds, Set(plan.newAccounts.map(\.account.id)))
    }

    func testChoosingTheOtherAccountTurnsAnUnpairedGroupIntoTransfers() throws {
        let venmo = Account(name: "Venmo", type: .cash)
        let existing = ImportExisting(accounts: [venmo], categories: [], transactions: [])
        let plan = F.plan(try mintText(), .mint, existing: existing) { c, _ in c.unpairedAccounts["venmo"] = venmo.id }
        let t = try XCTUnwrap(plan.transactions.first { $0.merchant == "Venmo" })
        XCTAssertEqual(t.type, .transfer)
        XCTAssertEqual(t.toAccountId, venmo.id, "money out of checking goes to the chosen account")
        XCTAssertEqual(plan.unpairedGroups[0].leftOutCount, 0)
        XCTAssertEqual(plan.transactions.count, 9)
    }

    func testNativeFormatTransfersAndTwoLevelCategories() throws {
        let plan = F.plan(String(decoding: try F.data("native.csv"), as: UTF8.self), .native)
        XCTAssertEqual(plan.transactions.count, 4)
        XCTAssertEqual(Set(plan.newAccounts.map(\.account.name)), ["Checking", "Savings", "Visa Card"])
        XCTAssertEqual(plan.newAccounts.first { $0.account.name == "Visa Card" }?.account.type, .creditCard)
        XCTAssertEqual(plan.transactions.filter { $0.type == .transfer }.count, 1)
        XCTAssertEqual(Set(plan.newCategories.map(\.name)), ["Food", "Coffee", "Income", "Salary", "Shopping", "Electronics"])
        XCTAssertEqual(plan.transactions.first { $0.merchant == "Apple" }?.tags, ["gift", "tech"])
        XCTAssertFalse(plan.flagsEveryRow, "this app's own format is verified")
        XCTAssertTrue(plan.transactions.allSatisfy { !$0.needsReview })
    }

    // MARK: Never twice (IMP-24, IMP-GR-4)

    func testSameFileTwiceAddsNothing() throws {
        let first = F.plan(try mintText(), .mint)
        let after = F.applied(first, to: empty)
        let second = F.plan(try mintText(), .mint, existing: after)
        XCTAssertEqual(second.transactions, [], "re-importing the same file adds 0")
        XCTAssertEqual(second.newAccounts.count, 0)
        XCTAssertEqual(second.newCategories.count, 0)
        XCTAssertEqual(second.alreadyThere.count, 8)
        XCTAssertFalse(second.canImport)
    }

    func testOverlappingFileAddsOnlyTheNewRows() throws {
        let first = F.plan(try mintText(), .mint)
        let after = F.applied(first, to: empty)
        let header = try mintText().components(separatedBy: "\r\n")[0]
        let overlap = header + "\n" + """
        "9/15/2025","Costco","COSTCO WHSE #0123","80.00","debit","Groceries","Chase Sapphire","",""
        "9/25/2025","Netflix","NETFLIX.COM","15.49","debit","Entertainment","Chase Sapphire","",""
        """
        let plan = F.plan(overlap, .mint, existing: after)
        XCTAssertEqual(plan.transactions.map(\.merchant), ["Netflix"])
        XCTAssertEqual(plan.alreadyThere.map(\.description), ["Costco"])
    }

    /// Multisets: two identical coffees in the file and one in the app → 1 added.
    func testMultisetDuplicates() {
        let card = Account(name: "Card", type: .creditCard)
        let saved = Transaction(date: F.day(2025, 9, 2), amount: F.dec("4.50"), type: .expense, merchant: "blue  bottle",
                                accountId: card.id)
        let existing = ImportExisting(accounts: [card], categories: [], transactions: [saved])
        let plan = F.plan("""
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-02,Blue Bottle,,Card,,,-4.50,
        2025-09-02,Blue Bottle,,Card,,,-4.50,
        2025-09-02,Blue Bottle,,Card,,,4.50,
        """, .monarch, existing: existing)
        XCTAssertEqual(plan.alreadyThere.map(\.line), [2])
        XCTAssertEqual(plan.transactions.map(\.type), [.expense, .income], "the refund is not a duplicate of the purchase")
    }

    /// IMP-GR-10: a sample row identical to a file row is never a match.
    func testSampleRowsAreNeverMatched() {
        let card = Account(name: "Card", type: .creditCard)
        let sample = Transaction(date: F.day(2025, 9, 2), amount: F.dec("4.50"), type: .expense, merchant: "Blue Bottle", accountId: card.id)
        let near = Transaction(date: F.day(2025, 9, 3), amount: F.dec("4.50"), type: .expense, merchant: "Other", accountId: card.id)
        let existing = ImportExisting(accounts: [card], categories: [], transactions: [sample, near],
                                      sampleTransactionIds: [sample.id, near.id])
        let plan = F.plan("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2025-09-02,Blue Bottle,,Card,,,-4.50,\n",
                          .monarch, existing: existing)
        XCTAssertEqual(plan.transactions.count, 1)
        XCTAssertEqual(plan.alreadyThere, [])
        XCTAssertEqual(plan.lookAlikes, [])
    }

    // MARK: Look-alikes (IMP-25)

    func testLookAlikesWithinThreeDaysOneToOneClosestFirst() {
        let card = Account(name: "Card", type: .creditCard)
        let typed = Transaction(date: F.day(2025, 9, 5), amount: F.dec("4.50"), type: .expense, merchant: "Coffee", accountId: card.id)
        let far = Transaction(date: F.day(2025, 9, 20), amount: F.dec("9.00"), type: .expense, merchant: "Lunch", accountId: card.id)
        let existing = ImportExisting(accounts: [card], categories: [], transactions: [typed, far])
        let text = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-02,BLUE BOTTLE #12,,Card,,,-4.50,
        2025-09-04,BLUE BOTTLE #12,,Card,,,-4.50,
        2025-09-24,LUNCH PLACE,,Card,,,-9.00,
        """
        let plan = F.plan(text, .monarch, existing: existing)
        // Sep 4 is closer to Sep 5 than Sep 2: it is the look-alike; Sep 2 is added. Sep 24 is 4 days away.
        XCTAssertEqual(plan.lookAlikes.map(\.line), [3])
        XCTAssertEqual(plan.lookAlikes[0].saved.id, typed.id)
        XCTAssertFalse(plan.lookAlikes[0].added)
        XCTAssertEqual(plan.transactions.map(\.merchant), ["BLUE BOTTLE #12", "LUNCH PLACE"])
        XCTAssertTrue(plan.transactions.allSatisfy(\.needsReview), "Monarch is a best known layout: every row flagged")

        // Three days is still a look-alike.
        let edge = F.plan("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2025-09-02,X,,Card,,,-4.50,\n", .monarch, existing: existing)
        XCTAssertEqual(edge.lookAlikes.count, 1)

        // "Add anyway" adds exactly that row, flagged for review, and the saved row is untouched (IMP-GR-17).
        let added = F.plan(text, .monarch, existing: existing, flagsEveryRow: false) { c, _ in c.addAnyway = [3] }
        XCTAssertEqual(added.transactions.count, 3)
        XCTAssertEqual(added.transactions.filter(\.needsReview).map(\.date).map(TestSupport.ymd), ["2025-09-04"])
        XCTAssertEqual(added.lookAlikes.map(\.added), [true])
        XCTAssertFalse(added.transactions.contains { $0.id == typed.id })
    }

    func testLookAlikeTieMatchesOnlyOneSavedRow() {
        let card = Account(name: "Card", type: .creditCard)
        let s1 = Transaction(date: F.day(2025, 9, 1), amount: 10, type: .expense, merchant: "A", accountId: card.id)
        let s2 = Transaction(date: F.day(2025, 9, 3), amount: 10, type: .expense, merchant: "B", accountId: card.id)
        let existing = ImportExisting(accounts: [card], categories: [], transactions: [s1, s2])
        let plan = F.plan("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2025-09-02,C,,Card,,,-10,\n",
                          .monarch, existing: existing)
        XCTAssertEqual(plan.lookAlikes.count, 1)
        XCTAssertEqual(plan.lookAlikes[0].saved.id, s1.id, "ties: the earlier saved row, deterministically")
        XCTAssertEqual(plan.transactions, [])
    }

    // MARK: Accounts (IMP-7, -8, -10)

    func testOnlyAUniqueActiveNameMatches() throws {
        let active = Account(name: "chase  sapphire", type: .creditCard)
        let archived = Account(name: "Chase Sapphire", type: .creditCard, isArchived: true)
        let checking = Account(name: "CHASE COLLEGE CHECKING", type: .checking)
        let oldSavings = Account(name: "Ally Savings", type: .savings, isArchived: true)
        let existing = ImportExisting(accounts: [active, archived, checking, oldSavings], categories: [], transactions: [])
        let accounts = ImportPlan.fileAccounts(rows: F.parse(try mintText(), .mint).rows, existing: existing)
        XCTAssertNil(accounts[0].match)
        XCTAssertEqual(accounts[0].note, "More than one account is named Chase Sapphire.")
        XCTAssertEqual(accounts[1].match, checking.id)
        XCTAssertNil(accounts[2].match, "an archived account is never revived")
        XCTAssertNotNil(accounts[2].note)
        let choices = ImportPlan.defaultChoices(fileAccounts: accounts)
        XCTAssertEqual(choices.targets[accounts[0].id], .new)
        XCTAssertEqual(choices.targets[accounts[1].id], .existing(checking.id))
    }

    func testSkipAccountAndTwoIntoOneWarning() throws {
        let checking = Account(name: "Checking", type: .checking)
        let existing = ImportExisting(accounts: [checking], categories: [], transactions: [])
        let skipped = F.plan(try mintText(), .mint, existing: existing) { c, fa in c.targets[fa[0].id] = .skip }
        XCTAssertEqual(skipped.skippedAccountRows.count, 6, "Chase Sapphire's 6 rows (incl. its card payment) are left out")
        XCTAssertFalse(skipped.transactions.contains { $0.merchant == "Blue Bottle" })
        XCTAssertEqual(skipped.newCategories.map(\.name), ["Paycheck"], "no category is created for rows that aren't added")
        XCTAssertEqual(skipped.unpairedGroups.map(\.description).sorted(), ["Chase Card Payment", "Venmo"],
                       "without its card, the payment has no other side")

        let both = F.plan(try mintText(), .mint, existing: existing) { c, fa in
            c.targets[fa[1].id] = .existing(checking.id)
            c.targets[fa[2].id] = .existing(checking.id)
        }
        XCTAssertEqual(both.warnings, ["Both Chase College Checking and Ally Savings go into Checking."])
        XCTAssertFalse(both.transactions.contains { $0.amount == 250 },
                       "a transfer whose two sides go into one account is not a pair (IMP-21)")
        XCTAssertEqual(both.unpairedGroups.count, 3)
    }

    func testOwnerOnlyFromEvidence() throws {
        let text = String(decoding: try F.data("monarch-owner.csv"), as: UTF8.self)
        let rows = F.parse(text, .monarch).rows
        let household = ImportExisting(accounts: [], categories: [], transactions: [], partnerName: "Priya")
        XCTAssertTrue(household.isHousehold)
        XCTAssertEqual(ImportPlan.fileAccounts(rows: rows, existing: household).map(\.guessedOwner), [.partner, .me])
        let alone = ImportExisting(accounts: [], categories: [], transactions: [])
        XCTAssertFalse(alone.isHousehold)
        XCTAssertEqual(ImportPlan.fileAccounts(rows: rows, existing: alone).map(\.guessedOwner), [.me, .me])
    }

    /// IMP-10: opening = today's balance − Σ inserted signed amounts (cards: what you owe, stored negative).
    func testNewAccountOpeningBalanceArithmetic() throws {
        let plan = F.plan(try mintText(), .mint) { c, fa in
            c.newAccounts[fa[1].id]?.balanceToday = 5000          // checking
            c.newAccounts[fa[0].id]?.balanceToday = 300           // the card: "What you owe today"
        }
        let byName = Dictionary(plan.newAccounts.map { ($0.account.name, $0) }, uniquingKeysWith: { a, _ in a })
        // Checking: +3200 − 500 (card payment) − 250 (savings) = 2450 → 5000 − 2450.
        XCTAssertEqual(byName["Chase College Checking"]?.account.openingBalance, 2550)
        // Card: −4.50 −4.50 −45.12 −80 −40 +500 = 325.88 → −300 − 325.88.
        XCTAssertEqual(byName["Chase Sapphire"]?.account.openingBalance, F.dec("-625.88"))
        XCTAssertEqual(byName["Chase Sapphire"]?.balanceToday, -300)
        XCTAssertEqual(byName["Ally Savings"]?.account.openingBalance, 0, "not set: 0")
        XCTAssertNil(byName["Ally Savings"]?.balanceToday)
        // The balance the app will show = what the user typed.
        let checking = byName["Chase College Checking"]!.account
        XCTAssertEqual(Balances.balance(of: checking, transactions: plan.transactions, valuations: [], calendar: F.calendar), 5000)
    }

    // MARK: Keep today's balance (IMP-15, IMP-GR-6)

    func keepFixture() -> (ImportExisting, Account, String) {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 1000, createdAt: F.day(2025, 10, 1))
        let brokerage = Account(name: "Brokerage", type: .investment, createdAt: F.day(2025, 10, 1))
        let coffee = Transaction(date: F.day(2025, 10, 3), amount: F.dec("4.50"), type: .expense, merchant: "Coffee", accountId: checking.id)
        let tea = Transaction(date: F.day(2025, 10, 4), amount: F.dec("4.50"), type: .expense, merchant: "Tea", accountId: checking.id)
        let existing = ImportExisting(accounts: [checking, brokerage], categories: [], transactions: [coffee, tea])
        let text = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-01,Employer,Paychecks,Checking,,,3200,
        2025-10-01,Blue Bottle,,Checking,,,-4.50,
        2025-09-15,Venmo,Transfer,Checking,,,-75,
        2025-10-03,Coffee,,Checking,,,-4.50,
        2025-10-05,Grocer,,Checking,,,-20,
        2025-09-10,Interest,,Old Savings,,,1,
        2025-09-02,Dividend,,Brokerage,,,50,
        """
        return (existing, checking, text)
    }

    /// Σ only over inserted rows dated before the account's start: the look-alike (Oct 1), the
    /// left-out transfer, the duplicate (Oct 3) and the skipped account's row are not in it.
    func testKeepTodaysBalanceSumsOnlyInsertedEarlierRows() {
        let (existing, checking, text) = keepFixture()
        let plan = F.plan(text, .monarch, existing: existing) { c, fa in c.targets[fa.first { $0.name == "Old Savings" }!.id] = .skip }
        XCTAssertEqual(plan.lookAlikes.map(\.file.description), ["Blue Bottle"])
        XCTAssertEqual(plan.alreadyThere.map(\.description), ["Coffee"])
        XCTAssertEqual(plan.balanceLines.count, 1, "never for investment accounts")
        let line = plan.balanceLines[0]
        XCTAssertEqual(line.accountId, checking.id)
        XCTAssertEqual(line.earlierRowCount, 1)
        XCTAssertEqual(line.before, 991)
        XCTAssertEqual(line.after, 971, "today's balance changes only by the later row (Grocer −20)")
        XCTAssertEqual(line.afterWithoutKeep, 4171)
        XCTAssertTrue(line.keep, "on by default (§15)")
        XCTAssertEqual(plan.openingBalanceChanges, [ImportPlan.OpeningBalanceChange(accountId: checking.id, from: 1000, to: -2200,
                                                                                     cutoff: F.calendar.startOfDay(for: F.day(2025, 10, 3)))])
        // Check with the real balance formula.
        var after = F.applied(plan, to: existing)
        after.accounts = after.accounts.filter { $0.id == checking.id }
        XCTAssertEqual(Balances.balance(of: after.accounts[0], transactions: after.transactions, valuations: [], calendar: F.calendar), 971)
    }

    func testKeepTodaysBalanceOffChangesNothing() {
        let (existing, checking, text) = keepFixture()
        let plan = F.plan(text, .monarch, existing: existing) { c, _ in c.keepTodaysBalance[checking.id] = false }
        XCTAssertEqual(plan.openingBalanceChanges, [])
        XCTAssertEqual(plan.balanceLines.first?.keep, false)
        XCTAssertEqual(plan.balanceLines.first?.after, 4171)
        XCTAssertEqual(plan.balanceLines.first?.openingAfter, 1000)
    }

    /// Never for accounts this import creates (their balance is IMP-10's) — no line, no change.
    func testKeepTodaysBalanceNeverForCreatedAccounts() throws {
        let plan = F.plan(try mintText(), .mint)
        XCTAssertEqual(plan.balanceLines, [])
        XCTAssertEqual(plan.openingBalanceChanges, [])
    }

    /// ACC-37 (N7): "What you owe today" stores −owe exactly; a typed negative is a credit (+), never
    /// −abs(owe) as I1a did.
    func testOweTypedNegativeIsACredit() throws {
        let plan = F.plan(try mintText(), .mint) { c, fa in c.newAccounts[fa[0].id]?.balanceToday = F.dec("-25") }
        let card = try XCTUnwrap(plan.newAccounts.first { $0.account.name == "Chase Sapphire" })
        XCTAssertEqual(card.balanceToday, 25, "owing −$25.00 is a $25.00 credit")
        XCTAssertEqual(card.account.openingBalance, F.dec("25") - F.dec("325.88"))
        XCTAssertEqual(Balances.balance(of: card.account, transactions: plan.transactions, valuations: [], calendar: F.calendar), 25)
    }

    /// ACC-17 / ACC-GR-13 (N9): Keep today's balance is neither offered nor applied for an account
    /// with a balance update ("anchored") — its balance follows the update, so moving the opening
    /// balance would only rewrite the past. Lead decision (safest): ANY balance update anchors, also
    /// one dated before every imported row. A value-family point on a checking account (unused)
    /// doesn't anchor: offered as today. The preview says which rows don't change today's balance.
    func testKeepTodaysBalanceNeverForAnchoredAccounts() throws {
        let (base, checking, text) = keepFixture()
        func update(_ y: Int, _ m: Int, _ d: Int, _ value: Decimal, source: String = Valuation.balanceSource) -> Valuation {
            Valuation(accountId: checking.id, date: F.day(y, m, d), value: value, sourceRaw: source,
                      createdAt: F.day(y, m, d), updatedAt: F.day(y, m, d))
        }
        for (label, points) in [("update after the rows", [update(2025, 10, 10, 777)]),
                                ("update before every row", [update(2025, 8, 1, 50)])] {
            var existing = base
            existing.valuations = points
            let plan = F.plan(text, .monarch, existing: existing) { c, fa in
                c.targets[fa.first { $0.name == "Old Savings" }!.id] = .skip
                c.keepTodaysBalance[checking.id] = true      // even when "on" was chosen before
            }
            XCTAssertEqual(plan.balanceLines, [], "\(label): not offered")
            XCTAssertEqual(plan.openingBalanceChanges, [], "\(label): not applied")
            let line = try XCTUnwrap(plan.anchoredLines.first, label)
            XCTAssertEqual(line.accountId, checking.id)
            XCTAssertEqual(plan.anchoredLines.count, 1)
            let after = F.applied(plan, to: existing)
            XCTAssertEqual(after.accounts.first { $0.id == checking.id }?.openingBalance, 1000, "\(label): opening untouched")
            if label == "update after the rows" {
                XCTAssertEqual(line.rowsBefore, 2, "Employer Sep 1 and Grocer Oct 5 are inside the Oct 10 update")
                XCTAssertEqual(line.rowsAfter, 0)
                XCTAssertEqual(Balances.balance(of: checking, transactions: after.transactions, valuations: points,
                                                calendar: F.calendar), 777, "today's balance doesn't move")
            } else {
                XCTAssertEqual(line.rowsBefore, 0)
                XCTAssertEqual(line.rowsAfter, 2)
            }
        }
        // A stale VALUE on the checking account is not a balance update: offered as today.
        var stale = base
        stale.valuations = [update(2025, 10, 10, 50_000, source: Valuation.manualSource)]
        let offered = F.plan(text, .monarch, existing: stale) { c, fa in c.targets[fa.first { $0.name == "Old Savings" }!.id] = .skip }
        XCTAssertEqual(offered.balanceLines.count, 1)
        XCTAssertEqual(offered.anchoredLines, [])
        XCTAssertEqual(offered.openingBalanceChanges.map(\.to), [-2200])
        // The stale-preview fingerprint sees a new balance update.
        var changed = base
        changed.valuations = [update(2025, 10, 10, 777)]
        XCTAssertNotEqual(base.fingerprint, changed.fingerprint)
    }

    // MARK: Review flags (IMP-29)

    func testReviewFlags() throws {
        XCTAssertTrue(F.plan(try mintText(), .mint).transactions.allSatisfy(\.needsReview), "unverified format: every row")
        XCTAssertTrue(F.plan(try mintText(), .mint, flagsEveryRow: false).transactions.allSatisfy { !$0.needsReview },
                      "a verified Mint layout with every category created: 0 flagged")
        XCTAssertFalse(ImportFormat.mint.isVerified)
        XCTAssertFalse(ImportFormat.monarch.isVerified)
        XCTAssertTrue(ImportFormat.native.isVerified)
    }

    // MARK: Exact amounts (IMP-GR-11)

    func testOpeningBalanceArithmeticIsExact() {
        var text = "Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n"
        for i in 1...10 { text += "2025-09-\(String(format: "%02d", i)),Row\(i),,Wallet,,,-0.10,\n" }
        let plan = F.plan(text, .monarch) { c, fa in c.newAccounts[fa[0].id]?.balanceToday = F.dec("0.30") }
        XCTAssertEqual(plan.newAccounts[0].account.openingBalance, F.dec("1.30"))
        XCTAssertEqual(plan.summary.spending, 1)
    }

    // MARK: Review fixes (2026-10-18)

    /// Blocking 1: the importer before I1a saved a transfer as an expense on one account and an
    /// income on the other. Re-importing the same file adds nothing — not a new transfer.
    func testLegacyImportedTransferRowsAreAlreadyThere() {
        let checking = Account(name: "Checking", type: .checking)
        let savings = Account(name: "Savings", type: .savings)
        let old = [
            Transaction(date: F.day(2026, 9, 1), amount: 500, type: .expense, merchant: "Transfer to Savings", accountId: checking.id),
            Transaction(date: F.day(2026, 9, 1), amount: 500, type: .income, merchant: "Transfer from Checking", accountId: savings.id),
            Transaction(date: F.day(2026, 9, 2), amount: F.dec("4.5"), type: .expense, merchant: "Blue Bottle", accountId: checking.id),
        ]
        let existing = ImportExisting(accounts: [checking, savings], categories: [], transactions: old)
        let text = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2026-09-01,Transfer to Savings,Transfer,Checking,,,-500.00,
        2026-09-01,Transfer from Checking,Transfer,Savings,,,500.00,
        2026-09-02,Blue Bottle,Coffee Shops,Checking,,,-4.50,
        """
        let plan = F.plan(text, .monarch, existing: existing)
        XCTAssertEqual(plan.transactions, [], "nothing twice")
        XCTAssertEqual(plan.alreadyThere.map(\.line), [2, 3, 4])
        XCTAssertEqual(plan.unpairedGroups, [])

        // Only one side saved: that side is already there; the other is an unpaired group, left out.
        let oneSide = ImportExisting(accounts: [checking, savings], categories: [], transactions: [old[0]])
        let half = F.plan(text, .monarch, existing: oneSide)
        XCTAssertEqual(half.alreadyThere.map(\.line), [2])
        XCTAssertEqual(half.unpairedGroups.map(\.description), ["Transfer from Checking"])
        XCTAssertEqual(half.unpairedGroups.first?.leftOutCount, 1)
        XCTAssertFalse(half.transactions.contains { $0.amount == 500 }, "no transfer, no income added")
    }

    /// A transfer B → A on the same day and amount as a saved A → B one is a different transfer.
    func testReverseTransferIsNotADuplicate() {
        let a = Account(name: "A", type: .checking), b = Account(name: "B", type: .savings)
        let saved = Transaction(date: F.day(2025, 9, 1), amount: 100, type: .transfer, accountId: a.id, toAccountId: b.id)
        let existing = ImportExisting(accounts: [a, b], categories: [], transactions: [saved])
        let plan = F.plan("""
        date,type,amount,merchant,category,account,to_account,notes,tags
        2025-09-01,transfer,100,,,B,A,,
        2025-09-01,transfer,100,,,A,B,,
        """, .native, existing: existing)
        XCTAssertEqual(plan.transactions.map { [$0.accountId, $0.toAccountId!] }, [[b.id, a.id]], "B → A is added")
        XCTAssertEqual(plan.alreadyThere.map(\.line), [3], "A → B is already there")
    }

    /// Keep today's balance: the account's start is its first USER row; an older sample row doesn't move it.
    func testKeepTodaysBalanceStartIgnoresSampleRows() {
        let cash = Account(name: "Cash", type: .cash, openingBalance: 100, createdAt: F.day(2025, 10, 1))
        let user = Transaction(date: F.day(2025, 10, 5), amount: 1, type: .expense, merchant: "Mine", accountId: cash.id)
        let sample = Transaction(date: F.day(2025, 1, 1), amount: 2, type: .expense, merchant: "Sample", accountId: cash.id)
        let existing = ImportExisting(accounts: [cash], categories: [], transactions: [user, sample], sampleTransactionIds: [sample.id])
        let plan = F.plan("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2025-06-01,Old,,Cash,,,-10,\n",
                          .monarch, existing: existing)
        XCTAssertEqual(plan.balanceLines.first?.earlierRowCount, 1, "June is before the first user row (Oct 5), sample or not")
        XCTAssertEqual(plan.openingBalanceChanges.first?.to, 110)
    }

    /// Both groups of one transfer chosen (sides 6 days apart, too far to pair): ONE transfer, not two.
    func testMirroredChosenGroupsAddOneTransferEach() {
        let checking = Account(name: "Checking", type: .checking), card = Account(name: "Card", type: .creditCard)
        let existing = ImportExisting(accounts: [checking, card], categories: [], transactions: [])
        let text = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2025-09-01,Card autopay,Credit Card Payment,Checking,,,-200,
        2025-09-07,Payment thank you,Credit Card Payment,Card,,,200,
        2025-10-01,Card autopay,Credit Card Payment,Checking,,,-300,
        """
        let plan = F.plan(text, .monarch, existing: existing) { c, _ in
            c.unpairedAccounts["card autopay"] = card.id
            c.unpairedAccounts["payment thank you"] = checking.id
        }
        let transfers = plan.transactions.filter { $0.type == .transfer }
        XCTAssertEqual(transfers.map(\.amount), [200, 300], "200 once (both sides chosen), 300 from the one side")
        XCTAssertTrue(transfers.allSatisfy { $0.accountId == checking.id && $0.toAccountId == card.id })
        XCTAssertEqual(transfers.first.map { TestSupport.ymd($0.date) }, "2025-09-01")
        XCTAssertEqual(transfers.first?.merchant, "Card autopay", "the money-out row's text")
    }


    /// Blocking 2 (round 3): an old import saved this transfer's two sides under OTHER text (Mint
    /// wording, a Monarch file now): not added again — both halves are look-alikes, the saved rows
    /// untouched; "Add anyway" on both brings back the pair, flagged for review.
    func testLegacyTransferWithOtherTextIsALookAlike() {
        let checking = Account(name: "Checking", type: .checking)
        let savings = Account(name: "Savings", type: .savings)
        let old = [
            Transaction(date: F.day(2026, 9, 1), amount: 500, type: .expense, merchant: "ONLINE TRANSFER TO SAV", accountId: checking.id),
            Transaction(date: F.day(2026, 9, 2), amount: 500, type: .income, merchant: "ONLINE TRANSFER FROM CHK", accountId: savings.id),
        ]
        let existing = ImportExisting(accounts: [checking, savings], categories: [], transactions: old)
        let text = """
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2026-09-01,Transfer to Savings,Transfer,Checking,,,-500.00,
        2026-09-01,Transfer from Checking,Transfer,Savings,,,500.00,
        """
        let plan = F.plan(text, .monarch, existing: existing)
        XCTAssertEqual(plan.transactions, [], "no transfer added")
        XCTAssertEqual(plan.lookAlikes.map(\.line), [2, 3], "both halves listed")
        XCTAssertEqual(Set(plan.lookAlikes.map(\.saved)), Set(old), "the saved rows, byte-identical")
        XCTAssertEqual(plan.unpairedGroups, [])
        let both = F.plan(text, .monarch, existing: existing, flagsEveryRow: false) { c, _ in c.addAnyway = [2, 3] }
        XCTAssertEqual(both.transactions.map(\.type), [.transfer])
        XCTAssertTrue(both.transactions[0].needsReview)
    }

    /// Nit 4: two identical file pairs and ONE saved pair (old importer) → exactly one transfer added.
    func testLegacyPairsConsumedOneToOne() {
        let checking = Account(name: "Checking", type: .checking)
        let savings = Account(name: "Savings", type: .savings)
        let old = [
            Transaction(date: F.day(2026, 9, 1), amount: 50, type: .expense, merchant: "Transfer to Savings", accountId: checking.id),
            Transaction(date: F.day(2026, 9, 1), amount: 50, type: .income, merchant: "Transfer from Checking", accountId: savings.id),
        ]
        let existing = ImportExisting(accounts: [checking, savings], categories: [], transactions: old)
        let plan = F.plan("""
        Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags
        2026-09-01,Transfer to Savings,Transfer,Checking,,,-50.00,
        2026-09-01,Transfer from Checking,Transfer,Savings,,,50.00,
        2026-09-01,Transfer to Savings,Transfer,Checking,,,-50.00,
        2026-09-01,Transfer from Checking,Transfer,Savings,,,50.00,
        """, .monarch, existing: existing)
        XCTAssertEqual(plan.transactions.map(\.type), [.transfer], "one pair already there, the other added once")
        XCTAssertEqual(plan.alreadyThere.count, 2)
    }

    /// Nit 5: a saved expense with OTHER text on the same day and amount doesn't make a marked row
    /// "already in the app" — it is a look-alike (listed, Add anyway possible).
    func testOtherTextIsNotAlreadyThereButALookAlike() {
        let checking = Account(name: "Checking", type: .checking)
        let saved = Transaction(date: F.day(2026, 9, 1), amount: 75, type: .expense, merchant: "Rent share", accountId: checking.id)
        let existing = ImportExisting(accounts: [checking], categories: [], transactions: [saved])
        let plan = F.plan("Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags\n2026-09-01,Venmo,Transfer,Checking,,,-75,\n",
                          .monarch, existing: existing)
        XCTAssertEqual(plan.alreadyThere, [])
        XCTAssertEqual(plan.lookAlikes.map(\.saved.id), [saved.id])
        XCTAssertEqual(plan.unpairedGroups, [])
    }

}
