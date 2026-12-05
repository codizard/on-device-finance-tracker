import Foundation

/// The period of the "Me & partner" household view (HOUSE1): one chosen month, the last three months
/// (this one and the two before it, as Reports' "Last 3 months") or this year (January through the end
/// of this month, as Reports' "This year").
public enum HouseholdPeriod: Hashable, Sendable {
    /// The calendar month containing this date.
    case month(Date)
    case lastThreeMonths
    case thisYear

    /// `[start, end)`.
    public func interval(now: Date, calendar: Calendar) -> DateInterval {
        let current = calendar.dateInterval(of: .month, for: now)
            ?? DateInterval(start: calendar.startOfDay(for: now), duration: 86_400)
        switch self {
        case .month(let date):
            return calendar.dateInterval(of: .month, for: date) ?? current
        case .lastThreeMonths:
            let start = calendar.date(byAdding: .month, value: -2, to: current.start) ?? current.start
            return DateInterval(start: start, end: current.end)
        case .thisYear:
            let start = calendar.dateInterval(of: .year, for: now)?.start ?? current.start
            return DateInterval(start: start, end: current.end)
        }
    }

    /// The months to choose from, newest first: every month with a transaction up to this one, and
    /// this one (a typo date in the future adds none).
    public static func months(transactions: [Transaction], now: Date, calendar: Calendar) -> [Date] {
        months(dates: transactions.map(\.date), now: now, calendar: calendar)
    }

    /// The same list from the transactions' dates.
    public static func months(dates: [Date], now: Date, calendar: Calendar) -> [Date] {
        guard let current = calendar.dateInterval(of: .month, for: now)?.start else { return [] }
        var months: Set<Date> = [current]
        for date in dates {
            if let start = calendar.dateInterval(of: .month, for: date)?.start, start <= current { months.insert(start) }
        }
        return months.sorted(by: >)
    }
}

/// "Me & partner" (HOUSE1): each person's income, spending and saved, by the owner of the account the
/// money moved in (Belongs to: Me / Partner / Joint). Read-only; nothing is ever stored or split.
///
/// Rules (PRODUCT.md "HOUSE1 — as built"):
/// - A transaction belongs to the owner of its account, archived accounts included (the money moved
///   then). A transaction whose account is unknown is not counted (nobody's).
/// - Joint accounts are their own column, never split. `jointHalf` is a display-only view of what
///   half of the joint spending would be (the odd cent goes to the partner's half, so the two halves
///   always add up to the joint spending exactly).
/// - Spending = expenses, minus refunds. A refund is an income whose category (rolled up to its
///   parent) is not in the group named "Income" — the same rule as `Insights` — and lowers that
///   person's spending in that category, never below 0. Income = every other income.
/// - Transfers are never income or spending. A transfer between accounts of two different owners
///   (Me → Joint, Partner → Me, …) is listed as "moved between you"; within one owner it is ignored.
/// - Shared costs: expenses tagged `shared` (case and spaces ignored) paid from a personal account,
///   per month, minus refunds tagged `shared` (never below 0). Shared costs paid from a joint account
///   are already the Joint column's; their total is `sharedFromJoint`.
/// - Categories are rolled up to their parent (as Top spending); a dangling id is Uncategorized.
public struct HouseholdReport: Hashable, Sendable {
    /// One column: a person's (or the joint accounts') money in the period.
    public struct Column: Hashable, Sendable {
        public var owner: AccountOwner
        public var income: Decimal
        public var spending: Decimal
        public var saved: Decimal { income - spending }
        /// Spending per category (children rolled up, refunds netted), largest first, only amounts > 0.
        public var categories: [CategorySpend]

        public init(owner: AccountOwner, income: Decimal = 0, spending: Decimal = 0, categories: [CategorySpend] = []) {
            self.owner = owner
            self.income = income
            self.spending = spending
            self.categories = categories
        }

        public var hasActivity: Bool { income != 0 || spending != 0 }
    }

    /// Money moved by transfer from one owner's account to another's.
    public struct Move: Hashable, Sendable, Identifiable {
        public var from: AccountOwner
        public var to: AccountOwner
        public var amount: Decimal
        public var count: Int
        public var id: String { "\(from.rawValue)>\(to.rawValue)" }
    }

    /// One month of shared costs paid from personal accounts.
    public struct SharedMonth: Hashable, Sendable, Identifiable {
        /// Start of the month.
        public var month: Date
        public var me: Decimal
        public var partner: Decimal
        public var id: Date { month }

        /// "Sam paid $240 of shared costs, you paid $410." Factual: who paid, never who owes.
        public func text(partnerName: String, money: (Decimal) -> String) -> String {
            "\(partnerName) paid \(money(partner)) of shared costs, you paid \(money(me))."
        }
    }

    /// The tag that marks a cost for both people.
    public static let sharedTag = "shared"
    /// Top categories shown per person.
    public static let categoryCount = 5

    public var interval: DateInterval
    public var me: Column
    public var partner: Column
    public var joint: Column
    /// Largest first.
    public var moves: [Move]
    /// Newest month first; only months with a shared cost.
    public var shared: [SharedMonth]
    /// Shared-tagged spending paid from joint accounts (refunds netted).
    public var sharedFromJoint: Decimal

