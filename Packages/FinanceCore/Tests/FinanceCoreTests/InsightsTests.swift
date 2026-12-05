import XCTest
@testable import FinanceCore

/// INSIGHT1 "What changed this month": table tests of the rules in `Insights` (PRODUCT.md).
final class InsightsTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let account = UUID()
    private let partnerAccount = UUID()
    private let incomeGroup = Category(name: "Income")
    private lazy var salary = Category(name: "Salary", parentId: incomeGroup.id)
    private let food = Category(name: "Food")
    private lazy var dining = Category(name: "Dining", parentId: food.id)
    private lazy var groceries = Category(name: "Groceries", parentId: food.id)
    private let travel = Category(name: "Travel")
    private var categories: [Category] { [incomeGroup, salary, food, dining, groceries, travel] }

    private func d(_ y: Int, _ m: Int, _ day: Int, _ h: Int = 12) -> Date { TestSupport.date(y, m, day, h) }

    private func expense(_ amount: String, _ date: Date, _ category: Category?, merchant: String = "",
                         account: UUID? = nil) -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: .expense, categoryId: category?.id,
                    merchant: merchant, accountId: account ?? self.account)
    }

    private func income(_ amount: String, _ date: Date, _ category: Category?, merchant: String = "") -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: .income, categoryId: category?.id,
                    merchant: merchant, accountId: account)
    }

    /// History from July: a $10 coffee on the 1st of Jul, Aug, Sep, Oct (Food > Dining), so the
    /// history rule holds for November and Dining's usual by any day is $10.
    private var steadyHistory: [Transaction] {
        (7...10).map { expense("10", d(2026, $0, 1), dining, merchant: "Cafe") }
    }

    private func lines(_ txns: [Transaction], asOf: Date, accountIds: Set<UUID>? = nil) -> [SpendingInsight] {
        Insights.whatChanged(transactions: txns, categories: categories, asOf: asOf, calendar: cal, accountIds: accountIds)
    }

    private func texts(_ lines: [SpendingInsight]) -> [String] { lines.map { $0.text(money: { "$\($0)" }) } }

    // MARK: Thresholds

    func testMeaningfulNeedsFiftyAndTwentyFivePercent() {
        let table: [(diff: String, usual: String, meaningful: Bool)] = [
            ("50", "200", true),     // exactly both
            ("49.99", "100", false), // under $50
            ("60", "300", false),    // 20 %
            ("75", "300", true),     // 25 %
            ("-75", "300", true),    // below counts too
            ("-50", "199", true),
            ("50", "0", true),       // nothing usual: $50 is enough
            ("-50", "0", false),     // can't be below nothing
            ("0", "0", false),
        ]
        for row in table {
            XCTAssertEqual(Insights.isMeaningful(TestSupport.dec(row.diff), usual: TestSupport.dec(row.usual)),
                           row.meaningful, "\(row.diff) vs usual \(row.usual)")
        }
    }

    /// Follow-up: the 50 is in the app's currency, so a currency without minor units (JPY, KRW) uses
    /// 5,000; EUR (2 digits) and unknown / nil codes keep 50.
    func testMinimumScalesWithTheCurrencyUnit() {
        XCTAssertEqual(Insights.minorUnitDigits("EUR"), 2)
        XCTAssertEqual(Insights.minorUnitDigits("JPY"), 0)
        XCTAssertEqual(Insights.minimumDifference(currencyCode: "EUR"), 50)
        XCTAssertEqual(Insights.minimumDifference(currencyCode: "USD"), 50)
        XCTAssertEqual(Insights.minimumDifference(currencyCode: nil), 50)
        XCTAssertEqual(Insights.minimumDifference(currencyCode: "JPY"), 5000)
        XCTAssertEqual(Insights.minimumDifference(currencyCode: "KRW"), 5000)

        // Dining usual 10 (steady history); November 1,000 above it: meaningful in EUR, noise in JPY
        // (¥1,000 ≈ a coffee), meaningful in JPY at ¥6,000. The same rule for a new merchant.
        func run(_ amount: String, _ code: String) -> [SpendingInsight] {
            var txns = steadyHistory
            txns.append(expense(amount, d(2026, 11, 3), dining, merchant: "Cafe"))
            txns.append(expense(amount, d(2026, 11, 4), travel, merchant: "New Hotel"))
            return Insights.whatChanged(transactions: txns, categories: categories, asOf: d(2026, 11, 8), calendar: cal,
                                        currencyCode: code)
        }
        let eur = run("1000", "EUR")
        XCTAssertTrue(eur.contains { $0.kind == .above && $0.name == "Food" }, texts(eur).joined(separator: " | "))
        XCTAssertTrue(eur.contains { $0.kind == .newMerchant && $0.name == "New Hotel" })
        XCTAssertEqual(run("1000", "JPY"), [], "under ¥5,000: nothing to say")
        let jpy = run("6000", "JPY")
        XCTAssertTrue(jpy.contains { $0.kind == .above && $0.name == "Food" }, texts(jpy).joined(separator: " | "))
        XCTAssertTrue(jpy.contains { $0.kind == .newMerchant && $0.name == "New Hotel" })
        XCTAssertTrue(Insights.isMeaningful(5000, usual: 0, minimum: Insights.minimumDifference(currencyCode: "JPY")))
        XCTAssertFalse(Insights.isMeaningful(4999, usual: 0, minimum: Insights.minimumDifference(currencyCode: "JPY")))
    }

    // MARK: Lines

    func testAboveBelowOnTrackAndNewMerchantLines() {
        var txns = steadyHistory
        // Food (Dining + Groceries rolled up) by the 8th of Aug, Sep, Oct: 10 + 60 + 300 = 370 each → usual 370.
        for m in 8...10 { txns.append(expense("60", d(2026, m, 5), dining)) }
        txns.append(expense("250", d(2026, 11, 3), dining, merchant: "Cafe"))
        for m in 8...10 { txns.append(expense("300", d(2026, m, 4), groceries, merchant: "Market")) }
        txns.append(expense("290", d(2026, 11, 4), groceries, merchant: "Market"))
        // Travel: usual 0; now nothing. A big trip on the 20th of Oct is outside Oct 1–8: not usual.
        txns.append(expense("900", d(2026, 10, 20), travel, merchant: "Airline"))
        // Costco: never before; 3 charges this month.
        for day in [2, 5, 7] { txns.append(expense("80", d(2026, 11, day), groceries, merchant: "Costco ")) }

        let result = lines(txns, asOf: d(2026, 11, 8, 18))
        // Food now 250 + 290 + 240 = 780 vs 370: +410. Costco is new (Cafe and Market are not).
        XCTAssertEqual(texts(result), [
            "Spending on Food is $410 above your usual by this day of the month.",
            "New this month: 3 charges at Costco, $240 in all.",
        ])
        XCTAssertEqual(result.first?.categoryId, food.id, "children roll up to their parent")
    }

    func testCategoriesAtParentLevelAndBelowAndOnTrackFill() {
        var txns = steadyHistory
        for m in 8...10 {
            txns.append(expense("400", d(2026, m, 3), travel))
            txns.append(expense("300", d(2026, m, 3), groceries))
        }
        txns.append(expense("100", d(2026, 11, 2), travel))   // 100 vs 400 → −300
        txns.append(expense("310", d(2026, 11, 2), groceries)) // food: 310 vs 310 (300 + 10) → on track
        let result = lines(txns, asOf: d(2026, 11, 8))
        XCTAssertEqual(texts(result), [
            "Spending on Travel is $300 below your usual by this day of the month.",
            "Spending on Food is on track with your usual.",
        ])
    }

    func testAtMostThreeLinesTwoChangesThenANewMerchant() {
        var txns = steadyHistory
        let extra = (0..<4).map { Category(name: "C\($0)") }
        for (i, c) in extra.enumerated() {
            txns.append(expense("\(100 * (i + 1))", d(2026, 11, 2), c))
        }
        txns.append(expense("60", d(2026, 11, 3), nil, merchant: "New Shop"))
        let result = Insights.whatChanged(transactions: txns, categories: categories + extra, asOf: d(2026, 11, 8),
                                          calendar: cal)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.map(\.kind), [.above, .above, .newMerchant])
        XCTAssertEqual(result.prefix(2).map(\.name), ["C3", "C2"], "largest changes first")
    }

    func testUncategorizedWording() {
        var txns = steadyHistory
        txns.append(expense("120", d(2026, 11, 2), nil))
        let dangling = Transaction(date: d(2026, 11, 3), amount: 30, type: .expense, categoryId: UUID(), accountId: account)
        txns.append(dangling)
        XCTAssertEqual(texts(lines(txns, asOf: d(2026, 11, 8))),
                       ["Uncategorized spending is $150 above your usual by this day of the month."])
    }

    // MARK: Short history

    func testShortHistoryGivesNothing() {
        // First transaction Sep 1: for November only two baseline months had the app → nothing at all.
        let txns = [expense("10", d(2026, 9, 1), dining), expense("900", d(2026, 11, 2), travel, merchant: "Airline")]
        XCTAssertEqual(lines(txns, asOf: d(2026, 11, 8)), [])
        // From August (even the 31st), the third month back: enough.
        let enough = [expense("10", d(2026, 8, 31), dining)] + txns
        XCTAssertFalse(lines(enough, asOf: d(2026, 11, 8)).isEmpty)
        XCTAssertEqual(lines([], asOf: d(2026, 11, 8)), [])
    }

    // MARK: Refunds and transfers

    func testRefundsLowerTheirCategoryIncomeDoesNot() {
        var txns = steadyHistory
        txns.append(expense("200", d(2026, 11, 2), travel, merchant: "Airline"))
        // A $170 refund filed under Travel: Travel nets to 30 → no line.
        txns.append(income("170", d(2026, 11, 4), travel, merchant: "Airline"))
        // Salary (Income group) and an uncategorized deposit are income, never a refund.
        txns.append(income("5000", d(2026, 11, 1), salary))
        txns.append(income("75", d(2026, 11, 1), nil))
        XCTAssertEqual(lines(txns, asOf: d(2026, 11, 8)).filter { $0.categoryId == travel.id }, [])
        // A refund larger than the month's spending never makes it negative ("below" from a refund).
        var big = steadyHistory
        for m in 8...10 { big.append(expense("100", d(2026, m, 2), travel)) }
        big.append(income("400", d(2026, 11, 2), travel))
        let travelLine = lines(big, asOf: d(2026, 11, 8)).first { $0.categoryId == travel.id }
        XCTAssertEqual(travelLine?.current, 0)
        XCTAssertEqual(travelLine?.kind, .below)
        XCTAssertEqual(travelLine?.difference, -100)
    }

    func testTransfersNeverCount() {
        var txns = steadyHistory
        txns.append(Transaction(date: d(2026, 11, 2), amount: 5000, type: .transfer, merchant: "Savings",
                                accountId: account, toAccountId: UUID()))
        XCTAssertEqual(lines(txns, asOf: d(2026, 11, 8)).filter { $0.kind != .onTrack }, [])
    }

    // MARK: Person filter

    func testPersonFilterRespected() {
        var txns = steadyHistory
        txns.append(expense("500", d(2026, 11, 2), travel, merchant: "Airline", account: partnerAccount))
        XCTAssertEqual(lines(txns, asOf: d(2026, 11, 8), accountIds: [account]), [])
        XCTAssertEqual(lines(txns, asOf: d(2026, 11, 8), accountIds: [partnerAccount]), [],
                       "the partner's history starts in November: too short")
        XCTAssertEqual(lines(txns, asOf: d(2026, 11, 8)).first?.name, "Travel")
    }

    // MARK: Month boundaries

    func testMonthBoundariesSameDaysAndClamping() {
        // Mar 31: February's window is all of February (clamped); Jan and Dec run to the 31st.
        var txns = [expense("10", d(2025, 12, 1), dining)]
        for (y, m, last) in [(2025, 12, 31), (2026, 1, 31), (2026, 2, 28)] {
            txns.append(expense("100", d(y, m, last, 20), travel))
        }
        txns.append(expense("100", d(2026, 3, 31, 9), travel))
        XCTAssertEqual(lines(txns, asOf: d(2026, 3, 31, 10)).first { $0.categoryId == travel.id }?.kind, .onTrack)

        // On the 8th: a spend on the 9th of a previous month is outside its window; today counts
        // through midnight (a 23:00 entry today counts, tomorrow's doesn't).
        var b = steadyHistory
        for m in 8...10 { b.append(expense("100", d(2026, m, 9), travel)) }
        b.append(expense("100", d(2026, 11, 8, 23), travel))
        b.append(expense("500", d(2026, 11, 9, 0), travel))
        let travelLine = lines(b, asOf: d(2026, 11, 8, 7)).first { $0.categoryId == travel.id }
        XCTAssertEqual(travelLine?.usual, 0)
        XCTAssertEqual(travelLine?.current, 100)
        XCTAssertEqual(travelLine?.kind, .above)

        // The 1st of a month: one day against the 1st of each previous month.
        let first = steadyHistory + [expense("10", d(2026, 11, 1), dining)]
        XCTAssertEqual(lines(first, asOf: d(2026, 11, 1, 8)), [])
    }

    func testNewMerchantNeedsNoEarlierChargeAndFifty() {
        var txns = steadyHistory
        txns.append(expense("45", d(2026, 11, 2), nil, merchant: "Tiny"))                 // under 50
        txns.append(expense("30", d(2026, 5, 2), nil, merchant: "OLD  shop"))              // seen before (any time)
        txns.append(expense("90", d(2026, 11, 2), nil, merchant: "old shop"))
        txns.append(income("60", d(2026, 11, 2), travel, merchant: "Refunder"))            // a refund is no charge
        txns.append(expense("70", d(2026, 11, 3), travel, merchant: "Hotel"))
        let news = lines(txns, asOf: d(2026, 11, 8)).filter { $0.kind == .newMerchant }
        XCTAssertEqual(texts(news), ["New this month: a $70 charge at Hotel."])
    }

    func testWordingIsNeverJudgmental() {
        let words = ["overspent", "too much", "bad", "good", "great", "warning", "careful", "!"]
        let samples = [
            SpendingInsight(kind: .above, categoryId: UUID(), name: "Dining", current: 250, usual: 70),
            SpendingInsight(kind: .below, categoryId: UUID(), name: "Dining", current: 10, usual: 70),
            SpendingInsight(kind: .onTrack, categoryId: UUID(), name: "Dining", current: 70, usual: 70),
            SpendingInsight(kind: .newMerchant, name: "Costco", current: 240, usual: 0, count: 3),
        ]
        for line in texts(samples) {
            for w in words { XCTAssertFalse(line.lowercased().contains(w), "\(line) has \(w)") }
        }
        XCTAssertEqual(Insights.whole(TestSupport.dec("179.5")), 180)
        XCTAssertEqual(Insights.whole(TestSupport.dec("-179.5")), -180)
    }
}
