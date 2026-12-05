import Foundation

// BUDIMP1 "Bring your budgets" (docs/requirements/IMPORT.md §5.1 "Later" → built 2026-11-08). Pure and
// Linux-testable: a table (CSV, TSV, `.xlsx`, pasted cells — `ImportReader`) → the budget rows of ONE
// month → a plan against the user's categories and budgets. Nothing here writes; the app's
// `BudgetImportService` applies a plan in one save and keeps its Undo for the session.
//
// Sources (detected by header like I3's presets; YNAB's and Monarch's are best known layouts, IMP-40):
// - YNAB `Plan.csv` (`Month, Category Group/Category, Category Group, Category, Assigned|Budgeted,
//   Activity, Available`; YNAB 4: `Month, Category, Master Category, Sub Category, Budgeted, Outflows,
//   Category Balance`): the monthly amount is Assigned of the latest full month; Activity / Available
//   are ignored. Hidden categories, credit card payment categories and Inflow (Ready to Assign) are
//   left out with the reason.
// - Monarch's budget export (best known: `Month|Date, Group|Category Group, Category, Budget|Planned,
//   Actual, Remaining`): the planned amount of the latest full month; Income and Transfers groups left out.
// - Any sheet with a category column and a monthly amount column (optionally a month column): the user
//   confirms "Which column is the category / the monthly amount?" (like IMP-33).

/// Where a budget file comes from.
public enum BudgetFileSource: String, Codable, Hashable, Sendable {
    case ynab
    case monarch
    /// A spreadsheet the user mapped (category + amount, optionally month).
    case sheet

    public var displayName: String {
        switch self {
        case .ynab: return "YNAB plan"
        case .monarch: return "Monarch budget"
        case .sheet: return "Your budget sheet"
        }
    }

    /// YNAB's and Monarch's layouts are written from public sources, not yet checked against a real
    /// file from this household (IMP-40): the preview says "best known layout".
    public var isBestKnown: Bool { self != .sheet }
}

/// Which column is which in a budget file (0-based indexes into the header row).
public struct BudgetLayout: Hashable, Sendable {
    public var source: BudgetFileSource
    public var categoryColumn: Int
    public var amountColumn: Int
    /// The file's group of the category (YNAB "Category Group", Monarch "Group"); only YNAB / Monarch.
    public var groupColumn: Int?
    /// Optional: rows of several months — only the latest full month is used.
    public var monthColumn: Int?
    /// YNAB's combined "Group: Category" column, when the file has no separate Category column.
    public var combinedColumn: Int?

    public init(source: BudgetFileSource, categoryColumn: Int, amountColumn: Int, groupColumn: Int? = nil,
                monthColumn: Int? = nil, combinedColumn: Int? = nil) {
        self.source = source
        self.categoryColumn = categoryColumn
        self.amountColumn = amountColumn
        self.groupColumn = groupColumn
        self.monthColumn = monthColumn
        self.combinedColumn = combinedColumn
    }
}

/// One budget row of the chosen month.
public struct BudgetFileRow: Hashable, Sendable, Identifiable {
    /// The line in the file (what a spreadsheet shows).
    public var line: Int
    public var name: String
    public var group: String?
    public var amount: Decimal
    public var id: Int { line }
}

/// A row of the chosen month that is not imported, with the reason in words.
public struct BudgetLeftOut: Hashable, Sendable, Identifiable {
    public var line: Int
    /// The row's category text (or its first cell) as the file writes it.
    public var name: String
    public var reason: String
    public var id: Int { line }
}

/// A budget file read with a layout: the rows of one month.
public struct BudgetFile: Hashable, Sendable {
    public var layout: BudgetLayout
    public var rows: [BudgetFileRow]
    public var leftOut: [BudgetLeftOut]
    /// The month the amounts are from (first day, local noon); nil = the file has no month column.
    public var month: Date?
    /// Distinct months in the file (1 for a file without a month column).
    public var monthCount: Int
}

/// A month cell like "Jan 2026", "January 2026", "2026-01", "2026-01-01", "1/2026", "01/2026", "1/1/2026".
public struct BudgetMonth: Hashable, Comparable, Sendable {
    public var year: Int
    public var month: Int

