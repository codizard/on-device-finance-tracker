import Foundation

// Portfolio P3 — Performance (docs/requirements/PORTFOLIO.md §9, PRODUCT.md "P3 — as built").
// Read-only rules over what the user's positions files and recorded values already hold. Nothing
// here is stored, and no number is ever guessed: "wrong gains are worse than none".

/// One holding with its gain, when its positions file gave a cost basis.
public struct HoldingGain: Hashable, Sendable, Identifiable {
    public var holding: Holding
    /// The file's TOTAL cost basis, exact (`DecimalText.decimal` of the stored text); nil when the
    /// file had none, or the stored text isn't a number this build can read (never guessed).
    public var costBasis: Decimal?
    /// `value − costBasis`, exact; nil without a cost basis or for cash / pending lines.
    public var gain: Decimal?
    /// `gain / |costBasis|`, exact (rounded only for display, `Performance.percentText`); nil when
    /// there is no gain or the basis is 0.
    public var gainFraction: Decimal?

    public var id: UUID { holding.id }
    /// Securities can have a gain; cash and pending lines never do (they are not counted in M).
    public var countsForGain: Bool { Performance.countsForGain(holding) }
}

/// The gain of a set of holdings, only over the holdings that have a cost basis ("Gain for N of M
/// holdings"). Never a guessed basis for the others.
public struct GainSummary: Hashable, Sendable {
    /// N: securities whose file gave a cost basis.
    public var holdingsWithBasis: Int
    /// M: securities (cash and pending lines have no gain and are not counted).
    public var holdingsCounted: Int
    /// Σ cost basis of the N holdings.
    public var costBasis: Decimal
    /// Σ value of the same N holdings.
    public var value: Decimal
    /// `value − costBasis`.
    public var gain: Decimal { value - costBasis }
    /// `gain / |costBasis|`; nil when there is no basis or it adds up to 0.
    public var gainFraction: Decimal? { Performance.fraction(gain, of: costBasis) }
    /// True when N > 0 (there is a gain to show).
    public var hasGain: Bool { holdingsWithBasis > 0 }
    /// True when every security has a cost basis.
    public var isComplete: Bool { holdingsWithBasis == holdingsCounted }

    public static let empty = GainSummary(holdingsWithBasis: 0, holdingsCounted: 0, costBasis: 0, value: 0)

    public init(holdingsWithBasis: Int, holdingsCounted: Int, costBasis: Decimal, value: Decimal) {
        self.holdingsWithBasis = holdingsWithBasis
        self.holdingsCounted = holdingsCounted
        self.costBasis = costBasis
        self.value = value
    }

    /// Adds another summary (accounts → all investments).
    public static func + (a: GainSummary, b: GainSummary) -> GainSummary {
        GainSummary(holdingsWithBasis: a.holdingsWithBasis + b.holdingsWithBasis,
                    holdingsCounted: a.holdingsCounted + b.holdingsCounted,
                    costBasis: a.costBasis + b.costBasis, value: a.value + b.value)
    }

    /// "Gain for all 5 holdings" / "Gain for 3 of 5 holdings" / "No cost basis in your positions
    /// files" (nothing to show; never a guessed one).
    public var coverageText: String {
        if holdingsWithBasis == 0 { return "No cost basis in your positions files" }
        let noun = holdingsCounted == 1 ? "holding" : "holdings"
        if isComplete { return holdingsCounted == 1 ? "Gain for 1 holding" : "Gain for all \(holdingsCounted) \(noun)" }
        return "Gain for \(holdingsWithBasis) of \(holdingsCounted) \(noun)"
    }
}

/// A small, conservative asset class from the security's name and symbol. What isn't clearly one
/// of the first four is Other — never guessed into a class.
public enum AssetClass: String, CaseIterable, Hashable, Sendable {
    case stocks
    case etfs
    case bonds
    case cash
    case other

