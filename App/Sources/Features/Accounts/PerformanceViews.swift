import SwiftUI
import Charts
import FinanceCore

// Portfolio P3 — Performance (docs/requirements/PORTFOLIO.md §9, PRODUCT.md "P3 — as built"):
// gains from the positions files' cost basis (N of M; "—" without one, never a guessed basis),
// the allocation of the latest positions, and the change between two recorded values split into
// money in / out and market change. Every number comes from `FinanceCore.Performance`; this file
// only formats it. Display only: nothing here writes anything.

/// Display text for P3 numbers. Percentages are rounded here for display only.
enum PerformanceText {
    /// "+$300.00" / "−$20.00" / "$0.00", the sign glued to the amount (U+2060).
    static func signed(_ value: Decimal, currencyCode: String) -> String {
        (value > 0 ? "+\u{2060}" : value < 0 ? "\u{2212}\u{2060}" : "") + Money.format(abs(value), currencyCode: currencyCode)
    }

    /// "+$10,104.10 (+24.1%)"; without a percent (zero basis) only the amount.
    static func gain(_ gain: Decimal, fraction: Decimal?, currencyCode: String) -> String {
        let amount = signed(gain, currencyCode: currencyCode)
        return fraction.map { "\(amount) (\(Performance.percentText($0)))" } ?? amount
    }

    /// VoiceOver: "gain $10,104.10, 24.1 percent" / "loss $100.00, 10.0 percent".
    static func spokenGain(_ gain: Decimal, fraction: Decimal?, currencyCode: String) -> String {
        let word = gain < 0 ? "loss" : "gain"
        var text = "\(word) \(Money.format(abs(gain), currencyCode: currencyCode))"
        if let fraction {
            let percent = Performance.shareText(fraction < 0 ? -fraction : fraction)
            text += ", \(percent.dropLast()) percent"
        }
        return text
    }

    /// The holding row's line: "Cost $42,000.00 · Gain +$10,104.10 (+24.1%)" or "Gain —" (no cost
    /// basis in the file). Nil for cash and pending lines (no gain).
    static func holdingLine(_ g: HoldingGain, currencyCode: String) -> String? {
        guard g.countsForGain else { return nil }
        guard let basis = g.costBasis, let gain = g.gain else { return "Gain \u{2014}" }
        return "Cost \(Money.format(basis, currencyCode: currencyCode)) · Gain "
            + self.gain(gain, fraction: g.gainFraction, currencyCode: currencyCode)
    }

    static func spokenHoldingLine(_ g: HoldingGain, currencyCode: String) -> String? {
        guard g.countsForGain else { return nil }
        guard let basis = g.costBasis, let gain = g.gain else { return "no cost basis in the file, gain not shown" }
        return "cost \(AmountSpeech.signed(basis, currencyCode: currencyCode)), "
            + spokenGain(gain, fraction: g.gainFraction, currencyCode: currencyCode)
    }

    /// "Stocks 20.0%" share of the total; "—" when the total isn't positive.
    static func share(_ slice: AllocationSlice) -> String {
        slice.fraction.map { Performance.shareText($0) } ?? "\u{2014}"
    }
}

