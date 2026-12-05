import SwiftUI
import SwiftData
import FinanceCore

/// YEAR1 "Year at a glance": a calendar year's income, spending and saved per month and its
/// category totals (FinanceCore `YearSummary`), and the two tax-time exports — category totals per
/// month, and the year's transactions with a chosen tag (FinanceCore `YearCSV`) — through the same
/// `fileExporter` + `CSVFileDocument` as Import / Export. Read-only: the exports only build text
/// from the records already in memory; the system's file dialog writes the file where the user
/// chooses. Pushed from Reports (inside its NavigationStack — no NavigationStack here).
struct YearView: View {
    @Query private var transactions: [TransactionRecord]
    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]
    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]
    @Query private var rules: [RecurringRuleRecord]
    @Query private var settingsRows: [AppSettingsRecord]
    @AppStorage(Household.filterKey) private var personFilter: PersonFilter = .everyone

    @State private var year: Int?
    @State private var tag: String?
    @State private var exportDocument: CSVFileDocument?
    @State private var exportFilename = ""
    @State private var isExporting = false
    @State private var exportError: String?

    private let calendar = DashboardSnapshot.calendar

    private var activeFilter: PersonFilter { accounts.isHousehold ? personFilter : .everyone }
    private var currencyCode: String { settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode }
    private func money(_ amount: Decimal) -> String { Money.format(amount, currencyCode: currencyCode) }

    var body: some View {
        let now = Date()
        let ids = accounts.ids(for: activeFilter)
        let txns = transactions.inView(ids).toDomain()
        let years = YearSummary.years(transactions: txns, now: now, calendar: calendar)
        let chosen = year.flatMap { years.contains($0) ? $0 : nil } ?? years.first ?? calendar.component(.year, from: now)
        let summary = YearSummary.make(year: chosen, transactions: txns, categories: categories.toDomain(), now: now,
                                       calendar: calendar)
        let tags = YearSummary.tags(transactions: txns, year: chosen, calendar: calendar)
        let chosenTag = tag.flatMap { t in tags.first { $0.lowercased() == t.lowercased() } } ?? tags.first

        List {
            Section {
                Picker("Year", selection: Binding(get: { chosen }, set: { year = $0 })) {
                    ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("year.picker")
            }

            Section {
                ForEach(summary.months.reversed()) { point in
                    monthRow(point.month.formatted(.dateTime.month(.wide)), income: point.income,
                             spending: point.expense, id: "year.month")
                }
                monthRow("Total", income: summary.income, spending: summary.spending, id: "year.total")
                    .font(.body.weight(.semibold))
            } header: {
                Text("By month")
            } footer: {
                Text("Saved = income − spending. Transfers between your accounts are not counted.")
            }

            Section("Spending by category") {
                if summary.categories.isEmpty {
                    Text("No spending in \(String(chosen)).")
                        .foregroundStyle(.secondary)
                }
                ForEach(summary.categories) { spend in
                    HStack {
                        Text(spend.name).lineLimit(2)
                        Spacer(minLength: 8)
                        Text(money(spend.amount))
                            .monospacedDigit()
                            .layoutPriority(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("year.category")
                }
            }

            Section {
                Button {
                    export(text: YearExport.categoryTotalsCSV(year: chosen, transactions: transactions, rules: rules,
                                                              accounts: accounts, categories: categories,
                                                              filter: activeFilter, calendar: calendar),
                           filename: YearCSV.categoryTotalsFileName(year: chosen))
                } label: {
                    Label("Export Category Totals…", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("year.exportTotals")

                if tags.isEmpty {
                    Text("No transactions in \(String(chosen)) have a tag. Add one (like “tax” or “medical”) in a transaction's details to export them here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if let chosenTag {
                    Picker("Tag", selection: Binding(get: { chosenTag }, set: { tag = $0 })) {
                        ForEach(tags, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("year.tag")
                    Button {
                        export(text: YearExport.taggedCSV(year: chosen, tag: chosenTag, transactions: transactions,
                                                          rules: rules, accounts: accounts, categories: categories,
                                                          filter: activeFilter, calendar: calendar),
                               filename: YearCSV.taggedFileName(year: chosen, tag: chosenTag))
                    } label: {
                        Label("Export “\(chosenTag)” Transactions…", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("year.exportTag")
                }
            } header: {
                Text("Tax time")
            } footer: {
                Text(YearExport.footer(filter: activeFilter, hasSample: transactions.contains(where: \.isSample)))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Year at a Glance")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $isExporting, document: exportDocument, contentType: .commaSeparatedText,
                      defaultFilename: exportFilename) { result in
            exportDocument = nil
            if case let .failure(error) = result, (error as NSError).code != NSUserCancelledError {
                exportError = error.localizedDescription
            }
        }
        .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private func export(text: String, filename: String) {
        exportDocument = CSVFileDocument(text: text)
        exportFilename = filename
        isExporting = true
    }

    private func monthRow(_ title: String, income: Decimal, spending: Decimal, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            HStack {
                figure("Income", income)
                Spacer()
                figure("Spending", spending)
                Spacer()
                figure("Saved", income - spending)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func figure(_ title: String, _ value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(money(value))
                .font(.subheadline)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}

/// The rows the year exports carry: the accounts in view (person filter, like the screen) and —
/// one export scope (AB-8) — no sample transactions (`isSample`, or made by a sample recurring
/// rule). Pure: reads the records it is given, writes nothing.
enum YearExport {
    static func rows(transactions: [TransactionRecord], rules: [RecurringRuleRecord], accounts: [AccountRecord],
                     filter: PersonFilter) -> [FinanceCore.Transaction] {
        let sampleRules = Set(rules.filter(\.isSample).map(\.id))
        return transactions.inView(accounts.ids(for: filter)).filter { record in
            if record.isSample { return false }
            if let rule = record.recurringRuleId, sampleRules.contains(rule) { return false }
            return true
        }.toDomain()
    }

    static func categoryTotalsCSV(year: Int, transactions: [TransactionRecord], rules: [RecurringRuleRecord],
                                  accounts: [AccountRecord], categories: [CategoryRecord], filter: PersonFilter,
                                  calendar: Calendar) -> String {
        YearCSV.categoryTotals(transactions: rows(transactions: transactions, rules: rules, accounts: accounts, filter: filter),
                               categories: categories.toDomain(), year: year, calendar: calendar)
    }

    static func taggedCSV(year: Int, tag: String, transactions: [TransactionRecord], rules: [RecurringRuleRecord],
                          accounts: [AccountRecord], categories: [CategoryRecord], filter: PersonFilter,
                          calendar: Calendar) -> String {
        YearCSV.taggedTransactions(transactions: rows(transactions: transactions, rules: rules, accounts: accounts, filter: filter),
                                   accounts: accounts.toDomain(), categories: categories.toDomain(), tag: tag,
                                   year: year, calendar: calendar)
    }

    static func footer(filter: PersonFilter, hasSample: Bool) -> String {
        var parts = ["CSV files for a spreadsheet or your tax preparer: category totals per month, or every transaction with the tag."]
        if filter != .everyone { parts.append("Only the accounts shown are exported.") }
        if hasSample { parts.append("Sample data is left out of the files.") }
        return parts.joined(separator: " ")
    }
}