    public static func < (a: BudgetMonth, b: BudgetMonth) -> Bool { (a.year, a.month) < (b.year, b.month) }
}

public enum BudgetImport {
    /// One line "how to get this file" per source (IMP-39 style; never a link — no network). Shown in
    /// onboarding's "Bring my data".
    public static let hints: [(name: String, text: String)] = [
        ("YNAB budgets (best known layout)",
         "YNAB on the web: the plan's name → Export Plan. Import the file whose name ends in “Plan.csv” (the other one "
             + "has your transactions)."),
        ("Monarch budgets (best known layout)",
         "Monarch on the web: Budget → the ⋯ menu → Export / Download CSV."),
        ("Budgets from a spreadsheet",
         "Any sheet with a category column and a monthly amount column (CSV, Excel .xlsx or pasted cells). Also in "
             + "Budgets → Import budgets…"),
    ]

    // MARK: - Detection

    /// Header keys (`ImportTable.key`) of a monthly amount column, best first.
    static let amountKeys = ["assigned", "budgeted", "budget", "monthlybudget", "budgetamount", "planned", "plannedamount",
                             "monthlylimit", "limit", "monthly", "permonth", "amount"]
    static let categoryKeys = ["category", "categoryname", "subcategory", "envelope", "budgetcategory"]
    /// Columns a transactions, positions or values file has and a budget sheet doesn't.
    static let notBudgetKeys: Set<String> = ["date", "transactiondate", "posteddate", "postingdate", "merchant", "payee",
                                              "description", "account", "accountname", "symbol", "quantity", "inflow",
                                              "outflow", "debit", "credit", "balance", "value", "type", "memo"]

    /// The layout of a budget file, from its header: YNAB's plan, Monarch's budget (best known) or a
    /// sheet with a category and a monthly amount column (prefilled for the user to confirm). nil = not a
    /// budget file (a transactions, positions or values file, or no recognisable columns).
    public static func detect(_ table: ImportTable) -> BudgetLayout? {
        guard table.bankFile == nil else { return nil }
        let keys = table.headerKeys
        func index(_ names: String...) -> Int? {
            for name in names { if let i = keys.firstIndex(of: name) { return i } }
            return nil
        }
        // YNAB (web): Month, Category Group/Category, Category Group, Category, Assigned|Budgeted, Activity, Available.
        if let month = index("month"), let amount = index("assigned", "budgeted"),
           index("activity") != nil, index("available") != nil {
            let combined = index("categorygroup/category")
            if let category = index("category") {
                return BudgetLayout(source: .ynab, categoryColumn: category, amountColumn: amount,
                                    groupColumn: index("categorygroup"), monthColumn: month, combinedColumn: combined)
            }
            if let combined {
                return BudgetLayout(source: .ynab, categoryColumn: combined, amountColumn: amount,
                                    groupColumn: index("categorygroup"), monthColumn: month, combinedColumn: combined)
            }
        }
        // YNAB 4: Month, Category, Master Category, Sub Category, Budgeted, Outflows, Category Balance.
        if let month = index("month"), let amount = index("budgeted"), let sub = index("subcategory"),
           let master = index("mastercategory"), index("outflows") != nil || index("categorybalance") != nil {
            return BudgetLayout(source: .ynab, categoryColumn: sub, amountColumn: amount, groupColumn: master, monthColumn: month)
        }
        let set = Set(keys)
        // Monarch (best known): Category + a planned amount + Actual / Remaining; no YNAB columns.
        if let category = index("category"), let amount = index("budget", "budgeted", "planned", "plannedamount", "budgetamount"),
           index("actual", "actualamount", "remaining", "remainingamount") != nil, !set.contains("activity"), !set.contains("available") {
            return BudgetLayout(source: .monarch, categoryColumn: category, amountColumn: amount,
                                groupColumn: index("group", "categorygroup"), monthColumn: index("month", "date"))
        }
        // A budget sheet: a category column and an amount column, nothing a transactions file has.
        guard set.isDisjoint(with: notBudgetKeys), let category = categoryKeys.lazy.compactMap({ keys.firstIndex(of: $0) }).first,
              let amount = amountKeys.lazy.compactMap({ keys.firstIndex(of: $0) }).first else { return nil }
        return BudgetLayout(source: .sheet, categoryColumn: category, amountColumn: amount, monthColumn: index("month"))
    }

