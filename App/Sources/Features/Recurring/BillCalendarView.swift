import SwiftUI
import SwiftData
import FinanceCore

/// Month grid of upcoming bills (Monarch-style recurring calendar). Days with occurrences show
/// dots; tapping a day lists that day's bills below the grid. Occurrence dates come from
/// `FinanceCore.RecurrenceEngine` via `BillCalendarMonth`. Embedded in RecurringListView (which owns
/// the navigation stack), so this is a plain ScrollView — no List, so every day cell is its own
/// tappable button.
@MainActor
struct BillCalendarView: View {
    @Environment(\.accentChoice) private var accentChoice
    let rules: [RecurringRuleRecord]
    let categoriesById: [UUID: CategoryRecord]
    let currencyCode: String
    let onSelectRule: (RecurringRuleRecord) -> Void

    @State private var month = BillCalendarMonth(containing: Date())
    @State private var selectedDay: Date? = BillCalendarMonth.layoutCalendar.startOfDay(for: Date())

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let byDay = month.occurrencesByDay(rules)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                grid(byDay)
                dayDetail(byDay)
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Button {
                move(by: -1)
            } label: {
                Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Previous month")

            Spacer()
            Text(month.monthStart.formatted(.dateTime.month(.wide).year()))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()

            if !month.contains(Date()) {
                Button("Today") {
                    month = BillCalendarMonth(containing: Date(), calendar: month.calendar)
                    selectedDay = month.dayKey(Date())
                }
                .font(.subheadline)
            }
            Button {
                move(by: 1)
            } label: {
                Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Next month")
        }
    }

    private func move(by months: Int) {
        month = month.shifted(by: months)
        selectedDay = month.contains(Date()) ? month.dayKey(Date()) : nil
    }

    // MARK: Grid

    private func grid(_ byDay: [Date: [BillOccurrence]]) -> some View {
        let symbols = month.weekdaySymbols
        let names = month.weekdayNames
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0..<symbols.count, id: \.self) { index in
                Text(symbols[index])
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(index < names.count ? names[index] : symbols[index])
            }
            ForEach(0..<month.cells.count, id: \.self) { index in
                if let day = month.cells[index] {
                    dayCell(day, occurrences: byDay[month.dayKey(day)] ?? [])
                } else {
                    Color.clear.frame(height: 44).accessibilityHidden(true)
                }
            }
        }
        .padding(8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func dayCell(_ day: Date, occurrences: [BillOccurrence]) -> some View {
        let isToday = month.calendar.isDateInToday(day)
        let isSelected = selectedDay.map { month.calendar.isDate($0, inSameDayAs: day) } ?? false
        let dayNumber = month.calendar.component(.day, from: day)

        return Button {
            selectedDay = day
        } label: {
            VStack(spacing: 3) {
                Text("\(dayNumber)")
                    .font(.callout.weight(isToday ? .bold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isToday ? Color.white : Color.primary)
                    .frame(width: 28, height: 28)
                    .background {
                        if isToday { Circle().fill(Theme.accentFill(accentChoice)) }
                    }
                HStack(spacing: 2) {
                    ForEach(0..<min(occurrences.count, 3), id: \.self) { index in
                        Circle()
                            .fill(dotColor(occurrences[index].rule))
                            .frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.accent(accentChoice).opacity(0.15))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(dayAccessibilityLabel(day, isToday: isToday, count: occurrences.count))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func dotColor(_ rule: RecurringRuleRecord) -> Color {
        switch rule.transactionType {
        case .income: return Theme.positive
        case .transfer: return .gray
        case .expense: return Theme.warning
        }
    }

    private func dayAccessibilityLabel(_ day: Date, isToday: Bool, count: Int) -> String {
        var parts = [day.formatted(.dateTime.weekday(.wide).month(.wide).day())]
        if isToday { parts.append("today") }
        switch count {
        case 0: parts.append("no bills")
        case 1: parts.append("1 bill")
        default: parts.append("\(count) bills")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Selected day

    @ViewBuilder
    private func dayDetail(_ byDay: [Date: [BillOccurrence]]) -> some View {
        if let selectedDay {
            let items = byDay[month.dayKey(selectedDay)] ?? []
            VStack(alignment: .leading, spacing: 8) {
                Text(selectedDay.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                if items.isEmpty {
                    Text("No bills on this day.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color(uiColor: .secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 12))
                } else {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            Button {
                                onSelectRule(item.rule)
                            } label: {
                                RecurringRow(rule: item.rule,
                                             category: item.rule.categoryId.flatMap { categoriesById[$0] },
                                             subtitle: "\(item.rule.frequencyLabel) · \(item.rule.mode == .autoCreate ? "Auto" : "Remind")",
                                             currencyCode: currencyCode)
                                    .padding(.horizontal)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            if item.id != items.last?.id { Divider().padding(.leading) }
                        }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 12))
                }
            }
        } else {
            Text("Tap a day to see its bills.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