    public var columns: [Column] { [me, partner, joint] }
    public var totalIncome: Decimal { me.income + partner.income + joint.income }
    public var totalSpending: Decimal { me.spending + partner.spending + joint.spending }
    public var totalSaved: Decimal { totalIncome - totalSpending }
    public var hasActivity: Bool { columns.contains(where: \.hasActivity) || !moves.isEmpty }

    /// Display only ("Split joint 50/50"): half of the joint spending for each person, to the cent;
    /// `me + partner == joint.spending` exactly.
    public var jointHalf: (me: Decimal, partner: Decimal) {
        var half = joint.spending / 2
        var rounded = Decimal()
        NSDecimalRound(&rounded, &half, 2, .down)
        return (rounded, joint.spending - rounded)
    }

    public init(interval: DateInterval, me: Column, partner: Column, joint: Column, moves: [Move],
                shared: [SharedMonth], sharedFromJoint: Decimal) {
        self.interval = interval
        self.me = me
        self.partner = partner
        self.joint = joint
        self.moves = moves
        self.shared = shared
        self.sharedFromJoint = sharedFromJoint
    }

    public static func make(accounts: [Account], transactions: [Transaction], categories: [Category],
                            period: HouseholdPeriod, now: Date, calendar: Calendar) -> HouseholdReport {
        make(accounts: accounts, transactions: transactions, categories: categories,
             in: period.interval(now: now, calendar: calendar), calendar: calendar)
    }

    public static func make(accounts: [Account], transactions: [Transaction], categories: [Category],
                            in interval: DateInterval, calendar: Calendar) -> HouseholdReport {
        let owners = Dictionary(accounts.map { ($0.id, $0.owner) }, uniquingKeysWith: { a, _ in a })
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        /// Rolled-up key: the parent when it exists; a dangling id is Uncategorized (Reports' rule).
        func key(_ categoryId: UUID?) -> UUID? {
            guard let id = categoryId, let c = byId[id] else { return nil }
            if let pid = c.parentId, byId[pid] != nil { return pid }
            return id
        }
        func isRefund(_ t: Transaction) -> Bool {
            guard t.type == .income, let groupId = key(t.categoryId), let group = byId[groupId] else { return false }
            return group.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Income") != .orderedSame
        }

        var income: [AccountOwner: Decimal] = [:]
        var spend: [AccountOwner: [UUID?: Decimal]] = [:]
        var moves: [String: Move] = [:]
        // Shared: owner → month start → net amount.
        var shared: [AccountOwner: [Date: Decimal]] = [:]

        for t in transactions where Reports.contains(interval, t.date) {
            guard let owner = owners[t.accountId] else { continue }
            switch t.type {
            case .transfer:
                guard let to = t.toAccountId, let toOwner = owners[to], toOwner != owner else { continue }
                let id = "\(owner.rawValue)>\(toOwner.rawValue)"
                var move = moves[id] ?? Move(from: owner, to: toOwner, amount: 0, count: 0)
                move.amount += t.amount
                move.count += 1
                moves[id] = move
            case .income where !isRefund(t):
                income[owner, default: 0] += t.amount
            case .income, .expense:
                let signed = t.type == .expense ? t.amount : -t.amount
                spend[owner, default: [:]][key(t.categoryId), default: 0] += signed
                if YearSummary.hasTag(t, sharedTag), let month = calendar.dateInterval(of: .month, for: t.date)?.start {
                    shared[owner, default: [:]][month, default: 0] += signed
                }
            }
        }

        func column(_ owner: AccountOwner) -> Column {
            let nets = (spend[owner] ?? [:]).mapValues { max($0, 0) }
            let total = nets.values.reduce(Decimal(0), +)
            let rows = nets.filter { $0.value > 0 }.map { k, amount -> CategorySpend in
                let c = k.flatMap { byId[$0] }
                return CategorySpend(categoryId: k, name: c?.name ?? Reports.uncategorizedName,
                                     colorHex: c?.colorHex ?? Reports.uncategorizedColorHex, amount: amount,
                                     fraction: total > 0 ? amount / total : 0)
            }.sorted {
                if $0.amount != $1.amount { return $0.amount > $1.amount }
                return $0.name.lowercased() < $1.name.lowercased()
            }
            return Column(owner: owner, income: income[owner] ?? 0, spending: total, categories: rows)
        }

        let me = shared[.me] ?? [:]
        let partner = shared[.partner] ?? [:]
        let sharedMonths = Set(me.keys).union(partner.keys).compactMap { month -> SharedMonth? in
            let line = SharedMonth(month: month, me: max(me[month] ?? 0, 0), partner: max(partner[month] ?? 0, 0))
            return line.me > 0 || line.partner > 0 ? line : nil
        }.sorted { $0.month > $1.month }
        let fromJoint = (shared[.joint] ?? [:]).values.reduce(Decimal(0)) { $0 + max($1, 0) }

        let order: [AccountOwner] = AccountOwner.allCases
        return HouseholdReport(
            interval: interval, me: column(.me), partner: column(.partner), joint: column(.joint),
            moves: moves.values.sorted {
                if $0.amount != $1.amount { return $0.amount > $1.amount }
                let a = (order.firstIndex(of: $0.from) ?? 0, order.firstIndex(of: $0.to) ?? 0)
                let b = (order.firstIndex(of: $1.from) ?? 0, order.firstIndex(of: $1.to) ?? 0)
                return a < b
            },
            shared: sharedMonths, sharedFromJoint: fromJoint)
    }
}
