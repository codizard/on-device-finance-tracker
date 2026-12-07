import XCTest
@testable import FinanceCore

/// NOTIFY1: which reminders, when, with which text.
final class ReminderPlanTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let account = UUID()
    private let on = ReminderSettings(enabled: true)
    private func fmt(_ d: Decimal) -> String { "$\(d)" }

    private func rule(_ name: String = "Rent", amount: Decimal = 1800, type: TransactionType = .expense,
                      frequency: Frequency = .monthly, start: Date, end: Date? = nil, mode: RecurrenceMode = .remind,
                      last: Date? = nil, active: Bool = true) -> RecurringRule {
        RecurringRule(name: name, amount: amount, type: type, accountId: account, frequency: frequency, startDate: start,
                      endDate: end, mode: mode, lastProcessedDate: last, isActive: active)
    }

    private func input(_ rules: [RecurringRule], settings: ReminderSettings? = nil, now: Date, locked: Bool = false,
                       sample: Set<UUID> = [], review: Int = 0, calendar: Calendar? = nil) -> ReminderPlan.Input {
        ReminderPlan.Input(settings: settings ?? on, rules: rules, sampleRuleIds: sample, reviewCount: review,
                           appLockEnabled: locked, now: now, calendar: calendar ?? cal, format: fmt)
    }

    private func days(_ reminders: [PlannedReminder]) -> [String] {
        reminders.compactMap { $0.fireDate.map { TestSupport.ymd($0) } }
    }

    func testOffByDefaultPlansNothing() {
        XCTAssertFalse(ReminderSettings().enabled)
        XCTAssertFalse(ReminderSettings().review, "To review is off by default")
        XCTAssertEqual(ReminderSettings().timeOfDay.hour, 9)
        let r = rule(start: TestSupport.date(2026, 11, 10))
        XCTAssertTrue(ReminderPlan.scheduled(input([r], settings: ReminderSettings(), now: TestSupport.date(2026, 11, 8))).isEmpty)
    }

    func testBillOnTheMorningOfTheDueDayWithText() throws {
        let r = rule(start: TestSupport.date(2026, 11, 10, 15))
        let plan = ReminderPlan.scheduled(input([r], now: TestSupport.date(2026, 11, 8, 12)))
        XCTAssertEqual(days(plan), ["2026-11-10", "2026-12-10"], "next 60 days only (Jan 10 is day 63)")
        let first = try XCTUnwrap(plan.first)
        XCTAssertEqual(cal.component(.hour, from: first.fireDate!), 9)
        XCTAssertEqual(first.fireComponents?.hour, 9)
        XCTAssertEqual(first.fireComponents?.day, 10)
        XCTAssertEqual(first.body, "Rent is due today · $1800")
        XCTAssertEqual(first.link, .due)
        XCTAssertTrue(plan.allSatisfy { $0.identifier.hasPrefix(ReminderPlan.identifierPrefix) })
        XCTAssertEqual(Set(plan.map(\.identifier)).count, plan.count, "identifiers are unique")
    }

    func testDayBeforeAndChosenTime() {
        var s = on
        s.dayBefore = true
        s.minutesAfterMidnight = 7 * 60 + 30
        let r = rule(start: TestSupport.date(2026, 11, 10))
        let plan = ReminderPlan.scheduled(input([r], settings: s, now: TestSupport.date(2026, 11, 8, 12)))
        XCTAssertEqual(Array(days(plan).prefix(2)), ["2026-11-09", "2026-11-10"])
        XCTAssertEqual(plan[0].body, "Rent is due tomorrow · $1800")
        XCTAssertEqual(plan[0].fireComponents?.hour, 7)
        XCTAssertEqual(plan[0].fireComponents?.minute, 30)
        // A time that already passed today is not scheduled.
        let late = ReminderPlan.scheduled(input([r], settings: s, now: TestSupport.date(2026, 11, 9, 8)))
        XCTAssertEqual(days(late).first, "2026-11-10")
    }

    func testTwiceAMonthPayrollAndTransfersAreNotBills() {
        let payroll = rule("Payroll", type: .income, frequency: .semiMonthly(firstDay: 15, secondDay: 31),
                           start: TestSupport.date(2026, 1, 15))
        let transfer = rule("To savings", type: .transfer, start: TestSupport.date(2026, 1, 20))
        let semiBill = rule("Loan", frequency: .semiMonthly(firstDay: 1, secondDay: 15), start: TestSupport.date(2026, 1, 1))
        let plan = ReminderPlan.scheduled(input([payroll, transfer, semiBill], now: TestSupport.date(2026, 11, 8, 12)))
        XCTAssertFalse(plan.isEmpty)
        XCTAssertTrue(plan.allSatisfy { $0.body.hasPrefix("Loan") }, "only the expense rule")
        XCTAssertEqual(Array(days(plan).prefix(3)), ["2026-11-15", "2026-12-01", "2026-12-15"])
    }

    func testMonthEndClamping() {
        let r = rule(start: TestSupport.date(2026, 1, 31))
        let plan = ReminderPlan.scheduled(input([r], now: TestSupport.date(2027, 1, 30, 12)))
        XCTAssertEqual(days(plan), ["2027-01-31", "2027-02-28", "2027-03-31"])
    }

    func testEndedPausedProcessedAutomaticAndSampleRules() {
        let now = TestSupport.date(2026, 11, 8, 12)
        let ended = rule("Ended", start: TestSupport.date(2026, 1, 10), end: TestSupport.date(2026, 11, 30))
        let paused = rule("Paused", start: TestSupport.date(2026, 1, 12), active: false)
        let auto = rule("Gym", start: TestSupport.date(2026, 1, 14), mode: .autoCreate)
        let sample = rule("Sample rent", start: TestSupport.date(2026, 1, 16))
        let paidEarly = rule("Phone", start: TestSupport.date(2026, 1, 18), last: TestSupport.date(2026, 11, 18))
        let rules = [ended, paused, auto, sample, paidEarly]
        let plan = ReminderPlan.scheduled(input(rules, now: now, sample: [sample.id]))
        XCTAssertEqual(plan.filter { $0.body.hasPrefix("Ended") }.count, 1, "only Nov 10, not after the end")
        XCTAssertTrue(plan.filter { $0.body.hasPrefix("Paused") || $0.body.hasPrefix("Gym") || $0.body.hasPrefix("Sample") }.isEmpty)
        XCTAssertEqual(days(plan.filter { $0.body.hasPrefix("Phone") }), ["2026-12-18"], "marked paid on Nov 18 already")

        var withAuto = on
        withAuto.includeAutomatic = true
        XCTAssertFalse(ReminderPlan.scheduled(input(rules, settings: withAuto, now: now)).filter { $0.body.hasPrefix("Gym") }.isEmpty)
    }

    func testDSTKeepsNineInTheMorning() throws {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int) -> Date {
            ny.date(from: DateComponents(year: y, month: m, day: day, hour: h))!
        }
        // Weekly on Fridays across the March 8, 2026 change (EST → EDT) and November 1 (EDT → EST).
        for (start, now) in [(d(2026, 2, 27, 12), d(2026, 3, 1, 12)), (d(2026, 10, 23, 12), d(2026, 10, 25, 12))] {
            let r = rule(frequency: .weekly, start: start)
            let plan = ReminderPlan.scheduled(input([r], now: now, calendar: ny))
            let hours = plan.prefix(4).map { ny.component(.hour, from: $0.fireDate!) }
            XCTAssertEqual(hours, [9, 9, 9, 9])
            let utcOffsets = Set(plan.prefix(4).map { ny.timeZone.secondsFromGMT(for: $0.fireDate!) })
            XCTAssertEqual(utcOffsets.count, 2, "the instants differ by the DST hour, the local time does not")
        }
    }

    func testSixtyFourCapKeepsTheSoonest() {
        var s = on
        s.dayBefore = true
        s.review = true
        let rules = (0..<5).map { rule("Daily \($0)", frequency: .custom(every: 1, unit: .day), start: TestSupport.date(2026, 11, 1)) }
        let now = TestSupport.date(2026, 11, 8, 12)
        let plan = ReminderPlan.scheduled(input(rules, settings: s, now: now, review: 2))
        XCTAssertEqual(plan.count, ReminderPlan.scheduledLimit)
        XCTAssertLessThan(plan.count, 64)
        let dates = plan.map { $0.fireDate! }
        XCTAssertEqual(dates, dates.sorted(), "soonest first")
        XCTAssertTrue(plan.contains { $0.kind == .review }, "tomorrow's review reminder is among the soonest")
        XCTAssertLessThanOrEqual(dates.last!, cal.date(byAdding: .day, value: 8, to: now)!)
    }

    func testAppLockGenericText() throws {
        var s = on
        s.review = true
        let a = rule("Rent", start: TestSupport.date(2026, 11, 10))
        let b = rule("Netflix", amount: 15, start: TestSupport.date(2026, 11, 10))
        let c = rule("Water", amount: 40, start: TestSupport.date(2026, 11, 12))
        let plan = ReminderPlan.scheduled(input([a, b, c], settings: s, now: TestSupport.date(2026, 11, 8, 12), locked: true, review: 3))
        for reminder in plan {
            for secret in ["Rent", "Netflix", "Water", "$", "1800", "15", "40", "3 items"] {
                XCTAssertFalse(reminder.body.contains(secret), "\(reminder.body) shows \(secret)")
                XCTAssertFalse(reminder.title.contains(secret))
                XCTAssertFalse(reminder.identifier.contains(a.id.uuidString), "no rule id either")
            }
        }
        let nov10 = try XCTUnwrap(plan.first { TestSupport.ymd($0.fireDate!) == "2026-11-10" && $0.kind == .bill })
        XCTAssertEqual(nov10.body, "2 bills are due today — open My Private Tally")
        let nov12 = try XCTUnwrap(plan.first { TestSupport.ymd($0.fireDate!) == "2026-11-12" })
        XCTAssertEqual(nov12.body, "A bill is due today — open My Private Tally")
        XCTAssertEqual(plan.first { $0.kind == .review }?.body, "Items are waiting in To review — open My Private Tally")
    }

    func testReviewAtMostOneAtTheNextChosenTime() throws {
        var s = on
        s.bills = false
        s.review = true
        XCTAssertTrue(ReminderPlan.scheduled(input([], settings: s, now: TestSupport.date(2026, 11, 8, 8), review: 0)).isEmpty)
        let morning = ReminderPlan.scheduled(input([], settings: s, now: TestSupport.date(2026, 11, 8, 8), review: 2))
        XCTAssertEqual(morning.count, 1)
        XCTAssertEqual(days(morning), ["2026-11-08"])
        XCTAssertEqual(morning[0].body, "2 items are waiting in To review")
        XCTAssertEqual(morning[0].link, .review)
        let evening = ReminderPlan.scheduled(input([], settings: s, now: TestSupport.date(2026, 11, 8, 18), review: 1))
        XCTAssertEqual(days(evening), ["2026-11-09"])
        XCTAssertEqual(evening[0].body, "1 item is waiting in To review")
    }

    func testBudgetHeadsUpAt80And100OncePerMonth() throws {
        let id = UUID()
        func line(_ spent: Decimal) -> ReminderPlan.BudgetLine {
            ReminderPlan.BudgetLine(budgetId: id, name: "Groceries", spent: spent, limit: 500)
        }
        let nov = TestSupport.date(2026, 11, 8, 12)
        func run(_ spent: Decimal, _ markers: BudgetHeadsUpMarkers?, now: Date? = nil, locked: Bool = false)
            -> (reminders: [PlannedReminder], markers: BudgetHeadsUpMarkers?) {
            ReminderPlan.budgetHeadsUps(settings: on, lines: [line(spent)], markers: markers, appLockEnabled: locked,
                                        now: now ?? nov, calendar: cal, format: fmt)
        }
        XCTAssertTrue(run(399.99, nil).reminders.isEmpty)
        XCTAssertNil(run(399.99, nil).markers, "nothing sent → nothing written")

        let at80 = run(400, nil)
        XCTAssertEqual(at80.reminders.count, 1)
        XCTAssertNil(at80.reminders[0].fireComponents, "delivered now")
        XCTAssertEqual(at80.reminders[0].body, "Groceries is close to its budget · $400 of $500")
        XCTAssertEqual(at80.reminders[0].link, .budgets)
        let m80 = try XCTUnwrap(at80.markers)
        XCTAssertEqual(m80.levels[id.uuidString], 80)
        XCTAssertTrue(run(450, m80).reminders.isEmpty, "80 % only once")

        let at100 = run(500, m80)
        XCTAssertEqual(at100.reminders.first?.body, "Groceries budget used up · $500 of $500")
        let m100 = try XCTUnwrap(at100.markers)
        XCTAssertTrue(run(700, m100).reminders.isEmpty, "100 % only once")
        XCTAssertTrue(run(450, m100).reminders.isEmpty, "a refund back under 100 % doesn't re-send 80 %")

        // Straight past 100 %: only the 100 % one.
        let jump = run(600, nil)
        XCTAssertEqual(jump.reminders.count, 1)
        XCTAssertEqual(jump.markers?.levels[id.uuidString], 100)

        // A new month starts fresh.
        let dec = run(420, m100, now: TestSupport.date(2026, 12, 2, 12))
        XCTAssertEqual(dec.reminders.count, 1)
        XCTAssertEqual(dec.markers?.month, "2026-12")

        // App Lock: generic.
        let locked = run(520, nil, locked: true)
        XCTAssertEqual(locked.reminders.first?.body, "A budget is used up — open My Private Tally")
        XCTAssertFalse(locked.reminders.first!.body.contains("Groceries"))
    }

    func testSeveralBudgetsAtOnceAreOneLineAndOffSendsNothing() {
        let lines = [ReminderPlan.BudgetLine(budgetId: UUID(), name: "Groceries", spent: 450, limit: 500),
                     ReminderPlan.BudgetLine(budgetId: UUID(), name: "Dining", spent: 300, limit: 200),
                     ReminderPlan.BudgetLine(budgetId: UUID(), name: "Fun", spent: 0, limit: 0)]
        let now = TestSupport.date(2026, 11, 8, 12)
        let result = ReminderPlan.budgetHeadsUps(settings: on, lines: lines, markers: nil, appLockEnabled: false,
                                                 now: now, calendar: cal, format: fmt)
        XCTAssertEqual(result.reminders.count, 1)
        XCTAssertEqual(result.reminders[0].body, "2 budgets need a look this month — open Budgets")
        XCTAssertEqual(result.markers?.levels.count, 2, "a budget without a limit never counts")

        var off = on
        off.budgets = false
        XCTAssertTrue(ReminderPlan.budgetHeadsUps(settings: off, lines: lines, markers: nil, appLockEnabled: false,
                                                  now: now, calendar: cal, format: fmt).reminders.isEmpty)
    }

    func testMarkersRoundTripAndDamagedReadsAsNone() {
        let m = BudgetHeadsUpMarkers(month: "2026-11", levels: ["a": 80])
        XCTAssertEqual(BudgetHeadsUpMarkers.decode(m.encoded()), m)
        XCTAssertNil(BudgetHeadsUpMarkers.decode(Data("garbage".utf8)))
        XCTAssertNil(BudgetHeadsUpMarkers.decode(nil))
    }

    func testDeepLinks() {
        XCTAssertEqual(WidgetLink.due.url.absoluteString, "financetracker://due")
        XCTAssertEqual(WidgetLink.parse(URL(string: "financetracker://budgets")!), .budgets)
        XCTAssertEqual(WidgetLink.parse(URL(string: "financetracker://due")!), .due)
        XCTAssertNil(WidgetLink.parse(URL(fileURLWithPath: "/tmp/due.csv")))
    }
}
