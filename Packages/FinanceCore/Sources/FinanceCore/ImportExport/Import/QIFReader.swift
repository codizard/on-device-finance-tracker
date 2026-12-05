import Foundation

// Import I4 part 1 (IMPORT.md IMP-44, §3.1 Quicken row): QIF — `!Type:Bank` / `CCard` / `Cash` (and
// `Oth A` / `Oth L`) sections of records ended by `^`: `D` date, `T`/`U` amount, `P` payee, `M` memo,
// `L` category or `[Account]` (a transfer), `N` check number, `S`/`E`/`$` splits. `!Account` blocks name
// the account of the sections that follow (Quicken's "all accounts" export). Investment sections and
// lists (categories, classes, memorized payees, …) are skipped. Pure; never throws.

public enum QIFReader {
    /// The first non-blank line is a QIF header (`!Type:…`, `!Account`, `!Option:…`).
    public static func looksLikeQIF(_ text: String) -> Bool {
        guard let first = text.split(whereSeparator: \.isNewline).lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty && $0 != "\u{FEFF}" }) else { return false }
        let line = first.hasPrefix("\u{FEFF}") ? String(first.dropFirst()) : first
        let lower = line.lowercased()
        return lower.hasPrefix("!type:") || lower.hasPrefix("!account") || lower.hasPrefix("!option:")
    }

    private enum Section {
        case none
        case transactions(BankStatement.AccountKind)
        case investment
        /// Category / class / memorized lists, prices, securities: records skipped.
        case list
        /// After `!Account`: records name accounts.
        case accounts
    }

    private struct Record {
        var startLine = 0
        var fields: [(code: Character, value: String, line: Int)] = []
        var isEmpty: Bool { fields.isEmpty }
        func first(_ code: Character) -> String? { fields.first { $0.code == code }?.value }
    }

    /// Text → statements, one per account. `.unreadable`: no section, a line outside any section, or a
    /// last record without its `^` (a cut-off file); `.investment`: investment sections only.
    public static func read(_ text: String) -> Result<BankFile, BankFileError> {
        var section = Section.none
        var autoSwitchList = false
        var currentName = ""
        var currentKind: BankStatement.AccountKind?
        var statements: [BankStatement] = []
        var sawInvestment = false
        var record = Record()
        var count = 0

        func statementIndex(kind: BankStatement.AccountKind) -> Int {
            let key = ImportPlan.fileAccountKey(currentName)
            if let i = statements.firstIndex(where: { ImportPlan.fileAccountKey($0.accountName) == key }) { return i }
            statements.append(BankStatement(kind: currentKind ?? kind, accountName: currentName))
            return statements.count - 1
        }

        func finish(_ r: Record) -> BankFileError? {
            switch section {
            case let .transactions(kind):
                let i = statementIndex(kind: kind)
                let base = BankTransaction(line: r.startLine, dateText: normalizedDate(r.first("D") ?? ""),
                                           amountText: r.first("T") ?? r.first("U") ?? "",
                                           payee: r.first("P") ?? "", memo: r.first("M") ?? "",
                                           checkNumber: r.first("N") ?? "")
                let splits = splitParts(r)
                if splits.isEmpty {
                    var t = base
                    (t.category, t.transferAccount) = category(r.first("L") ?? "")
                    statements[i].transactions.append(t)
                    count += 1
                } else {
                    // Parts that don't add up to the record's `T`: every part is flagged, never silently
                    // added as if they did (Guardrails review).
                    let reason = splitsMismatch(total: base.amountText, parts: splits.map(\.amount))
                    for s in splits {
                        var t = base
                        t.line = s.line
                        t.amountText = s.amount
                        if !s.memo.isEmpty { t.memo = s.memo }
                        (t.category, t.transferAccount) = category(s.category)
                        t.reviewReason = reason
                        statements[i].transactions.append(t)
                        count += 1
                    }
                }
                if count > ImportLimits.maxRows { return .tooManyRows }
            case .accounts:
                // `!Option:AutoSwitch` … `!Clear:AutoSwitch` is Quicken's account list: names only.
                guard !autoSwitchList else { break }
                currentName = MerchantSuggester.collapse(r.first("N") ?? "")
                currentKind = accountKind(r.first("T") ?? "")
            case .investment:
                sawInvestment = true
            case .list, .none:
                break
            }
            return nil
        }

        var lineNumber = 0
        var previousCR = false
        var lineStart = text.startIndex
        var lines: [(Int, Substring)] = []
        // Physical lines (CRLF, LF, lone CR), numbered like a text editor.
        for i in text.indices {
            let c = text[i]
            if c == "\r\n" || c == "\n" || c == "\r" {
                if !(previousCR && c == "\n") { lineNumber += 1; lines.append((lineNumber, text[lineStart..<i])) }
                previousCR = c == "\r"
                lineStart = text.index(after: i)
            } else {
                previousCR = false
            }
        }
        if lineStart < text.endIndex { lineNumber += 1; lines.append((lineNumber, text[lineStart...])) }

        for (number, raw) in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
            if line.isEmpty { continue }
            if line.hasPrefix("!") {
                guard record.isEmpty else { return .failure(.unreadable) }
                let header = line.dropFirst().lowercased().replacingOccurrences(of: " ", with: "")
                if header.hasPrefix("type:") {
                    switch header.dropFirst(5) {
                    case "bank": section = .transactions(.checking)
                    case "ccard": section = .transactions(.creditCard)
                    case "cash": section = .transactions(.cash)
                    case "otha", "othl": section = .transactions(.other)
                    case "invst", "port": section = .investment
                    default: section = .list
                    }
                } else if header == "account" {
                    section = .accounts
                } else if header == "option:autoswitch" {
                    autoSwitchList = true
                } else if header == "clear:autoswitch" {
                    autoSwitchList = false
                } else {
                    section = .list
                }
                continue
            }
            if case .none = section { return .failure(.unreadable) }
            if line.hasPrefix("^") {
                if let error = finish(record) { return .failure(error) }
                record = Record()
                continue
            }
            let code = line.first!.uppercased().first!
            if record.isEmpty { record.startLine = number }
            record.fields.append((code, String(line.dropFirst()).trimmingCharacters(in: .whitespaces), number))
        }
        // A record without its `^` at the end: the file was cut off (a half amount must not be read).
        guard record.isEmpty else { return .failure(.unreadable) }
        let withRows = statements.filter { !$0.transactions.isEmpty }
        if withRows.isEmpty {
            if sawInvestment { return .failure(.investment) }
            if statements.isEmpty, case .none = section { return .failure(.unreadable) }
        }
        return .success(BankFile(kind: .qif, statements: withRows))
    }

    /// `S` (category), `E` (memo), `$` (amount) in order; a part starts at each `S` (or at a `$` that
    /// follows a part that already has its amount).
    private static func splitParts(_ r: Record) -> [(category: String, memo: String, amount: String, line: Int)] {
        var parts: [(category: String, memo: String, amount: String, line: Int)] = []
        for f in r.fields {
            switch f.code {
            case "S": parts.append((f.value, "", "", f.line))
            case "E":
                if parts.isEmpty || !parts[parts.count - 1].amount.isEmpty { parts.append(("", f.value, "", f.line)) }
                else { parts[parts.count - 1].memo = f.value }
            case "$":
                if parts.isEmpty || !parts[parts.count - 1].amount.isEmpty { parts.append(("", "", f.value, f.line)) }
                else { parts[parts.count - 1].amount = f.value }
            default: break
            }
        }
        return parts
    }

    /// "The parts don't add up to the total in the file (-$140.00 vs -$150.00)": the parts' sum, then the
    /// record's `T`; nil when they agree, or when `T` or a part isn't a number (that part is refused anyway).
    static func splitsMismatch(total: String, parts: [String]) -> String? {
        guard let t = BankFileParser.amount(total) else { return nil }
        var sum: Decimal = 0
        for p in parts {
            guard let a = BankFileParser.amount(p) else { return nil }
            sum += a
        }
        guard sum != t else { return nil }
        return "The parts don't add up to the total in the file (\(PositionsCSV.money(sum)) vs \(PositionsCSV.money(t)))"
    }

    /// `L` / `S`: `[Account]` (optionally `/Class`) is a transfer to that account; else the category text.
    static func category(_ raw: String) -> (category: String, transfer: String?) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let name = s[s.index(after: s.startIndex)..<close].trimmingCharacters(in: .whitespaces)
            return ("", name)
        }
        return (s, nil)
    }

    static func accountKind(_ raw: String) -> BankStatement.AccountKind? {
        switch raw.lowercased().replacingOccurrences(of: " ", with: "") {
        case "bank": return .checking
        case "ccard", "creditcard": return .creditCard
        case "cash": return .cash
        case "otha", "othl": return .other
        default: return nil
        }
    }

    /// `1/15'26` → `1/15/2026`, ` 1/ 5'26` → `1/5/2026` (Quicken writes `'` before years from 2000);
    /// anything else as written, spaces removed.
    static func normalizedDate(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: " ", with: "")
        guard let apostrophe = s.firstIndex(of: "'") else { return s }
        let year = s[s.index(after: apostrophe)...]
        if year.count == 1 || year.count == 2, year.allSatisfy(\.isNumber), let y = Int(year) {
            s = String(s[..<apostrophe]) + "/" + String(2000 + y)
        } else {
            s.replaceSubrange(apostrophe...apostrophe, with: "/")
        }
        return s
    }
}