    public var title: String {
        switch self {
        case .stocks: return "Stocks"
        case .etfs: return "ETFs"
        case .bonds: return "Bonds"
        case .cash: return "Cash"
        case .other: return "Other"
        }
    }
}

/// One class of an allocation.
public struct AllocationSlice: Hashable, Sendable, Identifiable {
    public var assetClass: AssetClass
    /// Σ holding values of the class (exact; a pending line can make cash negative).
    public var value: Decimal
    /// `value / total`, exact; nil when the total isn't positive.
    public var fraction: Decimal?
    public var holdings: Int
    public var id: AssetClass { assetClass }
}

/// An allocation of the latest positions: per account, or across every investment account.
public struct Allocation: Hashable, Sendable {
    /// Non-empty classes only, in `AssetClass` order (Stocks, ETFs, Bonds, Cash, Other).
    public var slices: [AllocationSlice]
    /// Σ holding values (= Σ slice values).
    public var total: Decimal
    /// The holdings dates used (oldest and newest; equal for one account).
    public var oldestDate: Date?
    public var newestDate: Date?
    /// Non-archived investment accounts whose latest positions are in it, and those with none
    /// (value only: not broken down).
    public var accountsCovered: Int
    public var accountsWithoutHoldings: Int
    /// Accounts whose value was updated after their holdings' day (the holdings are older).
    public var accountsWithNewerValue: Int

    public var isEmpty: Bool { slices.isEmpty }
}

/// "Change over time" of an investment account between two recorded values: the change, split into
/// money in / out the user logged in the app and the rest (market change, and anything not logged).
public struct ValueChange: Hashable, Sendable {
    public var start: Valuation
    public var end: Valuation
    /// `end.value − start.value`.
    public var change: Decimal { end.value - start.value }
    /// Σ logged money into the account (transfers in, income) dated after the start's day up to the
    /// end's day. ≥ 0.
    public var moneyIn: Decimal
    /// Σ logged money out (transfers out, spending) in the same days, as a negative amount. ≤ 0.
    public var moneyOut: Decimal
    public var netFlows: Decimal { moneyIn + moneyOut }
    /// `change − netFlows`: the market's change and anything the app never saw (payroll
    /// contributions, fees).
    public var marketChange: Decimal { change - netFlows }
}

/// Why a change over time can't be shown, in words.
public enum ValueChangeOutcome: Hashable, Sendable {
    case change(ValueChange)
    /// The account has no recorded value.
    case noValues
    /// One recorded value only (its day): two are needed.
    case oneValue(Valuation)
    /// The chosen start day has no recorded value (any more).
    case noValueOnStartDay(Date)

    public var change: ValueChange? {
        if case let .change(c) = self { return c }
        return nil
    }
}

public enum Performance {
    // MARK: Gains

    /// Securities can have a gain; cash and pending lines never (an unknown kind reads as a
    /// security, like everywhere else).
    public static func countsForGain(_ h: Holding) -> Bool { h.kind == .security }

    /// The holding's exact cost basis: the stored text read as a decimal; nil for "" or text that
    /// isn't a number (kept as stored, never guessed).
    public static func costBasis(of h: Holding) -> Decimal? {
        let text = h.costBasisText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return DecimalText.decimal(text)
    }

    public static func gain(of h: Holding) -> HoldingGain {
        let basis = costBasis(of: h)
        guard countsForGain(h), let basis else {
            return HoldingGain(holding: h, costBasis: basis, gain: nil, gainFraction: nil)
        }
        let gain = h.value - basis
        return HoldingGain(holding: h, costBasis: basis, gain: gain, gainFraction: fraction(gain, of: basis))
    }

    /// N of M over `holdings` (one account's latest positions, or several accounts').
    public static func summary(_ holdings: [Holding]) -> GainSummary {
        var s = GainSummary.empty
        for h in holdings where countsForGain(h) {
            s.holdingsCounted += 1
            guard let basis = costBasis(of: h) else { continue }
            s.holdingsWithBasis += 1
            s.costBasis += basis
            s.value += h.value
        }
        return s
    }

