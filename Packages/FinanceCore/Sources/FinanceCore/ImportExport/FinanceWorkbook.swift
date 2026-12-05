import Foundation

/// XLSX1 "One Excel workbook": everything in one `.xlsx`, one sheet per kind of record. The sheets that
/// have a CSV export are built from the SAME rows as that CSV (`TransactionCSV.rows`, `BalancesCSV.rows`,
/// `ValuesCSV.rows`, `ValuesCSV.holdingsRows`: same header, order and text), with dates as Excel dates
/// and amounts as numbers. The caller passes the backup's document, so the scope is the backup's: sample
/// data left out (AB-8). Read-only and pure. Never a restore source (`backup.json` is).
public enum FinanceWorkbook {
    public static let sheetNames = ["Transactions", "Accounts", "Balances", "Values", "Holdings", "Budgets", "Categories"]
    public static let accountsHeader = ["name", "type", "kind", "institution", "owner", "balance", "archived"]
    public static let budgetsHeader = ["category", "monthly_amount"]
    public static let categoriesHeader = ["category", "parent", "archived"]

    /// `finance-yyyy-MM-dd.xlsx` (`day` = the local day, as in the CSVs' names).
    public static func fileName(day: String) -> String { "finance-\(day).xlsx" }

    /// The workbook's bytes.
    public static func data(document: BackupDocument, holdingValuations: [Valuation]? = nil, calendar: Calendar,
                            asOf: Date) -> Data {
        XLSXWriter.workbook(sheets(document: document, holdingValuations: holdingValuations, calendar: calendar, asOf: asOf))
    }

    /// The seven sheets. `holdingValuations`: the values that date the holdings (the holdings CSV's
    /// input; default the document's). `asOf`: the accounts' balance day (now).
    public static func sheets(document: BackupDocument, holdingValuations: [Valuation]? = nil, calendar: Calendar,
                              asOf: Date) -> [XLSXWorksheet] {
        let transactions = document.transactions.enumerated().sorted { a, b in
            a.element.date != b.element.date ? a.element.date < b.element.date : a.offset < b.offset
        }.map(\.element)
        let transactionRows = TransactionCSV.rows(transactions: transactions, accounts: document.accounts,
                                                  categories: document.categories, calendar: calendar)
        let balanceRows = BalancesCSV.rows(valuations: document.valuations, accounts: document.accounts, calendar: calendar)
        let valueRows = ValuesCSV.rows(valuations: document.valuations, accounts: document.accounts, calendar: calendar)
        let holdingRows = ValuesCSV.holdingsRows(holdings: document.holdings, valuations: holdingValuations ?? document.valuations,
                                                 accounts: document.accounts, calendar: calendar)
        return [
            typed("Transactions", transactionRows, days: [0], money: [2]),
            accounts(document, calendar: calendar, asOf: asOf),
            typed("Balances", balanceRows, days: [0], money: [2]),
            typed("Values", valueRows, days: [0], money: [2]),
            typed("Holdings", holdingRows, days: [0], numbers: [5, 6], money: [7, 8]),
            budgets(document),
            categories(document),
        ]
    }

    /// Text rows (header first) as a sheet: `days` columns as dates, `money` as 2-decimal numbers,
    /// `numbers` as plain numbers, the rest as text.
    static func typed(_ name: String, _ rows: [[String]], days: Set<Int> = [], numbers: Set<Int> = [],
                      money: Set<Int> = []) -> XLSXWorksheet {
        let body = rows.dropFirst().map { row in
            row.enumerated().map { i, text -> XLSXCell in
                if text.isEmpty { return .empty }
                if days.contains(i) { return .day(text) }
                if money.contains(i) { return .money(text) }
                if numbers.contains(i) { return .number(text) }
                return .text(text)
            }
        }
        return XLSXWorksheet(name: name, header: rows.first ?? [], rows: Array(body))
    }

    /// `name,type,kind,institution,owner,balance,archived`: type / kind / owner as stored (`creditCard`,
    /// `retirement401k`, `joint`; a newer build's type verbatim), the balance as the app computes it
    /// (`Balances`, as of `asOf`) from the exported records, archived as TRUE / FALSE. App order.
    static func accounts(_ document: BackupDocument, calendar: Calendar, asOf: Date) -> XLSXWorksheet {
        let balances = Balances.balances(accounts: document.accounts, transactions: document.transactions,
                                         valuations: document.valuations, calendar: calendar, asOf: asOf)
        let sorted = document.accounts.sorted { a, b in
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            if a.name != b.name { return a.name < b.name }
            return a.id.uuidString < b.id.uuidString
        }
        let rows: [[XLSXCell]] = sorted.map { a in
            [text(a.name), text(a.typeRaw), text(a.investmentKindRaw), text(a.institution), text(a.owner.rawValue),
             .money(TextParsing.string(balances[a.id] ?? a.openingBalance)), .bool(a.isArchived)]
        }
        return XLSXWorksheet(name: "Accounts", header: accountsHeader, rows: rows)
    }

    /// Parents in app order, each followed by its subcategories; `category` is the path the
    /// transactions export writes (`Parent > Child`).
    static func orderedCategories(_ categories: [Category]) -> [(category: Category, path: String, parent: String)] {
        let ids = Set(categories.map(\.id))
        func order(_ a: Category, _ b: Category) -> Bool {
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            if a.name != b.name { return a.name < b.name }
            return a.id.uuidString < b.id.uuidString
        }
        // A child whose parent is gone is shown as a top-level one (as the transactions export does).
        let tops = categories.filter { $0.parentId.map { !ids.contains($0) } ?? true }.sorted(by: order)
        var result: [(Category, String, String)] = []
        for top in tops {
            result.append((top, top.name, ""))
            for child in categories.filter({ $0.parentId == top.id }).sorted(by: order) {
                result.append((child, "\(top.name) > \(child.name)", top.name))
            }
        }
        return result
    }

    static func categories(_ document: BackupDocument) -> XLSXWorksheet {
        let rows: [[XLSXCell]] = orderedCategories(document.categories).map { entry in
            [text(entry.path), text(entry.parent), .bool(entry.category.isArchived)]
        }
        return XLSXWorksheet(name: "Categories", header: categoriesHeader, rows: rows)
    }

    /// `category,monthly_amount` in the Categories sheet's order; a budget whose category is gone last,
    /// with an empty category.
    static func budgets(_ document: BackupDocument) -> XLSXWorksheet {
        let ordered = orderedCategories(document.categories)
        let position = Dictionary(ordered.enumerated().map { ($0.element.category.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let sorted = document.budgets.sorted { a, b in
            let (pa, pb) = (position[a.categoryId] ?? Int.max, position[b.categoryId] ?? Int.max)
            return pa != pb ? pa < pb : a.id.uuidString < b.id.uuidString
        }
        let rows: [[XLSXCell]] = sorted.map { b in
            [position[b.categoryId].map { text(ordered[$0].path) } ?? .empty, .money(TextParsing.string(b.monthlyLimit))]
        }
        return XLSXWorksheet(name: "Budgets", header: budgetsHeader, rows: rows)
    }

    static func text(_ s: String) -> XLSXCell { s.isEmpty ? .empty : .text(s) }
}