    /// A starting layout for "Which column is the category / the monthly amount?" on any table: the
    /// detected one, else the first text column and the first column whose cells are mostly numbers.
    public static func suggest(_ table: ImportTable) -> BudgetLayout {
        if let detected = detect(table) { return detected }
        let keys = table.headerKeys
        let width = table.rows.map(\.fields.count).max() ?? 0
        let body = table.rows.dropFirst().prefix(50)
        func numberShare(_ column: Int) -> Int {
            body.filter { $0.fields.indices.contains(column) && ImportParser.amount($0.fields[column]) != nil }.count
        }
        let category = categoryKeys.lazy.compactMap({ keys.firstIndex(of: $0) }).first
            ?? (0..<max(width, 1)).first(where: { numberShare($0) * 2 < max(body.count, 1) }) ?? 0
        let amount = amountKeys.lazy.compactMap({ keys.firstIndex(of: $0) }).first
            ?? (0..<max(width, 1)).filter({ $0 != category }).max(by: { numberShare($0) < numberShare($1) })
            ?? min(1, max(width - 1, 0))
        return BudgetLayout(source: .sheet, categoryColumn: category, amountColumn: amount, monthColumn: keys.firstIndex(of: "month"))
    }

    /// The header row's cell texts (for the column pickers).
    public static func columnNames(_ table: ImportTable) -> [String] {
        let width = table.rows.map(\.fields.count).max() ?? 0
        let header = table.rows.first?.fields ?? []
        return (0..<width).map { i in
            let text = header.indices.contains(i) ? MerchantSuggester.collapse(header[i]) : ""
            return text.isEmpty ? "Column \(i + 1)" : text
        }
    }

    // MARK: - Reading

