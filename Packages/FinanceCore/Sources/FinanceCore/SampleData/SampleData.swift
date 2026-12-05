import Foundation

/// Generated demo data for onboarding / "Load sample data".
public struct SampleDataSet: Sendable {
    public var accounts: [Account]
    public var transactions: [Transaction]
    public var recurringRules: [RecurringRule]
    public var budgets: [Budget]
    /// Recorded values of the sample investment accounts (portfolio P1).
    public var valuations: [Valuation]
    /// The positions of the Brokerage's latest value (portfolio P2, PORT-P2-26).
    public var holdings: [Holding]

    public init(accounts: [Account], transactions: [Transaction], recurringRules: [RecurringRule], budgets: [Budget],
                valuations: [Valuation] = [], holdings: [Holding] = []) {
        self.accounts = accounts
        self.transactions = transactions
        self.recurringRules = recurringRules
        self.budgets = budgets
        self.valuations = valuations
        self.holdings = holdings
    }
}

/// Deterministic, realistic ~6 months of one household's money (the current month to date + 5 full
/// months before it). Same inputs + seed -> identical output, including every UUID; nothing reads
/// the system clock or system randomness.
///
/// - Accounts: Checking (opening 2400), Savings (8000), Credit Card (0), Cash (60); Brokerage and 401(k)
///   with month-end values; (A3) Rocket Mortgage (a loan with a statement update every month) and Home
///   (a property with two estimates).
/// - Biweekly salary (Fridays), monthly mortgage/HOA/utilities/phone/internet, Netflix, Spotify, gym,
///   groceries, restaurants, coffee, gas, occasional shopping/entertainment/healthcare, one trip,
///   monthly card payoff (checking -> card, pays the full balance), savings transfer and ATM cash.
/// - Categories are matched case-insensitively BY NAME against `categories` (default seed names);
///   a missing name leaves the transaction uncategorized.
/// - Rules: only salary (autoCreate) and mortgage (remind), both with `lastProcessedDate = asOf`
///   so nothing is re-generated; everything else is left for `RecurringDetector` to find.
/// - Investments (portfolio P1): "Brokerage" (kind brokerage, a $300 monthly transfer from
///   Checking on the 6th, rule autoCreate) and "401(k)" (payroll-funded, no logged flows), each with
///   a value at the start and at every month end before this month. Drawn from a SECOND generator
///   (seed-derived) after everything else, so the rest of the set is exactly what it was before.
/// - Holdings (portfolio P2): the Brokerage's latest value is made of 5 holdings (2 ETFs, a stock
///   with fractional shares to 8 dp, a bond fund, cash) that add up to it exactly. Drawn last from
///   the same second generator, so nothing earlier changed.
/// - Budgets for up to 6 categories, sized from this month's spend so some are under / approaching /
///   over (when the month has spend in them yet).
/// - Transactions are dated at noon (today's are clamped to `asOf`), never after `asOf`;
///   `createdAt`/`updatedAt` = the transaction date; `needsReview` = false.
public enum SampleData {
    public static func generate(asOf: Date, calendar: Calendar, categories: [Category], seed: UInt64 = 42) -> SampleDataSet {
        var g = Generator(asOf: asOf, calendar: calendar, categories: categories, seed: seed)
        return g.run()
    }
}

// MARK: - PRNG

