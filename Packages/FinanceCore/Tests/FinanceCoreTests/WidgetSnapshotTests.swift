import XCTest
@testable import FinanceCore

/// WIDGET1: the widget snapshot builder (pure). Locked → no amounts; sample label; month boundaries;
/// budgets, next bill, deep links and the file's version rule.
final class WidgetSnapshotTests: XCTestCase {
    private let cal: Calendar = {
        var c = TestSupport.calendar
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()
    private let checking = Account(name: "Checking", type: .checking, openingBalance: 1000)
    private let food = Category(name: "Food")
    private let fun = Category(name: "Fun")
    private let old = Category(name: "Old", isArchived: true)

    private func format(_ d: Decimal) -> String { "$\(d)" }

    private func expense(_ amount: String, _ date: Date, category: Category? = nil, review: Bool = false,
                         merchant: String = "Shop", notes: String = "") -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: .expense, categoryId: category?.id,
                    merchant: merchant, accountId: checking.id, notes: notes, needsReview: review)
    }

    private func input(_ transactions: [Transaction], budgets: [Budget] = [], rules: [RecurringRule] = [],
                       locked: Bool = false, sample: Bool = false, now: Date) -> WidgetSnapshotBuilder.Input {
        WidgetSnapshotBuilder.Input(transactions: transactions, accounts: [checking], categories: [food, fun, old],
                                    budgets: budgets, rules: rules, valuations: [], appLockEnabled: locked,
                                    hasSampleData: sample, now: now, calendar: cal, format: format)
    }

    private func richInput(locked: Bool, sample: Bool = false) -> WidgetSnapshotBuilder.Input {
        let now = TestSupport.date(2026, 11, 10, 12)
        let rent = RecurringRule(name: "Rent", amount: 1500, type: .expense, accountId: checking.id,
                                 merchant: "Landlord", frequency: .monthly, startDate: TestSupport.date(2026, 1, 15),
                                 mode: .remind, lastProcessedDate: TestSupport.date(2026, 10, 15))
        return input([expense("40", TestSupport.date(2026, 11, 2), category: food, review: true, notes: "secret"),
                      expense("25", TestSupport.date(2026, 10, 3), category: fun)],
                     budgets: [Budget(categoryId: food.id, monthlyLimit: 100)], rules: [rent],
                     locked: locked, sample: sample, now: now)
    }

    func testLockedSnapshotHoldsNoAmounts() throws {
        let snapshot = WidgetSnapshotBuilder.build(richInput(locked: true, sample: true))
        XCTAssertTrue(snapshot.isLocked)
        XCTAssertFalse(snapshot.holdsAmounts)
        XCTAssertNil(snapshot.spending)
        XCTAssertTrue(snapshot.budgets.isEmpty)
        XCTAssertNil(snapshot.netWorth)
        XCTAssertNil(snapshot.reviewCount)
        XCTAssertNil(snapshot.nextBill)
        XCTAssertFalse(snapshot.isSample)
        // Not in the written bytes either: no amount field, no name, no currency text.
        let json = String(decoding: try snapshot.encoded(), as: UTF8.self)
        for word in ["$", "spending", "netWorth", "reviewCount", "nextBill", "value", "Rent", "Food", "secret", "Shop",
                     "Landlord", "Checking"] {
            XCTAssertFalse(json.contains(word), "locked snapshot contains \(word): \(json)")
        }
        // The same data unlocked does hold them (the test above is not vacuous).
        XCTAssertTrue(WidgetSnapshotBuilder.build(richInput(locked: false)).holdsAmounts)
    }

    func testUnlockedSnapshotHoldsNoMerchantsOrNotes() throws {
        let snapshot = WidgetSnapshotBuilder.build(richInput(locked: false))
        let json = String(decoding: try snapshot.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("Shop"))
        XCTAssertFalse(json.contains("secret"))
        XCTAssertFalse(json.contains("Checking"), "no account names")
        XCTAssertTrue(json.contains("Rent"), "only the next bill's name")
        XCTAssertEqual(snapshot.spending?.thisMonth.value, 40)
        XCTAssertEqual(snapshot.spending?.lastMonthToDate.value, 25)
        XCTAssertEqual(snapshot.spending?.comparisonText, "vs $25 last month")
        XCTAssertEqual(snapshot.reviewCount, 1)
        XCTAssertEqual(snapshot.netWorth?.value, 935, "1000 opening − 40 − 25 (every account, whole household)")
    }

    func testSampleDataIsLabelled() {
        XCTAssertTrue(WidgetSnapshotBuilder.build(richInput(locked: false, sample: true)).isSample)
        XCTAssertFalse(WidgetSnapshotBuilder.build(richInput(locked: false, sample: false)).isSample)
        XCTAssertEqual(WidgetSnapshot.sampleLabel, "Sample")
        XCTAssertEqual(WidgetSnapshot.lockedText, "Locked — open My Private Tally")
    }

    func testMonthBoundaries() {
        let lastInstantOfOctober = TestSupport.date(2026, 10, 31, 23).addingTimeInterval(3599)
        let firstInstantOfNovember = TestSupport.date(2026, 11, 1, 0)
        let transactions = [expense("10", lastInstantOfOctober), expense("7", firstInstantOfNovember),
                            expense("3", TestSupport.date(2026, 10, 1, 0)), expense("5", TestSupport.date(2026, 10, 2, 0))]
        // Just after midnight on Nov 1: this month = only Nov 1; last month to date = Oct 1 only.
        let early = WidgetSnapshotBuilder.build(input(transactions, now: firstInstantOfNovember.addingTimeInterval(60)))
        XCTAssertEqual(early.spending?.thisMonth.value, 7)
        XCTAssertEqual(early.spending?.lastMonthToDate.value, 3)
        XCTAssertEqual(early.monthTitle, "November")
        XCTAssertEqual(early.monthStart, firstInstantOfNovember)
        XCTAssertEqual(early.validUntil, TestSupport.date(2026, 12, 1, 0))
        XCTAssertFalse(early.isStale(at: TestSupport.date(2026, 11, 30, 23)))
        XCTAssertTrue(early.isStale(at: TestSupport.date(2026, 12, 1, 0)))
        // Last instant of October: October's own numbers, its title, valid until Nov 1.
        let late = WidgetSnapshotBuilder.build(input(transactions, now: lastInstantOfOctober))
        XCTAssertEqual(late.spending?.thisMonth.value, 18)
        XCTAssertEqual(late.monthTitle, "October")
        XCTAssertEqual(late.validUntil, firstInstantOfNovember)
        // Transfers and income never count as spending.
        let transfer = Transaction(date: firstInstantOfNovember, amount: 99, type: .transfer, accountId: checking.id,
                                   toAccountId: UUID())
        let income = Transaction(date: firstInstantOfNovember, amount: 50, type: .income, accountId: checking.id)
        let withOthers = WidgetSnapshotBuilder.build(input(transactions + [transfer, income],
                                                           now: firstInstantOfNovember.addingTimeInterval(60)))
        XCTAssertEqual(withOthers.spending?.thisMonth.value, 7)
        XCTAssertEqual(WidgetSnapshotBuilder.build(input([], now: firstInstantOfNovember)).spending?.comparisonText,
                       "Nothing last month")
    }

    func testBudgetsClosestToTheirLimitFirstAndArchivedLeftOut() {
        let now = TestSupport.date(2026, 11, 20)
        let groceries = Category(name: "Groceries", parentId: food.id)
        let snapshot = WidgetSnapshotBuilder.build(WidgetSnapshotBuilder.Input(
            transactions: [expense("90", TestSupport.date(2026, 11, 5), category: groceries),
                           expense("30", TestSupport.date(2026, 11, 6), category: fun),
                           expense("80", TestSupport.date(2026, 11, 7), category: old)],
            accounts: [checking], categories: [food, groceries, fun, old],
            budgets: [Budget(categoryId: fun.id, monthlyLimit: 300), Budget(categoryId: food.id, monthlyLimit: 75),
                      Budget(categoryId: old.id, monthlyLimit: 10)],
            rules: [], valuations: [], appLockEnabled: false, hasSampleData: false, now: now, calendar: cal,
            format: format))
        XCTAssertEqual(snapshot.budgets.map(\.name), ["Food", "Fun"])
        XCTAssertEqual(snapshot.budgets[0].remaining.value, -15, "a parent's budget includes its children")
        XCTAssertEqual(snapshot.budgets[0].remainingText, "$15 over")
        XCTAssertEqual(snapshot.budgets[0].fraction, 1)
        XCTAssertEqual(snapshot.budgets[0].status, "over")
        XCTAssertEqual(snapshot.budgets[1].remainingText, "$270 left")
        XCTAssertEqual(snapshot.budgets[1].fraction, 0.1, accuracy: 0.0001)
    }

    func testNextBillDueReminderFirstThenNextExpenseOccurrence() {
        let now = TestSupport.date(2026, 11, 10, 12)
        let gym = RecurringRule(name: "Gym", amount: 40, type: .expense, accountId: checking.id, frequency: .monthly,
                                startDate: TestSupport.date(2026, 1, 20), mode: .autoCreate)
        let salary = RecurringRule(name: "Salary", amount: 3000, type: .income, accountId: checking.id,
                                   frequency: .monthly, startDate: TestSupport.date(2026, 1, 11))
        let paused = RecurringRule(name: "Paused", amount: 5, type: .expense, accountId: checking.id, frequency: .monthly,
                                   startDate: TestSupport.date(2026, 1, 11), isActive: false)
        let next = WidgetSnapshotBuilder.build(input([], rules: [gym, salary, paused], now: now)).nextBill
        XCTAssertEqual(next?.name, "Gym")
        XCTAssertEqual(next?.date, TestSupport.date(2026, 11, 20))
        XCTAssertEqual(next?.isDue, false)
        // An unpaid "Remind me" occurrence comes first, as due.
        let phone = RecurringRule(name: " ", amount: 30, type: .expense, accountId: checking.id, merchant: "Phone Co",
                                  frequency: .monthly, startDate: TestSupport.date(2026, 1, 5), mode: .remind,
                                  lastProcessedDate: TestSupport.date(2026, 10, 5))
        let due = WidgetSnapshotBuilder.build(input([], rules: [gym, phone], now: now)).nextBill
        XCTAssertEqual(due?.name, "Phone Co", "an empty name falls back to the merchant")
        XCTAssertEqual(due?.date, TestSupport.date(2026, 11, 5))
        XCTAssertEqual(due?.isDue, true)
        XCTAssertNil(WidgetSnapshotBuilder.build(input([], rules: [salary, paused], now: now)).nextBill)
    }

    func testFileRoundTripsAndANewerVersionIsIgnored() throws {
        let snapshot = WidgetSnapshotBuilder.build(richInput(locked: false))
        XCTAssertEqual(WidgetSnapshot.decode(try snapshot.encoded()), snapshot)
        var newer = snapshot
        newer.version = WidgetSnapshot.currentVersion + 1
        XCTAssertNil(WidgetSnapshot.decode(try newer.encoded()))
        XCTAssertNil(WidgetSnapshot.decode(Data("not json".utf8)))
    }

    func testDeepLinks() {
        XCTAssertEqual(WidgetLink.review.url.absoluteString, "financetracker://review")
        XCTAssertEqual(WidgetLink.parse(URL(string: "financetracker://review")!), .review)
        XCTAssertEqual(WidgetLink.parse(URL(string: "FinanceTracker://Review")!), .review)
        XCTAssertEqual(WidgetLink.parse(URL(string: "financetracker://open")!), .open)
        XCTAssertEqual(WidgetLink.parse(URL(string: "financetracker://something-new")!), .open)
        XCTAssertNil(WidgetLink.parse(URL(fileURLWithPath: "/tmp/review.csv")), "a file is never a deep link")
        XCTAssertNil(WidgetLink.parse(URL(string: "review")!))
    }
}