    /// The rows of the latest full month (the latest month before `now`'s; a file of only this or later
    /// months: its first month). Every row of that month that isn't imported is listed with the reason;
    /// rows of other months are not listed (only counted in `monthCount`).
    public static func read(_ table: ImportTable, layout: BudgetLayout, calendar: Calendar, now: Date) -> BudgetFile {
        let body = Array(table.rows.dropFirst())
        func cell(_ row: ImportTable.Row, _ column: Int?) -> String {
            guard let column, row.fields.indices.contains(column) else { return "" }
            return MerchantSuggester.collapse(row.fields[column].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // The month of each row; the chosen month.
        var chosen: BudgetMonth?
        var monthOf: [Int: BudgetMonth] = [:]
        var months = Set<BudgetMonth>()
        if let column = layout.monthColumn {
            for (i, row) in body.enumerated() {
                if let m = month(cell(row, column)) { monthOf[i] = m; months.insert(m) }
            }
            let comps = calendar.dateComponents([.year, .month], from: now)
            let current = BudgetMonth(year: comps.year ?? 0, month: comps.month ?? 0)
            chosen = months.filter { $0 < current }.max() ?? months.min()
        }
        // The chosen month's rows, and rows whose month is blank or unreadable (listed with the reason).
        let picked: [(row: ImportTable.Row, month: BudgetMonth?)] = body.enumerated().compactMap { i, row in
            guard layout.monthColumn != nil else { return (row, nil) }
            if let m = monthOf[i] { return m == chosen ? (row, m) : nil }
            return (row, nil)
        }
        let mark = ImportNumbers.decideMark(picked.map { cell($0.row, layout.amountColumn) })
        var rows: [BudgetFileRow] = []
        var leftOut: [BudgetLeftOut] = []
        var seen: [String: Int] = [:]
        for (row, rowMonth) in picked {
            var name = cell(row, layout.categoryColumn)
            var group = layout.groupColumn.map { cell(row, $0) }.flatMap { $0.isEmpty ? nil : $0 }
            if layout.combinedColumn == layout.categoryColumn, let colon = name.range(of: ": ") {
                group = group ?? String(name[..<colon.lowerBound])
                name = String(name[colon.upperBound...])
            }
            let rawAmount = cell(row, layout.amountColumn)
            if name.isEmpty && rawAmount.isEmpty { continue } // a blank row
            func leave(_ reason: String) {
                let shown = name.isEmpty ? (row.fields.map { MerchantSuggester.collapse($0) }.first { !$0.isEmpty } ?? "") : name
                leftOut.append(BudgetLeftOut(line: row.line, name: shown, reason: reason))
            }
            if isTotal(name) || group.map(isTotal) == true { leave("A total, not a category."); continue }
            if let m = layout.monthColumn, rowMonth == nil {
                let text = cell(row, m)
                leave(text.isEmpty ? "No month." : "The month “\(text)” can't be read.")
                continue
            }
            if name.isEmpty { leave("No category name."); continue }
            if let reason = sourceReason(name: name, group: group, source: layout.source) { leave(reason); continue }
            if rawAmount.isEmpty { leave("No amount — a group heading?"); continue }
            guard let amount = ImportNumbers.amount(rawAmount, mark: mark) else { leave("Not a number: “\(rawAmount)”."); continue }
            if amount == 0 { leave("No budget (0)."); continue }
            if amount < 0 { leave("A negative amount isn't a budget."); continue }
            let key = foldName(name)
            if let first = seen[key] { leave("The same category as line \(first)."); continue }
            seen[key] = row.line
            rows.append(BudgetFileRow(line: row.line, name: name, group: group, amount: amount))
        }
        let monthDate = chosen.flatMap { calendar.date(from: DateComponents(year: $0.year, month: $0.month, day: 1, hour: 12)) }
        return BudgetFile(layout: layout, rows: rows, leftOut: leftOut, month: monthDate,
                          monthCount: layout.monthColumn == nil ? 1 : months.count)
    }

    /// "Total", "Grand total", "Total Bills", "Bills total", "Sum".
    static func isTotal(_ text: String) -> Bool {
        let words = foldName(text).split(separator: " ")
        guard let first = words.first, let last = words.last else { return false }
        return first == "total" || last == "total" || words == ["sum"] || first == "subtotal" || last == "subtotal"
    }

    /// Rows a source's layout says are not spending budgets.
    static func sourceReason(name: String, group: String?, source: BudgetFileSource) -> String? {
        let g = group.map(foldName) ?? ""
        let n = foldName(name)
        switch source {
        case .ynab:
            if g.hasPrefix("hidden categor") || n.hasSuffix("hidden") { return "Hidden in YNAB." }
            if g == "credit card payment" { return "A credit card payment, not spending." }
            if g == "inflow" || n.hasPrefix("inflow") || n == "ready to assign" || n == "to be budgeted" {
                return "Income (Ready to Assign), not a budget."
            }
            if g == "internal master category" { return "YNAB's own category, not a budget." }
        case .monarch:
            if g == "income" { return "Income, not a spending budget." }
            if g == "transfer" { return "A transfer, not spending." }
        case .sheet:
            break
        }
        return nil
    }

    /// The month of a cell, or nil.
    public static func month(_ raw: String) -> BudgetMonth? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // An Excel serial (an `.xlsx` date cell).
        if text.count == 5, let serial = Int(text), let civil = ExcelDates.civil(serial: serial, date1904: false) {
            return BudgetMonth(year: civil.year, month: civil.month)
        }
        let tokens = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard tokens.count >= 2, tokens.count <= 3 else { return nil }
        func valid(_ y: Int, _ m: Int) -> BudgetMonth? { (1...12).contains(m) && (1900...2200).contains(y) ? BudgetMonth(year: y, month: m) : nil }
        if let name = monthNumber(tokens[0]) {
            // "Jan 2026", "January 2026", "Jan 1, 2026".
            guard let y = tokens.last.flatMap({ Int($0) }), tokens.last?.count == 4 else { return nil }
            return valid(y, name)
        }
        if tokens.count >= 2, let name = monthNumber(tokens[1]), let y = tokens.last.flatMap({ Int($0) }), tokens.last?.count == 4 {
            return valid(y, name) // "1 Jan 2026", "01-Jan-2026"
        }
        let numbers = tokens.compactMap { Int($0) }
        guard numbers.count == tokens.count else { return nil }
        if tokens[0].count == 4 { return valid(numbers[0], numbers[1]) }            // 2026-01, 2026-01-01
        if tokens.last?.count == 4 { return valid(numbers[numbers.count - 1], numbers[0]) } // 1/2026, 1/1/2026 (month first)
        return nil
    }

    static func monthNumber(_ token: String) -> Int? {
        let names = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let lower = token.lowercased()
        guard lower.count >= 3, lower.allSatisfy(\.isLetter) else { return nil }
        if let i = names.firstIndex(where: { lower.hasPrefix($0) }) { return i + 1 }
        return nil
    }

    /// Category names compared folded (BUDIMP1): `MerchantSuggester.normalize` (case, spaces,
    /// apostrophes, accents) then `CategoryMapper.fold` (`&` = "and", a trailing "s" of each word).
    public static func foldName(_ name: String) -> String {
        CategoryMapper.fold(MerchantSuggester.normalize(name))
    }

    // MARK: - Plan

    /// Plan the file against the user's categories and budgets. `useFile`: lines whose file amount
    /// replaces an existing budget ("Use file's"); every other existing budget is kept ("Keep yours",
    /// the default). `idSeed`: the new records' ids derive from it and the line, so the preview's plan
    /// and the one Import writes are the same records (the app passes its session id). Pure.
    public static func plan(_ file: BudgetFile, categories: [Category], budgets: [Budget], useFile: Set<Int> = [],
                            idSeed: UUID = UUID()) -> BudgetImportPlan {
        var lines: [BudgetImportLine] = []
        var leftOut = file.leftOut
        var newCategories: [Category] = []
        var newBudgets: [Budget] = []
        var changes: [BudgetChange] = []
        var usedCategory: [UUID: Int] = [:]
        var parentCount = categories.filter(\.isParent).count
        for row in file.rows {
            switch match(row, in: categories) {
            case let .ambiguous(name):
                leftOut.append(BudgetLeftOut(line: row.line, name: row.name,
                                             reason: "More than one of your categories is named “\(name)”. Set this one on the Budgets screen."))
            case let .archived(category):
                leftOut.append(BudgetLeftOut(line: row.line, name: row.name,
                                             reason: "Your category “\(category.name)” is archived."))
            case let .existing(category):
                if let first = usedCategory[category.id] {
                    leftOut.append(BudgetLeftOut(line: row.line, name: row.name, reason: "The same category as line \(first)."))
                    continue
                }
                usedCategory[category.id] = row.line
                let theirs = budgets.filter { $0.categoryId == category.id }
                if theirs.count > 1 {
                    leftOut.append(BudgetLeftOut(line: row.line, name: row.name,
                                                 reason: "“\(category.name)” has more than one budget. Set it on the Budgets screen."))
                    continue
                }
                if let budget = theirs.first {
                    let state: BudgetImportLine.State
                    if budget.monthlyLimit == row.amount {
                        state = .same
                    } else if useFile.contains(row.line) {
                        state = .useFile
                        changes.append(BudgetChange(budgetId: budget.id, categoryId: category.id, from: budget.monthlyLimit, to: row.amount))
                    } else {
                        state = .keepYours
                    }
                    lines.append(BudgetImportLine(row: row, categoryId: category.id, categoryName: category.name, isNew: false,
                                                  yours: budget.monthlyLimit, state: state))
                } else {
                    let budget = Budget(id: derivedId(idSeed, line: row.line, kind: 1), categoryId: category.id, monthlyLimit: row.amount)
                    newBudgets.append(budget)
                    lines.append(BudgetImportLine(row: row, categoryId: category.id, categoryName: category.name, isNew: false,
                                                  yours: nil, state: .add))
                }
            case .none:
                let category = Category(id: derivedId(idSeed, line: row.line, kind: 2), name: row.name, parentId: nil, sortOrder: parentCount)
                parentCount += 1
                newCategories.append(category)
                newBudgets.append(Budget(id: derivedId(idSeed, line: row.line, kind: 1), categoryId: category.id, monthlyLimit: row.amount))
                lines.append(BudgetImportLine(row: row, categoryId: category.id, categoryName: row.name, isNew: true,
                                              yours: nil, state: .add))
            }
        }
        return BudgetImportPlan(file: file, lines: lines, leftOut: leftOut.sorted { $0.line < $1.line },
                                newCategories: newCategories, newBudgets: newBudgets, changes: changes)
    }

    /// A stable id for line `line`'s new record of `kind` (1 budget, 2 category) under `seed`.
    static func derivedId(_ seed: UUID, line: Int, kind: UInt8) -> UUID {
        var bytes = seed.uuid
        withUnsafeMutableBytes(of: &bytes) { p in
            p[0] ^= kind
            for i in 0..<4 { p[15 - i] ^= UInt8(truncatingIfNeeded: line >> (8 * i)) }
        }
        return UUID(uuid: bytes)
    }

    enum Match {
        case existing(Category)
        case archived(Category)
        case ambiguous(String)
        case none
    }

    /// The row's category among the user's (active and archived): a unique folded name; else, when
    /// several share it, the one under the uniquely named parent the file's group names; else ambiguous.
    static func match(_ row: BudgetFileRow, in categories: [Category]) -> Match {
        let key = foldName(row.name)
        let same = categories.filter { foldName($0.name) == key }
        var found: Category?
        if same.count == 1 {
            found = same[0]
        } else if same.count > 1 {
            if let group = row.group {
                let parents = categories.filter { $0.isParent && foldName($0.name) == foldName(group) }
                if parents.count == 1 {
                    let under = same.filter { $0.parentId == parents[0].id }
                    if under.count == 1 { found = under[0] }
                }
            }
            if found == nil { return .ambiguous(row.name) }
        }
        guard let found else { return .none }
        return found.isArchived ? .archived(found) : .existing(found)
    }
}

/// One budget change the import makes (an existing budget the user chose "Use file's" for).
public struct BudgetChange: Hashable, Sendable {
    public var budgetId: UUID
    public var categoryId: UUID
    public var from: Decimal
    public var to: Decimal
}

/// One imported row as the preview lists it.
public struct BudgetImportLine: Hashable, Sendable, Identifiable {
    public enum State: Hashable, Sendable {
        /// No budget yet: the file's amount is set.
        case add
        /// The user has a different budget and keeps it (the default).
        case keepYours
        /// The user chose the file's amount over theirs.
        case useFile
        /// The user's budget already is the file's amount: nothing to do.
        case same
    }

