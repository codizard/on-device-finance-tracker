import XCTest
@testable import FinanceCore

/// FORECAST1 "Cash ahead": table tests of `CashForecast` (start balance + recurring occurrences,
/// typical spending as its own line, lowest point, warnings).
final class CashForecastTests: XCTestCase {
    let cal = TestSupport.calendar
    func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 9) -> Date { TestSupport.date(y, m, day, h) }
    let dec = TestSupport.dec

    let checking = Account(name: "Checking", type: .checking, openingBalance: 1000)
    let savings = Account(name: "Savings", type: .savings, openingBalance: 5000)
    let card = Account(name: "Visa", type: .creditCard)
    let brokerage = Account(name: "Brokerage", type: .investment, openingBalance: 9000)

    private func money(_ v: Decimal) -> String { "$\(v)" }

    private func forecast(accounts: [Account]? = nil, transactions: [Transaction] = [], rules: [RecurringRule],
                          filter: PersonFilter = .everyone, now: Date, horizon: Int = 30, floor: Decimal? = nil,
                          calendar: Calendar? = nil) -> CashForecast {
        CashForecast.make(accounts: accounts ?? [checking, savings, card, brokerage], transactions: transactions,
                          valuations: [], rules: rules, filter: filter, now: now, horizon: horizon, floor: floor,
                          calendar: calendar ?? cal)!
    }

    private func rule(_ name: String, _ amount: String, _ type: TransactionType, from: Account, to: Account? = nil,
                      _ frequency: Frequency = .monthly, start: Date, end: Date? = nil, active: Bool = true,
                      mode: RecurrenceMode = .autoCreate,
                      lastProcessed: Date? = TestSupport.date(2026, 11, 8, 12)) -> RecurringRule {
        RecurringRule(name: name, amount: dec(amount), type: type, accountId: from.id, toAccountId: to?.id,
                      frequency: frequency, startDate: start, endDate: end, mode: mode,
                      lastProcessedDate: lastProcessed, isActive: active)
    }

    private func balance(_ f: CashForecast, on date: Date) -> Decimal? {
        f.days.first { $0.date == cal.startOfDay(for: date) }?.balance
    }

    // MARK: Payroll twice a month + rent

    /// Payroll on the 15th and the last day, rent on the 1st: the low is the 14th, before the payday.
    func testTwiceAMonthPayrollLowestIsBeforeThePayday() {
        let now = d(2026, 11, 8, 12)
        let payroll = rule("Payroll", "2000", .income, from: checking, .semiMonthly(firstDay: 15, secondDay: 31),
                           start: d(2026, 1, 15), lastProcessed: now)
        let rent = rule("Rent", "1800", .expense, from: checking, start: d(2026, 1, 1), lastProcessed: now)
        let phone = rule("Phone", "80", .expense, from: checking, start: d(2026, 1, 12), lastProcessed: now)
        let f = forecast(rules: [payroll, rent, phone], now: now)

        XCTAssertEqual(f.startBalance, 6000, "checking + savings; the card and the brokerage are not cash")
        XCTAssertEqual(f.days.count, 31)
        XCTAssertEqual(f.events.map { "\(TestSupport.ymd($0.date)) \($0.name) \($0.amount)" },
                       ["2026-11-12 Phone -80", "2026-11-15 Payroll 2000", "2026-11-30 Payroll 2000",
                        "2026-12-01 Rent -1800"])
        XCTAssertEqual(f.lowest, CashForecast.Point(date: d(2026, 11, 12, 0), balance: 5920))
        XCTAssertEqual(f.nextIncomeAfterLowest?.name, "Payroll")
        XCTAssertEqual(f.lowestText(money: money, calendar: cal), "Lowest: $5920 on Nov 12 — before Payroll on Nov 15")
        XCTAssertEqual(balance(f, on: d(2026, 12, 8)), 8120)
        XCTAssertNil(f.firstBelowZero)
    }

    /// Payroll on the 15th and the LAST day: Feb 28, then Mar 31 (clamped per month, never drifting).
    func testMonthEndClamping() {
        let now = d(2027, 2, 10, 12)
        let payroll = rule("Payroll", "1000", .income, from: checking, .semiMonthly(firstDay: 15, secondDay: 31),
                           start: d(2026, 1, 15), lastProcessed: now)
        let gym = rule("Gym", "50", .expense, from: checking, start: d(2026, 1, 31), lastProcessed: now)
        let f = forecast(rules: [payroll, gym], now: now, horizon: 60)
        XCTAssertEqual(f.events.map { "\(TestSupport.ymd($0.date)) \($0.name)" },
                       ["2027-02-15 Payroll", "2027-02-28 Gym", "2027-02-28 Payroll", "2027-03-15 Payroll",
                        "2027-03-31 Gym", "2027-03-31 Payroll"])
    }

    // MARK: Ended, paused, processed

    func testEndedAndPausedRulesAddNothing() {
        let now = d(2026, 11, 8, 12)
        let ended = rule("Old loan", "300", .expense, from: checking, start: d(2026, 1, 20), end: d(2026, 11, 30))
        let endedBefore = rule("Done", "300", .expense, from: checking, start: d(2026, 1, 20), end: d(2026, 10, 30))
        let paused = rule("Paused gym", "40", .expense, from: checking, start: d(2026, 1, 10), active: false)
        let f = forecast(rules: [ended, endedBefore, paused], now: now, horizon: 90)
        XCTAssertEqual(f.events.map { "\(TestSupport.ymd($0.date)) \($0.name)" }, ["2026-11-20 Old loan"],
                       "the end date is inclusive and stops the rule; a paused rule is never counted")
        XCTAssertEqual(f.days.last?.balance, 5700)
    }

    /// A reminder already due and not marked paid counts today; one already recorded (a transaction of
    /// that rule on that day) does not count again.
    func testOverdueReminderCountsTodayOnce() {
        let now = d(2026, 11, 8, 12)
        let water = rule("Water", "60", .expense, from: checking, start: d(2026, 11, 3), mode: .remind,
                         lastProcessed: nil)
        let internet = rule("Internet", "70", .expense, from: checking, start: d(2026, 10, 5), mode: .autoCreate,
                            lastProcessed: d(2026, 10, 5))
        let recorded = Transaction(date: d(2026, 11, 5), amount: 70, type: .expense, merchant: "Internet",
                                   accountId: checking.id, recurringRuleId: internet.id)
        let f = forecast(transactions: [recorded], rules: [water, internet], now: now)
        let overdue = f.events.filter(\.isOverdue)
        XCTAssertEqual(overdue.map(\.name), ["Water"])
        XCTAssertEqual(overdue.first?.day, cal.startOfDay(for: now))
        XCTAssertEqual(f.days[0].balance, 6000 - 70 - 60, "the recorded Internet is in the balance once")
        XCTAssertEqual(f.events.filter { !$0.isOverdue }.map { TestSupport.ymd($0.date) },
                       ["2026-12-03", "2026-12-05"])
    }

    // MARK: Transfers and cards

    func testTransfersMoveMoneyBetweenAccounts() {
        let now = d(2026, 11, 8, 12)
        let toSavings = rule("Save", "500", .transfer, from: checking, to: savings, start: d(2026, 1, 10))
        let cardPayment = rule("Visa payment", "400", .transfer, from: checking, to: card, start: d(2026, 1, 20))
        let cardCharge = rule("Streaming", "20", .expense, from: card, start: d(2026, 1, 11))
        let invest = rule("Invest", "100", .transfer, from: checking, to: brokerage, start: d(2026, 1, 25))
        let f = forecast(rules: [toSavings, cardPayment, cardCharge, invest], now: now)
        XCTAssertEqual(f.events.map { "\($0.name) \($0.amount)" }, ["Visa payment -400", "Invest -100"],
                       "between two cash accounts: no change; a card charge: not cash; a card payment: out")
        XCTAssertEqual(f.days.last?.balance, 5500)
    }

    /// Under a person filter only that person's cash accounts count; a transfer from the partner's
    /// account into mine counts as money in.
    func testPersonFilter() {
        let now = d(2026, 11, 8, 12)
        let mine = Account(name: "Mine", type: .checking, openingBalance: 100, owner: .me)
        let theirs = Account(name: "Theirs", type: .checking, openingBalance: 900, owner: .partner)
        let joint = Account(name: "Joint", type: .savings, openingBalance: 4000, owner: .joint)
        let gift = rule("Allowance", "50", .transfer, from: theirs, to: mine, start: d(2026, 1, 10))
        let rent = rule("Rent", "700", .expense, from: theirs, start: d(2026, 1, 1))
        let me = forecast(accounts: [mine, theirs, joint], rules: [gift, rent], filter: .me, now: now)
        XCTAssertEqual(me.accountIds, [mine.id])
        XCTAssertEqual(me.startBalance, 100)
        XCTAssertEqual(me.events.map { "\($0.name) \($0.amount)" }, ["Allowance 50"])
        let everyone = forecast(accounts: [mine, theirs, joint], rules: [gift, rent], now: now)
        XCTAssertEqual(everyone.startBalance, 5000)
        XCTAssertEqual(everyone.events.map(\.name), ["Rent"], "a transfer inside the household changes nothing")
        XCTAssertNil(CashForecast.make(accounts: [card], transactions: [], valuations: [], rules: [], filter: .everyone,
                                       now: now, horizon: 30, calendar: cal), "no cash account in view")
    }

    // MARK: DST

    /// New York leaves DST on Nov 1, 2026: still one entry per calendar day, each at local midnight,
    /// and an occurrence at 9:00 lands on its own day.
    func testDaylightSavingChangeKeepsCalendarDays() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        func local(_ m: Int, _ day: Int, _ h: Int) -> Date {
            ny.date(from: DateComponents(year: 2026, month: m, day: day, hour: h))!
        }
        let now = local(10, 31, 22)
        let daily = rule("Coffee", "5", .expense, from: checking, .custom(every: 1, unit: .day), start: local(10, 1, 9),
                         lastProcessed: now)
        let f = forecast(rules: [daily], now: now, horizon: 30, calendar: ny)
        XCTAssertEqual(f.days.count, 31)
        for (k, day) in f.days.enumerated() {
            XCTAssertEqual(ny.component(.hour, from: day.date), 0, "local midnight")
            XCTAssertEqual(day.date, ny.date(byAdding: .day, value: k, to: ny.startOfDay(for: now)))
            XCTAssertEqual(day.balance, 6000 - 5 * Decimal(k), "one coffee per day, \(day.date)")
        }
        XCTAssertEqual(f.days[2].date, local(11, 2, 0))
        XCTAssertEqual(f.events.count, 30)
    }

    // MARK: Warnings and floor

    func testBelowZeroAndFloorWarnings() {
        let now = d(2026, 11, 8, 12)
        let small = Account(name: "Checking", type: .checking, openingBalance: 700)
        let car = rule("Car", "400", .expense, from: small, start: d(2026, 1, 10))
        let insurance = rule("Insurance", "500", .expense, from: small, start: d(2026, 1, 20))
        let pay = rule("Pay", "1000", .income, from: small, start: d(2026, 1, 25))
        let f = forecast(accounts: [small], rules: [car, insurance, pay], now: now, floor: 500)
        XCTAssertEqual(f.firstBelowFloor, CashForecast.Point(date: d(2026, 11, 10, 0), balance: 300))
        XCTAssertEqual(f.firstBelowZero, CashForecast.Point(date: d(2026, 11, 20, 0), balance: -200))
        XCTAssertEqual(f.lowest, CashForecast.Point(date: d(2026, 11, 20, 0), balance: -200))
        XCTAssertEqual(f.warnings(typical: false, money: money, calendar: cal).map(\.text),
                       ["Goes below $0 on Nov 20.", "Goes below your $500 floor on Nov 10."])
        XCTAssertEqual(f.lowestText(money: money, calendar: cal), "Lowest: $-200 on Nov 20 — before Pay on Nov 25")
        let noFloor = forecast(accounts: [small], rules: [car, insurance, pay], now: now)
        XCTAssertEqual(noFloor.warnings(typical: false, money: money, calendar: cal).map(\.text), ["Goes below $0 on Nov 20."])
    }

    func testLowestTodayWhenEverythingIsIncome() {
        let now = d(2026, 11, 8, 12)
        let pay = rule("Pay", "100", .income, from: checking, start: d(2026, 1, 20))
        let f = forecast(rules: [pay], now: now)
        XCTAssertEqual(f.lowest.date, cal.startOfDay(for: now))
        XCTAssertEqual(f.lowestText(money: money, calendar: cal), "Lowest: $6000 today — before Pay on Nov 20")
    }

    // MARK: Typical spending

    /// Median of Aug, Sep, Oct daily non-recurring spending; recurring ones (by rule id or a hand-logged
    /// copy of an active rule) and card spending are left out; shown as its own line only.
    func testTypicalSpendingIsAMedianOfThreeFullMonthsAndASeparateLine() {
        let now = d(2026, 11, 8, 12)
        let rent = rule("Rent", "1800", .expense, from: checking, start: d(2026, 1, 1), lastProcessed: now)
        var txs: [Transaction] = []
        func spend(_ m: Int, _ day: Int, _ amount: String, merchant: String = "Store", account: Account? = nil,
                   rule: UUID? = nil) {
            txs.append(Transaction(date: d(2026, m, day), amount: dec(amount), type: .expense, merchant: merchant,
                                   accountId: (account ?? checking).id, recurringRuleId: rule))
        }
        spend(7, 30, "10")                               // history starts before the window
        spend(8, 3, "310")                               // Aug: 310 / 31 = 10.00
        spend(9, 4, "600")                               // Sep: 600 / 30 = 20.00
        spend(10, 5, "930")                              // Oct: 930 / 31 = 30.00
        spend(10, 1, "1800", merchant: "Rent", rule: rent.id)
        spend(10, 2, "1800", merchant: "RENT")           // a hand-logged copy of the rule
        spend(10, 6, "5000", account: card)              // card spending
        spend(11, 2, "999")                              // this month: not a full month
        let f = forecast(transactions: txs, rules: [rent], now: now)
        let typical = try! XCTUnwrap(f.typical)
        XCTAssertEqual(typical.dailyByMonth, [10, 20, 30])
        XCTAssertEqual(typical.perDay, 20)
        XCTAssertEqual(f.days[0].withTypical, f.days[0].balance)
        XCTAssertEqual(f.days[10].withTypical, f.days[10].balance - 200)
        XCTAssertNotEqual(f.lowest, f.lowestWithTypical, "two lines, two lows")
        XCTAssertEqual(f.lowest.balance, f.days.map(\.balance).min())
        XCTAssertEqual(f.lowestWithTypical?.balance, f.days.compactMap(\.withTypical).min())
    }

    func testTypicalSpendingNeedsThreeFullMonths() {
        let now = d(2026, 11, 8, 12)
        let txs = [Transaction(date: d(2026, 9, 2), amount: 50, type: .expense, merchant: "Store", accountId: checking.id)]
        let f = forecast(transactions: txs, rules: [], now: now)
        XCTAssertNil(f.typical, "history starts in September: Aug isn't covered")
        XCTAssertNil(f.lowestWithTypical)
        XCTAssertEqual(f.warnings(typical: true, money: money, calendar: cal).map(\.text), [])
    }
}
