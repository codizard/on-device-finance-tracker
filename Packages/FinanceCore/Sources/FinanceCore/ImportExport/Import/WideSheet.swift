import Foundation

// Import I2, IMP-46 (docs/requirements/IMPORT.md §7.9): a values sheet laid out WIDE — the user's own
// case, a year of account values kept in Excel — read as dated account values:
// (a) a date column plus one column per account (header = account name), or
// (b) one row per account plus one column per date (header = a date).
// Each non-empty cell becomes one `date,account,value` row of a `ValuesFile`; empty cells are skipped,
// never read as 0; a column or row named like a total is listed and off by default. The values preview
// and its rules then apply unchanged (GR-14). Pure.

public enum WideSheet {
    /// One account of the sheet: a column (by account) or a row (by date).
    public struct Series: Hashable, Sendable, Identifiable {
        /// As the sheet writes it, spaces collapsed.
        public var name: String
        /// Column index (by account) or index into `table.rows` (by date).
        public var index: Int
        /// Cells with a number.
        public var valueCount: Int
        /// "Total", "Net worth", "Sum": off by default (IMP-46).
        public var isTotal: Bool
        public var id: String { name.lowercased() }
    }

    /// A date in either order (detection only: the order is decided over the column, IMP-13).
    static func isDate(_ text: String, calendar: Calendar, now: Date) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        if ImportDates.monthOnly(t) != nil { return true }
        return ImportParser.day(t, calendar: calendar, now: now, order: .monthFirst) != nil
            || ImportParser.day(t, calendar: calendar, now: now, order: .dayFirst) != nil
    }

    static func isNumber(_ text: String) -> Bool {
        if case .number = ImportNumbers.valueCell(text, mark: .point) { return true }
        if case .number = ImportNumbers.valueCell(text, mark: .comma) { return true }
        return false
    }

    static func cell(_ row: ImportTable.Row, _ i: Int) -> String {
        row.fields.indices.contains(i) ? row.fields[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    /// The shape, by evidence only: (a) the first column whose every filled cell is a date (its header
    /// isn't one) with numbers in the other columns; (b) every header but the first is a date, the first
    /// column holds names, the rest numbers. nil = not a wide values sheet.
    public static func detect(_ table: ImportTable, calendar: Calendar, now: Date) -> (kind: ImportLayoutKind, labelColumn: Int)? {
        guard let header = table.rows.first?.fields, header.count >= 2, table.rows.count >= 2 else { return nil }
        let data = Array(table.rows.dropFirst())
        let width = max(header.count, data.map(\.fields.count).max() ?? 0)

        func numbersElsewhere(than label: Int, rows: [ImportTable.Row]) -> Bool {
            var numbers = 0, other = 0
            for r in rows {
                for i in 0..<width where i != label {
                    let c = cell(r, i)
                    if c.isEmpty { continue }
                    if case .none = DecimalText.cell(c) { continue }
                    if isNumber(c) { numbers += 1 } else { other += 1 }
                }
            }
            return numbers > 0 && numbers * 5 >= (numbers + other) * 4
        }

        // (b) by date: every header but the first is a date.
        let dateHeaders = header.dropFirst().filter { isDate($0, calendar: calendar, now: now) }.count
        if dateHeaders >= 1, dateHeaders == header.count - 1, !isDate(header[0], calendar: calendar, now: now) {
            let labels = data.map { cell($0, 0) }.filter { !$0.isEmpty }
            if !labels.isEmpty, labels.allSatisfy({ !isDate($0, calendar: calendar, now: now) && !isNumber($0) }),
               numbersElsewhere(than: 0, rows: data) {
                return (.valuesByDate, 0)
            }
        }
        // (a) by account: a date column, account names above the others.
        for label in 0..<min(header.count, 3) {
            let filled = data.map { cell($0, label) }.filter { !$0.isEmpty }
            guard !filled.isEmpty, filled.allSatisfy({ isDate($0, calendar: calendar, now: now) }),
                  !isDate(header[label], calendar: calendar, now: now) else { continue }
            let names = header.enumerated().filter { $0.offset != label }.map { $0.element.trimmingCharacters(in: .whitespaces) }
            guard names.contains(where: { !$0.isEmpty }), names.allSatisfy({ !isDate($0, calendar: calendar, now: now) }),
                  numbersElsewhere(than: label, rows: data) else { continue }
            return (.valuesByAccount, label)
        }
        return nil
    }

    /// "Total", "Totals", "Net worth", "Sum", "Grand total", "Total assets", "Subtotal".
    public static func isTotal(_ name: String) -> Bool {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard let first = words.first else { return false }
        if ["networth", "sum", "grandtotal", "nettotal"].contains(words.joined()) { return true }
        return ["total", "totals", "subtotal"].contains(first)
    }

    /// The accounts the sheet has, in sheet order (the mapping screen's list with a switch each).
    public static func series(_ table: ImportTable, layout: ImportLayout) -> [Series] {
        guard let header = table.rows.first?.fields, let label = layout.labelColumn else { return [] }
        let data = Array(table.rows.dropFirst())
        switch layout.kind {
        case .valuesByAccount:
            let width = max(header.count, data.map(\.fields.count).max() ?? 0)
            return (0..<width).filter { $0 != label }.compactMap { i in
                let name = MerchantSuggester.collapse(header.indices.contains(i) ? header[i] : "")
                let count = data.filter { isNumber(cell($0, i)) }.count
                guard !name.isEmpty || count > 0 else { return nil }
                return Series(name: name, index: i, valueCount: count, isTotal: isTotal(name))
            }
        case .valuesByDate:
            return data.enumerated().compactMap { offset, row in
                let name = MerchantSuggester.collapse(cell(row, label))
                let count = row.fields.indices.filter { $0 != label && isNumber(cell(row, $0)) }.count
                guard !name.isEmpty || count > 0 else { return nil }
                return Series(name: name, index: offset + 1, valueCount: count, isTotal: isTotal(name))
            }
        case .transactions:
            return []
        }
    }

    /// The names switched off by default: every total.
    public static func defaultSkipped(_ table: ImportTable, layout: ImportLayout) -> [String] {
        series(table, layout: layout).filter(\.isTotal).map(\.name)
    }

    /// The sheet as a values file: one row per non-empty cell of an account that isn't switched off
    /// (`layout.skipped`, by name, case-insensitive). Unreadable cells are listed with their line and
    /// account; the values preview's own rules decide the rest (GR-14).
    public static func values(_ table: ImportTable, layout: ImportLayout, calendar: Calendar, now: Date) -> ValuesFile {
        guard let header = table.rows.first?.fields, let label = layout.labelColumn,
              layout.kind != .transactions else {
            return ValuesFile(preset: .native, rows: [], skipped: [], failure: "No values found in this sheet.")
        }
        // The values import's own limits (P2b) apply to a sheet too.
        if table.text.utf8.count > ValuesCSV.maxBytes {
            return ValuesFile(preset: .native, rows: [], skipped: [], failure: PositionsCSV.tooLargeMessage)
        }
        let today = calendar.startOfDay(for: now)
        let order = layout.dateOrder ?? .monthFirst
        let off = Set(layout.skipped.map { $0.lowercased() })
        var rows: [ValuesRow] = []
        var skipped: [SkippedRow] = []
        // One line per account with negative values (I2 NIT: a card or overdraft column listed every
        // cell): at the first one's place, with the count and that first value.
        var negatives: [String: (index: Int, count: Int, first: String)] = [:]

        func noon(_ d: Date) -> Date {
            let start = calendar.startOfDay(for: d)
            return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start) ?? start
        }
        func add(line: Int, day: Date, name: String, text: String) {
            switch ImportNumbers.valueCell(text, mark: layout.decimalMark) {
            case .none: return                                     // empty, "-", "n/a": never 0
            case let .invalid(reason): skipped.append(SkippedRow(row: line, reason: "\(name): Value: \(reason)"))
            case let .number(canonical):
                guard let d = DecimalText.decimal(canonical) else {
                    skipped.append(SkippedRow(row: line, reason: "\(name): Value: Not a number: '\(text)'"))
                    return
                }
                let value = Valuation.normalize(d)
                guard value >= 0 else {
                    if let n = negatives[name] {
                        negatives[name] = (n.index, n.count + 1, n.first)
                    } else {
                        negatives[name] = (skipped.count, 1, text)
                        skipped.append(SkippedRow(row: line, reason: ""))
                    }
                    return
                }
                rows.append(ValuesRow(line: line, day: noon(day), accountName: name, value: value, note: ""))
            }
        }

        let data = Array(table.rows.dropFirst())
        switch layout.kind {
        case .valuesByAccount:
            let columns = series(table, layout: layout).filter { !off.contains($0.name.lowercased()) }
            for r in data {
                let dateText = cell(r, label)
                let filled = columns.contains { !cell(r, $0.index).isEmpty }
                if dateText.isEmpty {
                    if filled { skipped.append(SkippedRow(row: r.line, reason: "No date")) }
                    continue
                }
                guard let day = ImportParser.day(dateText, calendar: calendar, now: now, order: order, monthDay: layout.monthDay) else {
                    skipped.append(SkippedRow(row: r.line, reason: "Invalid date '\(dateText)'"))
                    continue
                }
                guard calendar.startOfDay(for: day) <= today else {
                    if filled { skipped.append(SkippedRow(row: r.line, reason: "The date \(dateText) is in the future")) }
                    continue
                }
                for c in columns {
                    let text = cell(r, c.index)
                    guard !text.isEmpty else { continue }
                    guard !c.name.isEmpty else {
                        skipped.append(SkippedRow(row: r.line, reason: "Column \(c.index + 1) has no account name"))
                        continue
                    }
                    add(line: r.line, day: day, name: c.name, text: text)
                }
            }
        case .valuesByDate:
            var dates: [(index: Int, day: Date)] = []
            for (i, h) in header.enumerated() where i != label {
                let t = h.trimmingCharacters(in: .whitespacesAndNewlines)
                let hasValues = data.contains { !cell($0, i).isEmpty }
                guard let day = ImportParser.day(t, calendar: calendar, now: now, order: order, monthDay: layout.monthDay) else {
                    if hasValues { skipped.append(SkippedRow(row: table.rows[0].line, reason: "Column '\(t)' isn't a date: left out")) }
                    continue
                }
                guard calendar.startOfDay(for: day) <= today else {
                    if hasValues { skipped.append(SkippedRow(row: table.rows[0].line, reason: "The date \(t) is in the future")) }
                    continue
                }
                dates.append((i, day))
            }
            for r in data {
                let name = MerchantSuggester.collapse(cell(r, label))
                if off.contains(name.lowercased()) { continue }
                let filled = dates.contains { !cell(r, $0.index).isEmpty }
                guard !name.isEmpty else {
                    if filled { skipped.append(SkippedRow(row: r.line, reason: "No account name")) }
                    continue
                }
                for d in dates {
                    let text = cell(r, d.index)
                    guard !text.isEmpty else { continue }
                    add(line: r.line, day: d.day, name: name, text: text)
                }
            }
        case .transactions:
            break
        }
        for (name, n) in negatives {
            skipped[n.index].reason = n.count == 1
                ? "\(name): A value can't be negative (\(n.first))"
                : "\(name): \(n.count) values can't be negative (the first: \(n.first)) — left out"
        }
        skipped.sort { $0.row < $1.row }
        if rows.count > ValuesCSV.maxRows {
            return ValuesFile(preset: .native, rows: [], skipped: [],
                              failure: "This sheet has more than 20,000 values, too many to import at once.")
        }
        return ValuesFile(preset: .native, rows: rows, skipped: skipped,
                          failure: rows.isEmpty ? "No values found in this sheet." : nil)
    }
}
