import WidgetKit
import SwiftUI
import FinanceCore

// WIDGET1: Home Screen and Lock Screen widgets. Read-only: they read the one snapshot file the app
// writes into the App Group container (`WidgetSnapshotFile`) and never open the store, write a file,
// use the network or log anything. The app reloads the timelines after every write.

@main
struct FinanceTrackerWidgetBundle: WidgetBundle {
    var body: some Widget {
        ThisMonthWidget()
        ToReviewWidget()
        SpentAccessoryWidget()
    }
}

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// nil = no snapshot yet (the app hasn't run since install), damaged, or from a newer build.
    let snapshot: WidgetSnapshot?
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: Date(), snapshot: WidgetSnapshotFile.read()))
    }

    /// One entry now. The app reloads the timeline after each write; besides that, WidgetKit asks
    /// again at the start of the next month (the numbers then say "Open My Private Tally to update").
    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date()
        let snapshot = WidgetSnapshotFile.read()
        let next = snapshot.map { $0.validUntil > now ? $0.validUntil : now.addingTimeInterval(6 * 3600) }
            ?? now.addingTimeInterval(6 * 3600)
        completion(Timeline(entries: [SnapshotEntry(date: now, snapshot: snapshot)], policy: .after(next)))
    }
}

/// What a widget can show for an entry.
enum WidgetState {
    case locked
    case needsApp(String)
    case ready(WidgetSnapshot)

    init(_ entry: SnapshotEntry) {
        guard let snapshot = entry.snapshot else {
            self = .needsApp("Open My Private Tally to see your numbers")
            return
        }
        if snapshot.isLocked {
            self = .locked
        } else if snapshot.isStale(at: entry.date) {
            self = .needsApp("New month — open My Private Tally to update")
        } else {
            self = .ready(snapshot)
        }
    }
}

/// Theme palette only (verify.sh): the same `FinanceCore.ThemePalette` values as the app.
enum WidgetColors {
    static let positive = Color(uiColor: .theme(ThemePalette.positive))
    static let negative = Color(uiColor: .theme(ThemePalette.negative))
    static let warning = Color(uiColor: .theme(ThemePalette.warning))
    static let info = Color(uiColor: .theme(ThemePalette.info))
    /// The app's default accent (the widget can't read the user's choice, a device-only preference).
    static let accent = Color(uiColor: .theme(ThemePalette.accent(AccentChoice.stored(nil))))

    static func budget(_ status: String) -> Color {
        switch BudgetStatus(rawValue: status) {
        case .over: return negative
        case .approaching: return warning
        default: return positive
        }
    }
}

// MARK: - Shared pieces

struct LockedView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "lock.fill")
                .font(.title3)
                .foregroundStyle(WidgetColors.accent)
                .accessibilityHidden(true)
            Text(WidgetSnapshot.lockedText)
                .font(.subheadline.weight(.semibold))
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct NeedsAppView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

struct SampleTag: View {
    let isSample: Bool

    var body: some View {
        if isSample {
            Text(WidgetSnapshot.sampleLabel)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
                .accessibilityLabel("Sample data")
        }
    }
}

struct Header: View {
    let title: String
    let isSample: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            SampleTag(isSample: isSample)
        }
    }
}

// MARK: - This month (small / medium)

