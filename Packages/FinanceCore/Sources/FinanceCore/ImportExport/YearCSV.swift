import Foundation

/// YEAR1's tax-time exports (docs/DATA_FORMAT.md "Year exports"). Both are built from values
/// already read; nothing here touches the store. RFC 4180 with CRLF, like every export.
public enum YearCSV {
    /// Category totals per month: pinned (WireFormatGoldenTests). Month columns are always all
    /// twelve, whatever the year (a spreadsheet's formulas keep working from one year to the next).
    public static let categoryTotalsHeader = ["type", "category", "jan", "feb", "mar", "apr", "may", "jun",
                                              "jul", "aug", "sep", "oct", "nov", "dec", "total"]

    /// One row per (type, category) with any amount in `year`: `type` is `expense` or `income`
    /// (transfers are not spending or income and are left out), `category` is the path the
    /// transactions export writes (`Parent > Child`; no category or a deleted one: "Uncategorized"),
    /// then the twelve monthly sums and the year's total, as plain decimals (`TextParsing.string`,
    /// "1234.5"; a month without any: "0"). Expense rows first, each type by total (largest first,
    /// then category A–Z). Children are NOT rolled up: the file keeps the finest detail; a
    /// spreadsheet can group it.
    public static func categoryTotals(transactions: [Transaction], categories: [Category], year: Int,
                                      calendar: Calendar) -> String {
        let interval = YearSummary.yearInterval(year, calendar: calendar)
        let byId = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func path(_ id: UUID?) -> String {
            guard let id, let c = byId[id] else { return Reports.uncategorizedName }
            if let pid = c.parentId, let p = byId[pid] { return "\(p.name) > \(c.name)" }
            return c.name
        }
        struct Key: Hashable { var type: TransactionType; var category: String }
        var sums: [Key: [Decimal]] = [:]
        for t in transactions where t.type != .transfer && Reports.contains(interval, t.date) {
            let month = calendar.component(.month, from: t.date)
            guard (1...12).contains(month) else { continue }
            let key = Key(type: t.type, category: path(t.categoryId))
            var row = sums[key] ?? Array(repeating: 0, count: 12)
            row[month - 1] += t.amount
            sums[key] = row
        }
        let ordered = sums.map { (key: $0.key, months: $0.value, total: $0.value.reduce(0, +)) }
            .sorted { a, b in
                if a.key.type != b.key.type { return a.key.type == .expense }
                if a.total != b.total { return a.total > b.total }
                return a.key.category.lowercased() < b.key.category.lowercased()
            }
        var rows = [categoryTotalsHeader]
        for r in ordered {
            rows.append([r.key.type.rawValue, r.key.category] + r.months.map(TextParsing.string) + [TextParsing.string(r.total)])
        }
        return CSVCodec.encode(rows)
    }

    /// The transactions of `year` carrying `tag` (case ignored), oldest first (same day: input
    /// order), in this app's transactions format (`TransactionCSV.header`), so the file reads back in
    /// with "Import a file…" like any export.
    public static func taggedTransactions(transactions: [Transaction], accounts: [Account], categories: [Category],
                                          tag: String, year: Int, calendar: Calendar) -> String {
        let interval = YearSummary.yearInterval(year, calendar: calendar)
        let rows = transactions.enumerated()
            .filter { Reports.contains(interval, $0.element.date) && YearSummary.hasTag($0.element, tag) }
            .sorted { a, b in a.element.date != b.element.date ? a.element.date < b.element.date : a.offset < b.offset }
            .map(\.element)
        return TransactionCSV.export(transactions: rows, accounts: accounts, categories: categories, calendar: calendar)
    }

    /// `finance-2026-category-totals.csv`.
    public static func categoryTotalsFileName(year: Int) -> String { "finance-\(year)-category-totals.csv" }

    /// `finance-2026-tag-medical.csv`: the tag lowercased, anything but letters and digits as "-".
    public static func taggedFileName(year: Int, tag: String) -> String {
        let slug = tag.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        return "finance-\(year)-tag-\(slug.isEmpty ? "tag" : slug).csv"
    }
}