    /// The latest positions of every non-archived investment account (`ValueHistory.holdingsAsOf`),
    /// keyed by account id; accounts without holdings have no entry.
    public static func latestPositions(accounts: [Account], valuations: [Valuation], holdings: [Holding],
                                       calendar: Calendar) -> [UUID: HoldingsAsOf] {
        var out: [UUID: HoldingsAsOf] = [:]
        for a in accounts where a.isValueTracked && !a.isArchived {
            if let asOf = ValueHistory.holdingsAsOf(accountId: a.id, valuations: valuations, holdings: holdings,
                                                    calendar: calendar) {
                out[a.id] = asOf
            }
        }
        return out
    }

    /// Gain across every non-archived investment account's latest positions (the Accounts page's
    /// Investments header line).
    public static func summary(accounts: [Account], valuations: [Valuation], holdings: [Holding],
                               calendar: Calendar) -> GainSummary {
        latestPositions(accounts: accounts, valuations: valuations, holdings: holdings, calendar: calendar)
            .values.reduce(GainSummary.empty) { $0 + summary($1.holdings) }
    }

    /// `part / |whole|`, nil when `whole` is 0.
    static func fraction(_ part: Decimal, of whole: Decimal) -> Decimal? {
        guard whole != 0 else { return nil }
        return part / (whole < 0 ? -whole : whole)
    }

    /// "+12.3%" / "−4.0%" / "0.0%": the fraction × 100 rounded to `digits` places (`.plain`) for
    /// display only. The minus is U+2212, like the app's money.
    public static func percentText(_ fraction: Decimal, digits: Int = 1) -> String {
        var value = fraction * 100, rounded = Decimal()
        NSDecimalRound(&rounded, &value, digits, .plain)
        let magnitude = rounded < 0 ? -rounded : rounded
        var text = DecimalText.canonicalSigned(magnitude.description) ?? "\(magnitude)"
        if digits > 0 {
            let parts = text.split(separator: ".", maxSplits: 1)
            let frac = parts.count > 1 ? String(parts[1]) : ""
            text = String(parts[0]) + "." + frac + String(repeating: "0", count: max(0, digits - frac.count))
        }
        let sign = rounded > 0 ? "+" : rounded < 0 ? "\u{2212}" : ""
        return sign + text + "%"
    }

    /// "12.3%" without a sign: a share of a whole (allocation).
    public static func shareText(_ fraction: Decimal, digits: Int = 1) -> String {
        let t = percentText(fraction, digits: digits)
        return t.hasPrefix("+") ? String(t.dropFirst()) : t
    }

    // MARK: Allocation

    /// Symbols of money market / settlement funds (cash) and of broad ETFs, the only symbols known
    /// without a name. Everything else is decided by its name, or is Other.
    static let cashSymbols: Set<String> = ["SPAXX", "FDRXX", "FZFXX", "SPRXX", "FCASH", "CORE", "VMFXX", "VMRXX",
                                           "SWVXX", "SNVXX", "SNSXX", "QACDS"]
    static let bondETFSymbols: Set<String> = ["BND", "AGG", "BNDX", "TLT", "IEF", "SHY", "SCHZ", "VGIT", "VGSH",
                                              "VCIT", "LQD", "MUB", "TIP", "SGOV", "BIL"]
    static let etfSymbols: Set<String> = ["VTI", "VOO", "VXUS", "VEA", "VWO", "VT", "SPY", "IVV", "QQQ", "ITOT",
                                          "IXUS", "SCHB", "SCHX", "SCHD", "SCHF", "VUG", "VTV", "VIG", "IWM", "DIA"]