struct ThisMonthWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ThisMonth", provider: SnapshotProvider()) { entry in
            ThisMonthView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(WidgetLink.open.url)
        }
        .configurationDisplayName("This month")
        .description("Spending so far this month and your budgets.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ThisMonthView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch WidgetState(entry) {
        case .locked: LockedView()
        case .needsApp(let text): NeedsAppView(text: text)
        case .ready(let snapshot):
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 14) {
                    spending(snapshot)
                    budgets(snapshot)
                }
            } else {
                spending(snapshot)
            }
        }
    }

    private func spending(_ snapshot: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Header(title: "Spent in \(snapshot.monthTitle)", isSample: snapshot.isSample && family == .systemSmall)
            Text(snapshot.spending?.thisMonth.text ?? "")
                .font(.title2.weight(.bold))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text(snapshot.spending?.comparisonText ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func budgets(_ snapshot: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Header(title: "Budgets", isSample: snapshot.isSample)
            if snapshot.budgets.isEmpty {
                Text("No budgets yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(snapshot.budgets, id: \.name) { line in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(line.name).font(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(line.remainingText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WidgetColors.budget(line.status))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    ProgressView(value: line.fraction)
                        .tint(WidgetColors.budget(line.status))
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - To review (small / medium)

struct ToReviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ToReview", provider: SnapshotProvider()) { entry in
            ToReviewView(entry: entry)
                .containerBackground(.background, for: .widget)
                .widgetURL(WidgetLink.review.url)
        }
        .configurationDisplayName("To review")
        .description("Transactions waiting for a quick check, and your next bill.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ToReviewView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch WidgetState(entry) {
        case .locked: LockedView()
        case .needsApp(let text): NeedsAppView(text: text)
        case .ready(let snapshot):
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 14) {
                    review(snapshot)
                    details(snapshot)
                }
            } else {
                review(snapshot)
            }
        }
    }

    private func review(_ snapshot: WidgetSnapshot) -> some View {
        let count = snapshot.reviewCount ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            Header(title: "To review", isSample: snapshot.isSample && family == .systemSmall)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: count == 0 ? "checkmark.circle.fill" : "checklist")
                    .foregroundStyle(count == 0 ? WidgetColors.positive : WidgetColors.info)
                    .accessibilityHidden(true)
                Text("\(count)")
                    .font(.largeTitle.weight(.bold))
                    .minimumScaleFactor(0.5)
            }
            Text(count == 0 ? "All caught up" : (count == 1 ? "transaction to check" : "transactions to check"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func details(_ snapshot: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Header(title: "Next bill", isSample: snapshot.isSample)
            if let bill = snapshot.nextBill {
                VStack(alignment: .leading, spacing: 1) {
                    Text(bill.name).font(.caption.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(bill.amount.text)
                        Text("·")
                        if bill.isDue {
                            Text("Due").foregroundStyle(WidgetColors.warning)
                        } else {
                            Text(bill.date, format: .dateTime.month(.abbreviated).day())
                        }
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("No bills coming up").font(.caption).foregroundStyle(.secondary)
            }
            if let netWorth = snapshot.netWorth {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Net worth").font(.caption2).foregroundStyle(.secondary)
                    Text(netWorth.text).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Lock Screen (accessory circular / rectangular): spent this month

struct SpentAccessoryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SpentThisMonth", provider: SnapshotProvider()) { entry in
            SpentAccessoryView(entry: entry)
                .containerBackground(.clear, for: .widget)
                .widgetURL(WidgetLink.open.url)
        }
        .configurationDisplayName("Spent this month")
        .description("What you spent so far this month.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

struct SpentAccessoryView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let state = WidgetState(entry)
        if family == .accessoryCircular {
            ZStack {
                AccessoryWidgetBackground()
                switch state {
                case .locked:
                    Image(systemName: "lock.fill").accessibilityLabel(WidgetSnapshot.lockedText)
                case .needsApp:
                    Image(systemName: "arrow.clockwise").accessibilityLabel("Open My Private Tally to update")
                case .ready(let snapshot):
                    VStack(spacing: 0) {
                        Text("Spent").font(.system(size: 10))
                        Text(snapshot.spending?.thisMonth.text ?? "")
                            .font(.system(size: 13, weight: .semibold))
                            .minimumScaleFactor(0.4)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 3)
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                switch state {
                case .locked:
                    Label("My Private Tally", systemImage: "lock.fill").font(.headline)
                    Text("Locked — open the app").font(.caption)
                case .needsApp(let text):
                    Text(text).font(.caption)
                case .ready(let snapshot):
                    Text(snapshot.isSample ? "Spent in \(snapshot.monthTitle) · Sample" : "Spent in \(snapshot.monthTitle)")
                        .font(.caption)
                        .lineLimit(1)
                    Text(snapshot.spending?.thisMonth.text ?? "")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(snapshot.spending?.comparisonText ?? "")
                        .font(.caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}
