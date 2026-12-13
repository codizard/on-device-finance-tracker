import SwiftUI
import Charts
import FinanceCore

// Accounts & net worth A1 "See the trend" (docs/requirements/ACCOUNTS_NET_WORTH.md §5.5, ACC-1…8):
// the trend charts of the Accounts page, the Dashboard's Accounts card and the account detail.
// Every series comes from `FinanceCore.Reports` through `TrendSeries` — the same functions Reports
// uses (ACC-GR-18) — and every text from `FinanceCore.BalanceTrend`. Display only; nothing here
// writes anything (ACC-GR-1).

/// The series of the trend charts: the last 12 month ends + now (`Reports.trendInterval`).
enum TrendSeries {
    /// Net worth of `accounts` (the accounts in view; archived ones count until their last activity).
    /// Its last point is `Balances.summary(…).total` — the headline (ACC-6).
    static func netWorth(accounts: [Account], transactions: [FinanceCore.Transaction], valuations: [Valuation],
                         now: Date, calendar: Calendar) -> [BalancePoint] {
        Reports.netWorthOverTime(accounts: accounts, transactions: transactions, valuations: valuations,
                                 in: Reports.trendInterval(now: now, calendar: calendar), now: now, calendar: calendar)
    }

    /// One account's balance over time (ACC-8): its last point is the balance on its row.
    static func account(_ account: Account, transactions: [FinanceCore.Transaction], valuations: [Valuation],
                        now: Date, calendar: Calendar) -> [BalancePoint] {
        Reports.accountBalancesOverTime(accounts: [account], transactions: transactions, valuations: valuations,
                                        in: Reports.trendInterval(now: now, calendar: calendar), now: now,
                                        calendar: calendar).first?.points ?? []
    }
}

/// The words under a trend chart (ACC-2) and its VoiceOver summary, in the app's currency.
enum TrendText {
    /// "Up $12,400.00 since Oct 2025"; nil with fewer than two points.
    /// `loan`: "Paid down $710.00 since Oct 2025" (A3 review: never "Up" for less debt).
    static func change(_ points: [BalancePoint], currencyCode: String, loan: Bool = false,
                       calendar: Calendar = DashboardSnapshot.calendar) -> String? {
        BalanceTrend(points: points)?.text(money: { Money.format($0, currencyCode: currencyCode) }, calendar: calendar,
                                           loan: loan)
    }

    /// "Net worth, up $4,210.00 over 6 months, from … to … now."
    static func summary(title: String, _ points: [BalancePoint], currencyCode: String, loan: Bool = false,
                        calendar: Calendar = DashboardSnapshot.calendar) -> String {
        guard let trend = BalanceTrend(points: points) else { return "\(title) chart, no trend yet." }
        return trend.summary(title: title, spoken: { AmountSpeech.signed($0, currencyCode: currencyCode) },
                             calendar: calendar, loan: loan)
    }

    /// ACC-3: "Your net worth chart starts in October 2026. Each month adds a point to it." — only
    /// when there are points but fewer than two.
    static func starts(_ points: [BalancePoint], subject: String = "Your net worth chart",
                       calendar: Calendar = DashboardSnapshot.calendar) -> String? {
        guard points.count == 1, let only = points.first else { return nil }
        return BalanceTrend.startsText(subject: subject, start: only.month, calendar: calendar)
    }
}

/// A line chart of month-end balances + now: points marked, currency y-axis, month x-axis, spoken
/// as one summary (Accounts page, account detail). With `marksRecorded`, a point whose balance comes
/// from a value the user recorded that month is filled and a derived one hollow (ACC-8).
struct BalanceTrendChart: View {
    @Environment(\.accentChoice) private var accentChoice
    let points: [BalancePoint]
    /// "Net worth" / "Balance": the VoiceOver summary's subject.
    let title: String
    var marksRecorded = false
    var currencyCode: String = Money.defaultCurrencyCode
    var height: CGFloat = 170
    /// A loan's VoiceOver summary: "paid down $710 over 1 month" (A3 review).
    var loan = false

    var body: some View {
        let color = Theme.accent(accentChoice)
        let domain = BalanceTrend.chartDomain(points)
        Chart(points) { point in
            // Soft accent area under the line, filling from the bottom of the chart's domain (not
            // $0) — the same treatment as Reports → Net worth (ReportCharts `NetWorthChart`), so the
            // two charts read as one design.
            AreaMark(
                x: .value("Month", point.month, unit: .month),
                yStart: .value(title, domain.lowerBound),
                yEnd: .value(title, ChartValue.of(point.balance))
            )
            .foregroundStyle(
                LinearGradient(
                    colors: [color.opacity(0.30), color.opacity(0.02)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .interpolationMethod(.monotone)
            .accessibilityHidden(true) // the line below carries the values

            LineMark(
                x: .value("Month", point.month, unit: .month),
                y: .value(title, ChartValue.of(point.balance))
            )
            .foregroundStyle(color)
            .interpolationMethod(.monotone)
            .symbol {
                if marksRecorded && !point.isRecorded {
                    Circle()
                        .fill(Theme.chartPointFill)
                        .overlay(Circle().strokeBorder(color, lineWidth: 1.5))
                        .frame(width: 8, height: 8)
                } else {
                    Circle().fill(color).frame(width: 8, height: 8)
                }
            }
        }
        // The one y-axis rule of every balance chart (Reports → Net worth too, A2 NIT).
        .chartYScale(domain: domain)
        .monthXAxis(monthCount: points.count)
        .compactYAxis(currencyCode: currencyCode)
        // Axis labels stop growing at xLarge: at accessibility sizes the month labels ran into each
        // other ("JunJulAug"). The change text under the chart and the VoiceOver summary carry it.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .frame(height: height)
        .padding(.vertical, 4)
        // One element with the spoken summary (the change text under it is read too). Not the marks:
        // up to 13 points + axes per chart made XCTest's accessibility snapshots flood the log
        // (libtrace quarantine → "lost connection", SESSION_HANDOFF §5).
        // `accessibilityRepresentation` replaces the chart's whole tree (marks, axes, audio graph).
        .accessibilityRepresentation {
            Text(TrendText.summary(title: title, points, currencyCode: currencyCode, loan: loan))
        }
    }
}

/// The Dashboard's small net worth line (ACC-7): no axes, no points, decorative for VoiceOver —
/// the change text next to it says the same in words.
struct NetWorthSparkline: View {
    @Environment(\.accentChoice) private var accentChoice
    let points: [BalancePoint]

    var body: some View {
        Chart(points) { point in
            LineMark(
                x: .value("Month", point.month, unit: .month),
                y: .value("Net worth", ChartValue.of(point.balance))
            )
            .foregroundStyle(Theme.accent(accentChoice))
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: BalanceTrend.chartDomain(points))
        .accessibilityRepresentation { EmptyView() }
        .accessibilityHidden(true)
    }
}

/// Under a trend chart: the change in words, or — with one point — when the chart starts.
struct TrendCaption: View {
    let points: [BalancePoint]
    var subject: String = "Your net worth chart"
    var currencyCode: String = Money.defaultCurrencyCode
    var identifier: String
    /// A loan's words (A3 review).
    var loan = false

    var body: some View {
        if let change = TrendText.change(points, currencyCode: currencyCode, loan: loan) {
            Text(change)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
        } else if let starts = TrendText.starts(points, subject: subject) {
            Text(starts)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(identifier)
        }
    }
}