    /// Words of a name, lowercased, split at anything that isn't a letter or digit.
    static func words(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// The asset class of one holding (conservative). Cash and pending lines are Cash. Then, in this
    /// order: a known symbol; "money market" in the name → Cash; "bond(s)" with a fund word (ETF,
    /// fund, index, portfolio, trust, market), "fixed income", "treasury bill/note/bond", "t-bill",
    /// "municipal" → Bonds (a bond ETF is Bonds);
    /// "ETF" / "ETN" / "exchange traded" → ETFs; a company word at the end ("Inc", "Corp", "Ltd",
    /// "PLC", "Co", "Company", "Corporation", "ADR", "Common Stock", "Com", "Class A/B/C") → Stocks,
    /// unless the name says fund / portfolio / trust / index; anything else (mutual funds, target-date funds, crypto, options, unknown) → Other.
    public static func assetClass(of h: Holding) -> AssetClass {
        switch h.kind {
        case .cash, .pending: return .cash
        case .security: break
        }
        let symbol = h.symbol.trimmingCharacters(in: .whitespaces).uppercased()
        if cashSymbols.contains(symbol) { return .cash }
        if bondETFSymbols.contains(symbol) { return .bonds }
        if etfSymbols.contains(symbol) { return .etfs }
        let w = words(h.name)
        guard !w.isEmpty else { return .other }
        let joined = " " + w.joined(separator: " ") + " "
        func has(_ phrase: String) -> Bool { joined.contains(" \(phrase) ") }
        if has("money market") { return .cash }
        // "Bond" alone is a word of company names too ("Bond Street Holdings"): only with a fund word.
        let fundWord = w.contains { ["etf", "etn", "fund", "funds", "index", "portfolio", "trust", "market"].contains($0) }
        if ((has("bond") || has("bonds")) && fundWord) || has("fixed income") || has("treasury bill")
            || has("treasury bills") || has("treasury note") || has("treasury notes") || has("treasury bond")
            || has("treasury bonds") || has("t bill") || has("t bills") || has("municipal") {
            return .bonds
        }
        if has("etf") || has("etn") || has("exchange traded") { return .etfs }
        let stockEndings: Set<String> = ["inc", "corp", "corporation", "ltd", "plc", "co", "company", "adr", "com",
                                         "ag", "nv", "sa", "se"]
        // A fund, portfolio or trust (mutual funds have "Class A" share classes too) is never a stock.
        if w.contains(where: { ["fund", "funds", "portfolio", "trust", "index"].contains($0) }) { return .other }
        if has("common stock") || has("ordinary shares") || has("class a") || has("class b") || has("class c") { return .stocks }
        // "APPLE INC", "Apple Inc.", "MICROSOFT CORP COM": the last or second-to-last word.
        if let last = w.last, stockEndings.contains(last) { return .stocks }
        if w.count >= 2, stockEndings.contains(w[w.count - 2]), ["com", "new", "adr", "shs"].contains(w[w.count - 1]) {
            return .stocks
        }
        return .other
    }

    /// The allocation of `holdings` by class (non-empty classes, `AssetClass` order).
    public static func slices(_ holdings: [Holding]) -> (slices: [AllocationSlice], total: Decimal) {
        var value: [AssetClass: Decimal] = [:]
        var count: [AssetClass: Int] = [:]
        var total: Decimal = 0
        for h in holdings {
            let c = assetClass(of: h)
            value[c, default: 0] += h.value
            count[c, default: 0] += 1
            total += h.value
        }
        let slices = AssetClass.allCases.compactMap { c -> AllocationSlice? in
            guard let n = count[c], n > 0 else { return nil }
            let v = value[c] ?? 0
            return AllocationSlice(assetClass: c, value: v, fraction: total > 0 ? v / total : nil, holdings: n)
        }
        return (slices, total)
    }

    /// One account's allocation (its latest positions).
    public static func allocation(of asOf: HoldingsAsOf) -> Allocation {
        let s = slices(asOf.holdings)
        return Allocation(slices: s.slices, total: s.total, oldestDate: asOf.valuation.date,
                          newestDate: asOf.valuation.date, accountsCovered: 1, accountsWithoutHoldings: 0,
                          accountsWithNewerValue: asOf.newerValuation == nil ? 0 : 1)
    }

    /// Across every non-archived investment account: the latest positions of each account that has
    /// any; the others are counted (value only, not broken down).
    public static func allocation(accounts: [Account], valuations: [Valuation], holdings: [Holding],
                                  calendar: Calendar) -> Allocation {
        let latest = latestPositions(accounts: accounts, valuations: valuations, holdings: holdings, calendar: calendar)
        let investing = accounts.filter { $0.isValueTracked && !$0.isArchived }
        let all = investing.compactMap { latest[$0.id] }
        let s = slices(all.flatMap(\.holdings))
        let dates = all.map(\.valuation.date)
        return Allocation(slices: s.slices, total: s.total, oldestDate: dates.min(), newestDate: dates.max(),
                          accountsCovered: all.count, accountsWithoutHoldings: investing.count - all.count,
                          accountsWithNewerValue: all.filter { $0.newerValuation != nil }.count)
    }

    // MARK: Change over time

    /// The account's recorded values that count (value family, each day's winner), oldest first.
    public static func recordedValues(accountId: UUID, valuations: [Valuation], calendar: Calendar) -> [Valuation] {
        var byDay: [Date: Valuation] = [:]
        for v in valuations where v.accountId == accountId && v.family == .value {
            let day = calendar.startOfDay(for: v.date)
            if let current = byDay[day], !Valuation.wins(v, over: current) { continue }
            byDay[day] = v
        }
        return byDay.keys.sorted().compactMap { byDay[$0] }
    }

    /// The change from the recorded value of `startDay` (nil = the earliest) to the latest recorded
    /// value. Money in / out = Σ logged transactions touching the account dated after the start's day
    /// up to and including the end's day (the same days as the value history, PORT-11) — transfers,
    /// and also spending and income logged on the account (an HSA's medical bill is money out, not a
    /// market loss). Only when both ends are recorded values.
    public static func valueChange(accountId: UUID, startDay: Date? = nil, valuations: [Valuation],
                                   transactions: [Transaction], calendar: Calendar) -> ValueChangeOutcome {
        let values = recordedValues(accountId: accountId, valuations: valuations, calendar: calendar)
        guard let end = values.last else { return .noValues }
        guard values.count >= 2 else { return .oneValue(end) }
        let start: Valuation
        if let startDay {
            guard let match = values.dropLast().first(where: { calendar.isDate($0.date, inSameDayAs: startDay) }) else {
                return .noValueOnStartDay(startDay)
            }
            start = match
        } else {
            start = values[0]
        }
        let from = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start.date)) ?? start.date
        let to = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end.date)) ?? end.date
        var moneyIn: Decimal = 0, moneyOut: Decimal = 0
        for t in transactions where (t.accountId == accountId || t.toAccountId == accountId) && t.date >= from && t.date < to {
            let d = Balances.delta(of: t, for: accountId)
            if d > 0 { moneyIn += d } else { moneyOut += d }
        }
        return .change(ValueChange(start: start, end: end, moneyIn: moneyIn, moneyOut: moneyOut))
    }
}

extension Reports {
    /// Reports → "Investments over time": total investment value at the end of every completed month
    /// + now, for the investment accounts (`NetWorthSection.investments`). The ONE derivation:
    /// exactly `netWorthOverTime` over those accounts (ACC-GR-18), so its now point is the
    /// Investments subtotal (`Balances.summary(…).investments`). Empty without investment accounts.
    public static func investmentsOverTime(accounts: [Account], transactions: [Transaction], valuations: [Valuation],
                                           in interval: DateInterval, now: Date, calendar: Calendar) -> [BalancePoint] {
        netWorthOverTime(accounts: accounts.filter { NetWorthSection.of($0) == .investments },
                         transactions: transactions, valuations: valuations, in: interval, now: now, calendar: calendar)
    }
}