/// SplitMix64 (public-domain reference algorithm). Platform-independent and stable.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }

    mutating func chance(_ p: Double) -> Bool { unit() < p }

    /// Uniform in `range` (inclusive).
    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let width = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % width)
    }

    /// Money uniform in [lo, hi] with cent precision, as an exact Decimal.
    mutating func money(_ lo: Decimal, _ hi: Decimal) -> Decimal {
        let loC = NSDecimalNumber(decimal: lo * 100).intValue
        let hiC = NSDecimalNumber(decimal: hi * 100).intValue
        return Decimal(int(loC...hiC)) / 100
    }

    mutating func pick<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }

    /// Version-4 UUID built from PRNG bits.
    mutating func uuid() -> UUID {
        let a = next(), b = next()
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8(truncatingIfNeeded: a >> (UInt64(i) * 8))
            bytes[8 + i] = UInt8(truncatingIfNeeded: b >> (UInt64(i) * 8))
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

// MARK: - Generator

private struct Generator {
    let asOf: Date
    let calendar: Calendar
    var rng: SplitMix64
    let categoryIds: [String: UUID]
    let categories: [Category]

    var accounts: [Account] = []
    var transactions: [Transaction] = []
    var cardOwed: Decimal = 0

    init(asOf: Date, calendar: Calendar, categories: [Category], seed: UInt64) {
        self.asOf = asOf
        self.calendar = calendar
        self.categories = categories
        rng = SplitMix64(seed: seed)
        var ids: [String: UUID] = [:]
        // Non-archived first so an archived duplicate name never wins.
        for c in categories.filter({ !$0.isArchived }) + categories.filter(\.isArchived) {
            let k = c.name.trimmingCharacters(in: .whitespaces).lowercased()
            if ids[k] == nil { ids[k] = c.id }
        }
        categoryIds = ids
    }

    func cat(_ names: String...) -> UUID? {
        for n in names { if let id = categoryIds[n.lowercased()] { return id } }
        return nil
    }

    mutating func run() -> SampleDataSet {
        let today = calendar.startOfDay(for: asOf)
        let thisMonth = calendar.dateInterval(of: .month, for: asOf)?.start ?? today
        let start = calendar.date(byAdding: .month, value: -5, to: thisMonth) ?? thisMonth

        let checking = Account(id: rng.uuid(), name: "Checking", type: .checking, openingBalance: 2400, sortOrder: 0, createdAt: start)
        let savings = Account(id: rng.uuid(), name: "Savings", type: .savings, openingBalance: 8000, sortOrder: 1, createdAt: start)
        let card = Account(id: rng.uuid(), name: "Credit Card", type: .creditCard, openingBalance: 0, sortOrder: 2, createdAt: start)
        let cash = Account(id: rng.uuid(), name: "Cash", type: .cash, openingBalance: 60, sortOrder: 3, createdAt: start)
        accounts = [checking, savings, card, cash]

        // First payday = first Friday on/after start (Gregorian weekday 6).
        var firstPayday = start
        while calendar.component(.weekday, from: firstPayday) != 6 {
            firstPayday = calendar.date(byAdding: .day, value: 1, to: firstPayday)!
        }
        let salaryRule = RecurringRule(
            id: rng.uuid(), name: "Salary", amount: Decimal(string: "3150.00")!, type: .income,
            categoryId: cat("Salary", "Income"), accountId: checking.id, merchant: "Acme Corp Payroll",
            frequency: .biweekly, startDate: noon(firstPayday), mode: .autoCreate, lastProcessedDate: asOf)
        let mortgageRule = RecurringRule(
            id: rng.uuid(), name: "Mortgage", amount: Decimal(string: "2150.00")!, type: .expense,
            categoryId: cat("Mortgage", "Housing"), accountId: checking.id, merchant: "Rocket Mortgage",
            frequency: .monthly, startDate: noon(start), mode: .remind, lastProcessedDate: asOf)

        var tripDays: Set<Int> = []
        let tripMonth = calendar.date(byAdding: .month, value: 2, to: start)!
        let tripStartDay = rng.int(8...18)
        for d in tripStartDay...(tripStartDay + 3) { tripDays.insert(d) }

        var day = start
        while day <= today {
            let dom = calendar.component(.day, from: day)
            let weekday = calendar.component(.weekday, from: day)
            let monthStart = calendar.dateInterval(of: .month, for: day)!.start
            let daysSinceStart = calendar.dateComponents([.day], from: firstPayday, to: day).day ?? -1

            // Income
            if daysSinceStart >= 0 && daysSinceStart % 14 == 0 {
                add(day, salaryRule.amount, .income, salaryRule.categoryId, salaryRule.merchant, checking.id,
                    ruleId: salaryRule.id)
            }
            // Fixed monthly bills / transfers
            if dom == 1 {
                add(day, mortgageRule.amount, .expense, mortgageRule.categoryId, mortgageRule.merchant, checking.id,
                    ruleId: mortgageRule.id)
            }
            if dom == 2 { transfer(day, 500, from: checking.id, to: savings.id, "Transfer to Savings") }
            if dom == 3 { cardSpend(day, Decimal(string: "24.99")!, cat("Fitness", "Gym", "Subscriptions"), "Planet Fitness", card.id) }
            if dom == 5 { cardSpend(day, Decimal(string: "15.49")!, cat("Subscriptions", "Entertainment"), "Netflix", card.id) }
            if dom == 8 { cardSpend(day, Decimal(string: "79.99")!, cat("Utilities"), "Comcast Xfinity", card.id) }
            if dom == 10 { transfer(day, 100, from: checking.id, to: cash.id, "ATM Withdrawal") }
            if dom == 12 { cardSpend(day, Decimal(string: "85.00")!, cat("Utilities"), "Verizon Wireless", card.id) }
            if dom == 15 { add(day, Decimal(string: "325.00")!, .expense, cat("HOA", "Housing"), "Oak Ridge HOA", checking.id) }
            if dom == 20 { add(day, rng.money(95, 165), .expense, cat("Utilities"), "PG&E", checking.id) }
            if dom == 22 { cardSpend(day, Decimal(string: "11.99")!, cat("Subscriptions", "Entertainment"), "Spotify", card.id) }
            if dom == 25 && cardOwed > 0 {
                transfer(day, cardOwed, from: checking.id, to: card.id, "Credit Card Payment")
                cardOwed = 0
            }

            // Variable spending
            if rng.chance(0.17) {
                let store = rng.pick(["Whole Foods", "Costco", "Trader Joe's"])
                let amount: Decimal
                switch store {
                case "Costco": amount = rng.money(60, 280)
                case "Whole Foods": amount = rng.money(25, 190)
                default: amount = rng.money(18, 110)
                }
                cardSpend(day, amount, cat("Groceries", "Food"), store, card.id)
            }
            if rng.chance(0.28) {
                let place = rng.pick(["Chipotle", "Thai Basil", "Olive Garden", "Sushi Zen", "Burger Joint"])
                cardSpend(day, rng.money(14, 95), cat("Restaurants", "Food"), place, card.id)
            }
            if rng.chance(0.5) {
                if rng.chance(0.3) {
                    add(day, rng.money(4, 7), .expense, cat("Coffee", "Food"), "Blue Bottle Coffee", cash.id)
                } else {
                    cardSpend(day, rng.money(Decimal(string: "4.25")!, Decimal(string: "7.85")!), cat("Coffee", "Food"),
                              "Starbucks", card.id)
                }
            }
            if weekday == 7 && rng.chance(0.4) {
                add(day, rng.money(12, 35), .expense, cat("Groceries", "Food"), "Farmers Market", cash.id)
            }
            if rng.chance(0.1) {
                cardSpend(day, rng.money(30, 70), cat("Gas", "Transportation"), rng.pick(["Shell", "Chevron"]), card.id)
            }
            if rng.chance(0.08) { cardSpend(day, rng.money(12, 150), cat("Shopping"), "Amazon", card.id) }
            if rng.chance(0.035) { cardSpend(day, rng.money(25, 120), cat("Shopping"), "Target", card.id) }
            if rng.chance(0.03) { cardSpend(day, rng.money(24, 48), cat("Entertainment"), "AMC Theatres", card.id) }
            if rng.chance(0.04) { cardSpend(day, rng.money(8, 60), cat("Healthcare"), "CVS Pharmacy", card.id) }

            // Occasional
            let monthIndex = calendar.dateComponents([.month], from: start, to: monthStart).month ?? 0
            if (monthIndex == 1 || monthIndex == 4) && dom == 17 {
                cardSpend(day, 30, cat("Healthcare"), "Bay Area Medical", card.id)
            }
            if monthStart == tripMonth && tripDays.contains(dom) {
                if dom == tripStartDay {
                    cardSpend(day, rng.money(380, 520), cat("Travel"), "Delta Air Lines", card.id)
                } else if dom == tripStartDay + 3 {
                    cardSpend(day, rng.money(290, 410), cat("Travel"), "Marriott", card.id)
                }
            }

            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }

        let budgets = makeBudgets(month: thisMonth)
        let investing = addInvestments(start: start, today: today, checkingId: checking.id)
        let debtAndHome = addMortgageAndHome(start: start, today: today)
        return SampleDataSet(accounts: accounts, transactions: transactions,
                             recurringRules: [salaryRule, mortgageRule, investing.rule], budgets: budgets,
                             valuations: investing.valuations + debtAndHome, holdings: investing.holdings)
    }

    /// A3 (ACC-26, §5.4): the mortgage the monthly "Mortgage" expense pays (D-2: the payment stays an
    /// expense from checking) and the home, each with balance updates — the mortgage's from its
    /// statement on the 1st of every month (what is owed, stored negative), the home's estimate twice.
    /// Their own PRNG, appended last: no earlier id or amount changes.
    mutating func addMortgageAndHome(start: Date, today: Date) -> [Valuation] {
        var r = SplitMix64(seed: rng.next() ^ 0x40A3_D3B7_0000_0001)
        let mortgage = Account(id: r.uuid(), name: "Rocket Mortgage", type: .loan, sortOrder: 6, createdAt: start,
                               investmentKindRaw: LoanKind.mortgage.rawValue, institution: "Rocket Mortgage")
        let home = Account(id: r.uuid(), name: "Home", type: .property, sortOrder: 7, createdAt: start,
                           investmentKindRaw: PropertyKind.home.rawValue)
        accounts += [mortgage, home]
        var valuations: [Valuation] = []
        var owed: Decimal = 312_400
        var day = start
        while day <= today {
            let date = stamp(day)
            valuations.append(Valuation(id: r.uuid(), accountId: mortgage.id, date: date, value: -owed,
                                        sourceRaw: Valuation.balanceSource, createdAt: date, updatedAt: date))
            owed -= 710
            guard let next = calendar.date(byAdding: .month, value: 1, to: day) else { break }
            day = next
        }
        let homeDays = [start, calendar.date(byAdding: .month, value: 3, to: start)!].filter { $0 <= today }
        for (i, d) in homeDays.enumerated() {
            let date = stamp(d)
            valuations.append(Valuation(id: r.uuid(), accountId: home.id, date: date, value: i == 0 ? 485_000 : 492_500,
                                        sourceRaw: Valuation.balanceSource, createdAt: date, updatedAt: date))
        }
        return valuations
    }

    /// Two investment accounts with month-end values. Uses its own PRNG so adding them changed no
    /// earlier id or amount.
    mutating func addInvestments(start: Date, today: Date, checkingId: UUID)
        -> (rule: RecurringRule, valuations: [Valuation], holdings: [Holding]) {
        var r = SplitMix64(seed: rng.next() ^ 0x1D4F_5A11_7E57_0001)
        let brokerage = Account(id: r.uuid(), name: "Brokerage", type: .investment, sortOrder: 4, createdAt: start,
                                investmentKindRaw: InvestmentKind.brokerage.rawValue)
        let retirement = Account(id: r.uuid(), name: "401(k)", type: .investment, sortOrder: 5, createdAt: start,
                                 investmentKindRaw: InvestmentKind.retirement401k.rawValue)
        accounts += [brokerage, retirement]
        let contribution: Decimal = 300
        let ruleStart = calendar.date(byAdding: .day, value: 5, to: start)!
        let rule = RecurringRule(id: r.uuid(), name: "Invest", amount: contribution, type: .transfer, categoryId: nil,
                                 accountId: checkingId, toAccountId: brokerage.id, merchant: "Transfer to Brokerage",
                                 frequency: .monthly, startDate: noon(ruleStart), mode: .autoCreate, lastProcessedDate: asOf)

        // Value days: the start, then the last day of every full month before this one.
        var valueDays = [start]
        var monthStart = start
        while let next = calendar.date(byAdding: .month, value: 1, to: monthStart), next <= today {
            if let lastDay = calendar.date(byAdding: .day, value: -1, to: next), lastDay > start { valueDays.append(lastDay) }
            monthStart = next
        }
        var brokerageValue: Decimal = 42_000
        var retirementValue: Decimal = 96_000
        var valuations: [Valuation] = []
        var previousDay: Date?
        for day in valueDays {
            if let previousDay {
                // Contributions logged since the previous value (the 6th of each month in between).
                var d = calendar.date(byAdding: .day, value: 1, to: previousDay)!
                while d <= day {
                    if calendar.component(.day, from: d) == 6 { brokerageValue += contribution }
                    d = calendar.date(byAdding: .day, value: 1, to: d)!
                }
                brokerageValue = Valuation.normalize(brokerageValue * (1 + Decimal(r.int(-200...300)) / 10_000))
                retirementValue = Valuation.normalize(retirementValue * (1 + Decimal(r.int(-150...350)) / 10_000))
            }
            let date = stamp(day)
            valuations.append(Valuation(id: r.uuid(), accountId: brokerage.id, date: date, value: brokerageValue,
                                        createdAt: date, updatedAt: date))
            valuations.append(Valuation(id: r.uuid(), accountId: retirement.id, date: date, value: retirementValue,
                                        createdAt: date, updatedAt: date))
            previousDay = day
        }
        // The monthly transfers themselves (6th of each month, never after asOf).
        var d = ruleStart
        while d <= today {
            let date = stamp(d)
            transactions.append(Transaction(id: r.uuid(), date: date, amount: contribution, type: .transfer,
                                            merchant: rule.merchant, accountId: checkingId, toAccountId: brokerage.id,
                                            recurringRuleId: rule.id, createdAt: date, updatedAt: date))
            d = calendar.date(byAdding: .month, value: 1, to: d)!
        }
        let latest = valuations.last { $0.accountId == brokerage.id }
        let holdings = latest.map { makeHoldings(for: $0, rng: &r) } ?? []
        return (rule, valuations, holdings)
    }

    /// Four securities sized from fixed weights at drawn prices (quantity rounded to its own dp,
    /// value = quantity × price to cents), and cash = the rest, so Σ = the valuation's value exactly.
    func makeHoldings(for valuation: Valuation, rng r: inout SplitMix64) -> [Holding] {
        // (symbol, name, weight %, price range, quantity dp)
        let plan: [(String, String, Decimal, Decimal, Decimal, Int16)] = [
            ("VTI", "Vanguard Total Stock Market ETF", 50, 240, 260, 3),
            ("VXUS", "Vanguard Total International Stock ETF", 20, 58, 66, 4),
            ("AAPL", "Apple Inc", 10, 210, 240, 8),
            ("BND", "Vanguard Total Bond Market ETF", 15, 70, 76, 3),
        ]
        var holdings: [Holding] = []
        var sum: Decimal = 0
        for (order, item) in plan.enumerated() {
            let price = r.money(item.3, item.4)
            var raw = valuation.value * item.2 / 100 / price
            var quantity = Decimal()
            NSDecimalRound(&quantity, &raw, Int(item.5), .down)
            let value = Valuation.normalize(quantity * price)
            sum += value
            holdings.append(Holding(id: r.uuid(), valuationId: valuation.id, accountId: valuation.accountId,
                                    symbol: item.0, name: item.1,
                                    quantityText: DecimalText.canonicalSigned(quantity.description) ?? "",
                                    priceText: DecimalText.canonicalSigned(price.description) ?? "",
                                    value: value, kindRaw: HoldingKind.security.rawValue, sortOrder: order,
                                    createdAt: valuation.createdAt))
        }
        holdings.append(Holding(id: r.uuid(), valuationId: valuation.id, accountId: valuation.accountId,
                                symbol: "SPAXX", name: "Government Money Market",
                                value: valuation.value - sum, kindRaw: HoldingKind.cash.rawValue,
                                sortOrder: plan.count, createdAt: valuation.createdAt))
        return holdings
    }

    // MARK: Helpers

    func noon(_ day: Date) -> Date {
        calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
    }

    /// Noon of `day`, but never after `asOf` (today's transactions).
    func stamp(_ day: Date) -> Date { min(noon(day), asOf) }

    mutating func add(_ day: Date, _ amount: Decimal, _ type: TransactionType, _ categoryId: UUID?, _ merchant: String,
                      _ accountId: UUID, toAccountId: UUID? = nil, ruleId: UUID? = nil) {
        let date = stamp(day)
        transactions.append(Transaction(id: rng.uuid(), date: date, amount: amount, type: type,
                                        categoryId: type == .transfer ? nil : categoryId, merchant: merchant,
                                        accountId: accountId, toAccountId: toAccountId, recurringRuleId: ruleId,
                                        createdAt: date, updatedAt: date))
    }

    mutating func cardSpend(_ day: Date, _ amount: Decimal, _ categoryId: UUID?, _ merchant: String, _ cardId: UUID) {
        add(day, amount, .expense, categoryId, merchant, cardId)
        cardOwed += amount
    }

    mutating func transfer(_ day: Date, _ amount: Decimal, from: UUID, to: UUID, _ label: String) {
        add(day, amount, .transfer, nil, label, from, toAccountId: to)
    }

    /// (category names, target spent/limit ratio). < 0.8 under, 0.8–1 approaching, > 1 over.
    mutating func makeBudgets(month: Date) -> [Budget] {
        let plan: [([String], Decimal)] = [
            (["Groceries"], Decimal(string: "0.6")!),
            (["Restaurants"], Decimal(string: "0.9")!),
            (["Shopping"], Decimal(string: "1.25")!),
            (["Gas"], Decimal(string: "0.5")!),
            (["Coffee"], Decimal(string: "0.88")!),
            (["Utilities"], Decimal(string: "0.7")!),
        ]
        let calc = BudgetCalculator(calendar: calendar)
        let previousMonth = calendar.date(byAdding: .month, value: -1, to: month) ?? month
        var budgets: [Budget] = []
        var used = Set<UUID>()
        for (names, ratio) in plan {
            let ids = categoryIds
            guard let id = names.lazy.compactMap({ ids[$0.lowercased()] }).first, !used.contains(id) else { continue }
            used.insert(id)
            var spent = calc.spent(categoryId: id, categories: categories, transactions: transactions, month: month)
            var r = ratio
            if spent == 0 {
                // Nothing yet this month: size from last month at a comfortable 0.7 so it reads "under".
                spent = calc.spent(categoryId: id, categories: categories, transactions: transactions, month: previousMonth)
                r = Decimal(string: "0.7")!
            }
            var raw = spent / r
            var limit = Decimal()
            // Round toward keeping the intended status: up for under/approaching, down for over.
            NSDecimalRound(&limit, &raw, 0, r > 1 ? .down : .up)
            if limit < 1 { limit = spent > 0 ? max(1, limit) : 50 }
            budgets.append(Budget(id: rng.uuid(), categoryId: id, monthlyLimit: limit))
        }
        return budgets
    }
}