    public var row: BudgetFileRow
    public var categoryId: UUID
    /// The user's category name (an existing one) or the file's (a new one).
    public var categoryName: String
    /// "New category": created with the import.
    public var isNew: Bool
    /// The user's current budget, if any.
    public var yours: Decimal?
    public var state: State
    public var id: Int { row.line }
    /// The existing budget differs from the file's amount: the preview offers Keep yours / Use file's.
    public var hasChoice: Bool { state == .keepYours || state == .useFile }
}

/// What a budget import writes, exactly.
public struct BudgetImportPlan: Hashable, Sendable {
    public var file: BudgetFile
    public var lines: [BudgetImportLine]
    public var leftOut: [BudgetLeftOut]
    /// Top-level categories created with the import (their budgets are in `newBudgets`).
    public var newCategories: [Category]
    /// Budgets for categories without one (existing or new).
    public var newBudgets: [Budget]
    /// Existing budgets set to the file's amount (the user's "Use file's" only).
    public var changes: [BudgetChange]

    public var writesNothing: Bool { newCategories.isEmpty && newBudgets.isEmpty && changes.isEmpty }
    public var keptCount: Int { lines.filter { $0.state == .keepYours }.count }
    public var sameCount: Int { lines.filter { $0.state == .same }.count }

    /// "Adds 5 budgets (2 new categories), changes 1; keeps 2 of yours."
    public var summary: String {
        var parts: [String] = []
        if !newBudgets.isEmpty {
            var add = "adds \(BudgetImport.plural(newBudgets.count, "budget"))"
            if !newCategories.isEmpty { add += " (\(BudgetImport.plural(newCategories.count, "new category", "new categories")))" }
            parts.append(add)
        }
        if !changes.isEmpty { parts.append("changes \(changes.count) of yours to the file's amount") }
        if keptCount > 0 { parts.append("keeps \(keptCount) of yours") }
        if sameCount > 0 { parts.append("\(sameCount) already the same") }
        guard !parts.isEmpty else { return "Nothing to import." }
        let text = parts.joined(separator: ", ") + "."
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

// MARK: - Undo (kept for the session by the app; nothing stored — no schema change)

/// What one budget import wrote, to take it back.
public struct BudgetImportUndo: Hashable, Sendable {
    public var fileName: String
    public var time: Date
    public var createdCategories: [Category]
    public var createdBudgets: [Budget]
    public var changes: [BudgetChange]

    public init(fileName: String, time: Date, plan: BudgetImportPlan) {
        self.fileName = fileName
        self.time = time
        createdCategories = plan.newCategories
        createdBudgets = plan.newBudgets
        changes = plan.changes
    }

    /// BUDSUG1: the same record for a suggestion plan (it never creates a category).
    public init(fileName: String, time: Date, createdCategories: [Category], createdBudgets: [Budget], changes: [BudgetChange]) {
        self.fileName = fileName
        self.time = time
        self.createdCategories = createdCategories
        self.createdBudgets = createdBudgets
        self.changes = changes
    }
}

/// What Undo does, against the store as it is now. Only what the import wrote and nobody changed since.
public struct BudgetUndoPlan: Hashable, Sendable {
    public var deleteBudgets: [UUID]
    public var restore: [BudgetChange]
    public var deleteCategories: [UUID]
    /// "Kept the budget for Groceries: changed since the import." — one line per thing kept.
    public var kept: [String]

    public var removedOrRestored: Int { deleteBudgets.count + restore.count }

    /// Undo of `undo`. `categories` / `budgets`: the store now; `usedCategoryIds`: categories any
    /// transaction or recurring rule uses (a created category they use is kept).
    public static func make(_ undo: BudgetImportUndo, categories: [Category], budgets: [Budget],
                            usedCategoryIds: Set<UUID>) -> BudgetUndoPlan {
        var deleteBudgets: [UUID] = []
        var restore: [BudgetChange] = []
        var kept: [String] = []
        let budgetById = Dictionary(budgets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let categoryById = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func name(_ id: UUID) -> String { categoryById[id]?.name ?? "a category" }
        for created in undo.createdBudgets {
            guard let now = budgetById[created.id] else { continue } // removed since: nothing to do
            if now == created { deleteBudgets.append(created.id) } else { kept.append("Kept the budget for \(name(created.categoryId)): changed since the import.") }
        }
        for change in undo.changes {
            guard let now = budgetById[change.budgetId] else { continue }
            if now.monthlyLimit == change.to, now.categoryId == change.categoryId { restore.append(change) }
            else { kept.append("Kept the budget for \(name(change.categoryId)): changed since the import.") }
        }
        let remaining = budgets.filter { !deleteBudgets.contains($0.id) }
        var deleteCategories: [UUID] = []
        for created in undo.createdCategories {
            guard let now = categoryById[created.id] else { continue }
            let used = usedCategoryIds.contains(created.id) || remaining.contains { $0.categoryId == created.id }
                || categories.contains { $0.parentId == created.id }
            if now == created, !used { deleteCategories.append(created.id) }
            else { kept.append("Kept the category \(now.name): \(now == created ? "it's in use" : "changed since the import").") }
        }
        return BudgetUndoPlan(deleteBudgets: deleteBudgets, restore: restore, deleteCategories: deleteCategories, kept: kept)
    }
}

extension BudgetImport {
    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n) \(n == 1 ? one : (many ?? one + "s"))"
    }
}