/// "Unrealized gain  +$9,414.10 (+14.9%)" with "Gain for 2 of 4 holdings" under it — or, without
/// any cost basis, the reason in words. One VoiceOver element.
struct GainSummaryRow: View {
    let summary: GainSummary
    let currencyCode: String
    /// "Holdings as of Oct 12" / "Latest positions of 2 accounts" (where the numbers come from).
    var source: String?
    var identifier = "accountDetail.gainSummary"

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if summary.hasGain {
                NameAmountLayout {
                    Text("Unrealized gain")
                        .font(.headline)
                } amount: {
                    Text(PerformanceText.gain(summary.gain, fraction: summary.gainFraction, currencyCode: currencyCode))
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(summary.gain < 0 ? Theme.negative : Color.primary)
                }
                Text(([summary.coverageText] + [source].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Unrealized gain")
                    .font(.headline)
                Text(([summary.coverageText + ". Gains show for holdings whose file has a cost basis."]
                      + [source].compactMap { $0 }).joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityIdentifier(identifier)
    }

    private var spoken: String {
        var parts = ["Unrealized gain"]
        if summary.hasGain {
            parts.append(PerformanceText.spokenGain(summary.gain, fraction: summary.gainFraction, currencyCode: currencyCode))
        }
        parts.append(summary.coverageText)
        if let source { parts.append(source) }
        return parts.joined(separator: ", ")
    }
}

/// Horizontal bars of the allocation, one per class, with the share written next to each bar (the
/// chart never relies on colour: one accent colour, the class names and values in text).
struct AllocationChart: View {
    @Environment(\.accentChoice) private var accentChoice
    let allocation: Allocation
    let currencyCode: String

    var body: some View {
        let positive = allocation.slices.filter { $0.value > 0 }
        Chart(positive) { slice in
            BarMark(
                x: .value("Value", ChartValue.of(slice.value)),
                y: .value("Class", slice.assetClass.title)
            )
            .foregroundStyle(Theme.accent(accentChoice))
            .annotation(position: .trailing, alignment: .leading) {
                Text(PerformanceText.share(slice))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel(slice.assetClass.title)
            .accessibilityValue(spokenValue(slice))
        }
        .chartXAxis(.hidden)
        .chartXScale(domain: 0...(ChartValue.of(positive.map(\.value).max() ?? 1) * 1.25))
        .chartSummary("Allocation chart, \(positive.count) \(positive.count == 1 ? "class" : "classes"), total "
                      + Money.format(allocation.total, currencyCode: currencyCode) + ".")
        .frame(height: CGFloat(max(positive.count, 1)) * 34 + 8)
        .padding(.vertical, 4)
    }

    private func spokenValue(_ slice: AllocationSlice) -> String {
        let money = Money.format(slice.value, currencyCode: currencyCode)
        guard let fraction = slice.fraction else { return money }
        return ChartSpeech.join(money, "\(Performance.shareText(fraction).dropLast()) percent")
    }
}

/// The allocation as rows: "ETFs · 3 holdings   $72,414.65   62.0%". Text carries every value.
struct AllocationRows: View {
    let allocation: Allocation
    let currencyCode: String
    var identifier = "accountDetail.allocationRow"

    var body: some View {
        ForEach(allocation.slices) { slice in
            NameAmountLayout {
                VStack(alignment: .leading, spacing: 1) {
                    Text(slice.assetClass.title)
                    Text(slice.holdings == 1 ? "1 holding" : "\(slice.holdings) holdings")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } amount: {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Money.format(slice.value, currencyCode: currencyCode))
                        .monospacedDigit()
                        .foregroundStyle(slice.value < 0 ? Theme.negative : Color.primary)
                    Text(PerformanceText.share(slice))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(slice.assetClass.title), \(AmountSpeech.signed(slice.value, currencyCode: currencyCode))"
                                + (slice.fraction.map { ", \(Performance.shareText($0).dropLast()) percent" } ?? "")
                                + ", \(slice.holdings) \(slice.holdings == 1 ? "holding" : "holdings")")
            .accessibilityIdentifier(identifier)
        }
    }

    static let footer = "Classes come from the names and symbols in your positions file. A fund the app can't tell "
        + "(a mutual fund, a target-date fund) is Other, never guessed. Cash and pending activity count as cash."
}

/// The account detail's Performance sections (P3): unrealized gain, allocation as of the latest
/// positions, and the change between two recorded values.
struct AccountPerformanceSections: View {
    let account: Account
    /// The latest positions ("Holdings as of …"), nil without any.
    let asOf: HoldingsAsOf?
    let valuations: [Valuation]
    let transactions: [FinanceCore.Transaction]
    let currencyCode: String
    let calendar: Calendar

    /// The start of "Change over time" (a recorded value's day); nil = the earliest.
    @State private var startDay: Date?

    var body: some View {
        if let asOf {
            let summary = Performance.summary(asOf.holdings)
            let allocation = Performance.allocation(of: asOf)
            Section {
                GainSummaryRow(summary: summary, currencyCode: currencyCode,
                               source: "Holdings as of \(ValueDates.short(asOf.valuation.date))")
            } header: {
                Text("Performance")
            } footer: {
                Text("From the cost basis in your positions file; a holding without one shows \u{2014}. Values are from the file, not live prices.")
            }
            if !allocation.isEmpty {
                Section {
                    if allocation.total > 0 {
                        AllocationChart(allocation: allocation, currencyCode: currencyCode)
                            .accessibilityIdentifier("accountDetail.allocationChart")
                    }
                    AllocationRows(allocation: allocation, currencyCode: currencyCode)
                } header: {
                    Text("Allocation as of \(ValueDates.short(asOf.valuation.date))")
                } footer: {
                    Text(AllocationRows.footer)
                }
            }
        }
        changeSection
    }

    @ViewBuilder
    private var changeSection: some View {
        let values = Performance.recordedValues(accountId: account.id, valuations: valuations, calendar: calendar)
        let outcome = Performance.valueChange(accountId: account.id, startDay: startDay, valuations: valuations,
                                              transactions: transactions, calendar: calendar)
        Section {
            switch outcome {
            case .noValues:
                missing("Needs two recorded values. This account has none yet: record one with Update Value.")
            case .oneValue(let only):
                missing("Needs two recorded values. This account has one (\(ValueDates.short(only.date))); the next Update Value or positions file adds the second.")
            case .noValueOnStartDay(let day):
                missing("There is no recorded value on \(ValueDates.short(day)) any more. Pick another start.")
                startPicker(values)
            case .change(let c):
                startPicker(values)
                changeRow("Change", c.change, identifier: "accountDetail.change")
                changeRow("Money in", c.moneyIn, identifier: "accountDetail.moneyIn")
                changeRow("Money out", c.moneyOut, identifier: "accountDetail.moneyOut")
                changeRow("Market change", c.marketChange, identifier: "accountDetail.marketChange")
            }
        } header: {
            if let c = outcome.change {
                Text("Change \(ValueDates.short(c.start.date)) to \(ValueDates.short(c.end.date))")
            } else {
                Text("Change over time")
            }
        } footer: {
            if outcome.change != nil {
                Text("Between two values you recorded. Money in and out: transfers and other transactions you logged on this account. Market change is the rest, including anything you didn't log (e.g. payroll contributions).")
            }
        }
    }

    private func missing(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("accountDetail.changeMissing")
    }

    /// "From" — a menu of the recorded values' days (all but the latest, the end).
    @ViewBuilder
    private func startPicker(_ values: [Valuation]) -> some View {
        let starts = Array(values.dropLast())
        if starts.count > 1 {
            Picker("From", selection: Binding(
                get: { startDay.map { calendar.startOfDay(for: $0) } ?? starts.first.map { calendar.startOfDay(for: $0.date) } },
                set: { startDay = $0 })) {
                ForEach(starts) { v in
                    Text(ValueDates.short(v.date)).tag(Optional(calendar.startOfDay(for: v.date)))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("accountDetail.changeStart")
        }
    }

    private func changeRow(_ title: String, _ amount: Decimal, identifier: String) -> some View {
        NameAmountLayout {
            Text(title)
        } amount: {
            Text(PerformanceText.signed(amount, currencyCode: currencyCode))
                .monospacedDigit()
                .foregroundStyle(amount < 0 ? Theme.negative : Color.primary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(AmountSpeech.signed(amount, currencyCode: currencyCode))")
        .accessibilityIdentifier(identifier)
    }
}

/// Every investment account's latest positions, gains and allocation for a set of accounts (the
/// accounts in view): the Accounts page's Investments line, the Dashboard's Performance card and
/// Reports. A thin bridge over `FinanceCore.Performance`.
struct InvestmentPerformanceSnapshot {
    let summary: GainSummary
    let allocation: Allocation

    init(accounts: [Account], valuations: [Valuation], holdings: [Holding], calendar: Calendar) {
        summary = Performance.summary(accounts: accounts, valuations: valuations, holdings: holdings, calendar: calendar)
        allocation = Performance.allocation(accounts: accounts, valuations: valuations, holdings: holdings,
                                            calendar: calendar)
    }

    /// "Holdings as of Oct 12" / "Holdings from Sep 30 to Oct 12"; nil without holdings.
    var datesText: String? {
        guard let oldest = allocation.oldestDate, let newest = allocation.newestDate else { return nil }
        let a = ValueDates.short(oldest), b = ValueDates.short(newest)
        return a == b ? "Holdings as of \(a)" : "Holdings from \(a) to \(b)"
    }

    /// "1 account has no positions file (value only, not broken down)."
    var coverageNote: String? {
        let n = allocation.accountsWithoutHoldings
        guard n > 0 else { return nil }
        return n == 1 ? "1 investment account has no positions file; its value isn't broken down."
            : "\(n) investment accounts have no positions file; their values aren't broken down."
    }
}
