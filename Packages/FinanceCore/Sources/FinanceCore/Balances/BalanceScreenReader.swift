import Foundation

/// Reads balances from the OCR lines of a bank, card, brokerage, loan or home-value screenshot
/// (Accounts & net worth A4, docs/requirements/ACCOUNTS_NET_WORTH.md §5.6, ACC-30/31). Pure: the app
/// runs Vision on the image (`OCRService`) and hands the lines here; nothing is kept but the
/// `Reading` (labels, amounts, masked account titles — never the lines, never a full account
/// number, ACC-GR-12).
///
/// Rules (wrong suggestions are worse than none):
/// - A **candidate** is an amount next to a balance label: on the same row, the row below the label
///   (the amount right under it), or — a label-only row right under an amount-only row (bank account
///   lists) — the row above. An account list row with a last-4 and an amount but no label is a
///   candidate too (`accountRow`), used only to match an account by its last-4 (never filled from the
///   one-account tiers). Unlabeled amounts are never candidates.
/// - **Never a candidate**: amounts owned by "Available credit", "Credit limit", "Minimum payment",
///   "Payment due", "Amount due", "Buying power", "Cash available to trade / withdraw", "Today's
///   change", "Day's gain", "Escrow", "Rewards", "Pending" …; percentages; changes written with `+`;
///   other currencies (€, £, ¥).
/// - **Sign**: as shown — a minus, parentheses or `CR` make it negative (an overdraft; a card's or a
///   loan's credit). The field it fills is in the screen's own terms ("Balance", "What you owe",
///   "Value"), so the number goes into the field unchanged; an investment value or a property
///   estimate is never negative.
/// - **Date**: a date next to "as of" / "updated" fills the sheet's date as a guess (never the image's
///   file date); a date after today is ignored.
public enum BalanceScreenReader {
    /// The label an amount was found next to.
    public enum Label: String, CaseIterable, Hashable, Sendable {
        case availableBalance, currentBalance, presentBalance, balance, statementBalance
        case totalValue, accountValue, totalBalance, portfolioValue
        case principalBalance, unpaidPrincipalBalance, currentPrincipal, payoffAmount
        case zestimate, estimatedValue, homeValue
        /// Robinhood's Home: the big number under "Investing" — a chip, never filled.
        case investing
        /// A row of an account list: a title with a last-4 and an amount, no label.
        case accountRow

        /// As shown on a chip ("Available balance $4,512.20").
        public var text: String {
            switch self {
            case .availableBalance: return "Available balance"
            case .currentBalance: return "Current balance"
            case .presentBalance: return "Present balance"
            case .balance: return "Balance"
            case .statementBalance: return "Statement balance"
            case .totalValue: return "Total value"
            case .accountValue: return "Account value"
            case .totalBalance: return "Total balance"
            case .portfolioValue: return "Portfolio value"
            case .principalBalance: return "Principal balance"
            case .unpaidPrincipalBalance: return "Unpaid principal balance"
            case .currentPrincipal: return "Current principal"
            case .payoffAmount: return "Payoff amount"
            case .zestimate: return "Zestimate"
            case .estimatedValue: return "Estimated value"
            case .homeValue: return "Home value"
            case .investing: return "Investing"
            case .accountRow: return "Balance"
            }
        }
    }

    /// One amount found next to a label.
    public struct Candidate: Hashable, Sendable, Identifiable {
        /// Order on the screen (0 = topmost).
        public var id: Int
        public var label: Label
        /// As shown, signed: a minus, parentheses or `CR` → negative.
        public var amount: Decimal
        /// The account's title line above it, masked: a run of 5+ digits shows as "…" + its last 4
        /// (ACC-GR-12: never a full account number).
        public var accountTitle: String?
        /// "1234" from "…1234", "(...1234)", "x1234", "ending in 1234".
        public var lastFour: String?

        public init(id: Int, label: Label, amount: Decimal, accountTitle: String? = nil, lastFour: String? = nil) {
            self.id = id
            self.label = label
            self.amount = amount
            self.accountTitle = accountTitle
            self.lastFour = lastFour
        }
    }

    /// What a screenshot gave: its candidates (top to bottom) and the as-of date it shows, if any.
    public struct Reading: Hashable, Sendable {
        public var candidates: [Candidate]
        public var asOf: Date?

        public init(candidates: [Candidate], asOf: Date? = nil) {
            self.candidates = candidates
            self.asOf = asOf
        }
    }

    // MARK: - Which labels count for which account type

    /// The labels that may fill an account of `type`, best first (each inner list is one tier), and
    /// those that are only ever offered as a chip.
    public static func labels(for type: AccountType) -> (tiers: [[Label]], chipsOnly: [Label]) {
        switch type {
        case .checking, .savings, .cash, .other:
            return ([[.availableBalance], [.currentBalance, .presentBalance], [.balance]], [])
        case .creditCard:
            return ([[.currentBalance], [.statementBalance]], [])
        case .investment:
            return ([[.totalValue, .accountValue], [.totalBalance, .portfolioValue], [.balance]], [.investing])
        case .loan:
            return ([[.principalBalance, .unpaidPrincipalBalance, .currentPrincipal]], [.payoffAmount])
        case .property:
            return ([[.zestimate, .estimatedValue, .homeValue]], [])
        }
    }

    /// The number for the field of an account of `type` (its own terms: "Balance", "What you owe",
    /// "Value", "Estimated value"), nil when it can't be one (a negative value or estimate).
    public static func fieldValue(_ candidate: Candidate, type: AccountType) -> Decimal? {
        if (type == .investment || type == .property) && candidate.amount < 0 { return nil }
        return candidate.amount
    }

    /// The candidate may go into an account of `type` (its label is one of the type's, or a list row).
    public static func isEligible(_ candidate: Candidate, for type: AccountType) -> Bool {
        guard fieldValue(candidate, type: type) != nil else { return false }
        if candidate.label == .accountRow { return type != .property }
        let (tiers, chipsOnly) = labels(for: type)
        return tiers.contains { $0.contains(candidate.label) } || chipsOnly.contains(candidate.label)
    }

    // MARK: - One account

    public enum OneAccountResult: Hashable, Sendable {
        /// Exactly one best candidate: fill it (a guess the user checks).
        case fill(Candidate)
        /// Several (or only chip-only ones): offer them as chips, fill nothing.
        case chips([Candidate])
        /// "Couldn't find a balance on this screenshot."
        case nothing
    }

    /// One account (a one-account sheet, the new-account balance section; ACC-31): a unique last-4 /
    /// exact-name match fills; else — not on a list of several accounts — the best tier present fills
    /// only if it holds exactly one amount; otherwise every candidate for this type is a chip.
    public static func oneAccount(_ reading: Reading, account: Account) -> OneAccountResult {
        let type = account.type
        let eligible = distinct(reading.candidates.filter { isEligible($0, for: type) })
        guard !eligible.isEmpty else { return .nothing }
        if let matched = batch(reading, accounts: [account]).fills[account.id] { return .fill(matched) }
        // A list of several accounts (list rows, or more than one account's last-4): which one is
        // this? Chips only — the total of all accounts must never fill one of them.
        let isList = reading.candidates.contains { $0.label == .accountRow }
            || Set(reading.candidates.compactMap(\.lastFour)).count > 1
        if isList { return .chips(eligible) }
        for tier in labels(for: type).tiers {
            let inTier = eligible.filter { tier.contains($0.label) }
            guard !inTier.isEmpty else { continue }
            if Set(inTier.map(\.amount)).count == 1 { return .fill(inTier[0]) }
            break
        }
        return .chips(eligible)
    }

    /// The same as `oneAccount` for an account that doesn't exist yet (its name may be empty).
    public static func oneAccount(_ reading: Reading, type: AccountType, name: String = "") -> OneAccountResult {
        oneAccount(reading, account: Account(name: name, type: type))
    }

    // MARK: - Several accounts

    public struct BatchResult: Hashable, Sendable {
        /// Account id → the candidate that fills its row.
        public var fills: [UUID: Candidate]
        /// Everything else ("Also on the screenshot", each with "Choose account"; never pre-chosen).
        public var others: [Candidate]
    }

    /// Several accounts (the batch sheet; ACC-31): a candidate fills a row only when its row text has a
    /// last-4 that is in exactly one of `accounts`' names, or its title folds to exactly one account's
    /// name (IMP-9's rule) — and its label fits that account's type. Two candidates for one account:
    /// the better tier wins if it holds one amount; else neither fills.
    public static func batch(_ reading: Reading, accounts: [Account]) -> BatchResult {
        var byAccount: [UUID: [Candidate]] = [:]
        for candidate in reading.candidates {
            guard let account = match(candidate, accounts: accounts),
                  isEligible(candidate, for: account.type) else { continue }
            byAccount[account.id, default: []].append(candidate)
        }
        var fills: [UUID: Candidate] = [:]
        for account in accounts {
            guard let mine = byAccount[account.id].map(distinct), !mine.isEmpty else { continue }
            let tiers = labels(for: account.type).tiers + [[.accountRow]]
            for tier in tiers {
                let inTier = mine.filter { tier.contains($0.label) }
                guard !inTier.isEmpty else { continue }
                if Set(inTier.map(\.amount)).count == 1 { fills[account.id] = inTier[0] }
                break
            }
        }
        let used = Set(fills.values.map(\.id))
        let others = distinct(reading.candidates.filter { !used.contains($0.id) })
        return BatchResult(fills: fills, others: others)
    }

    static func match(_ candidate: Candidate, accounts: [Account]) -> Account? {
        if let four = candidate.lastFour {
            let hits = accounts.filter { $0.name.contains(four) }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { return nil }
        }
        if let title = candidate.accountTitle {
            let key = foldedWords(title).joined(separator: " ")
            guard !key.isEmpty else { return nil }
            let hits = accounts.filter { foldedWords($0.name).joined(separator: " ") == key }
            if hits.count == 1 { return hits[0] }
        }
        return nil
    }

    /// One per label and amount (a number shown twice is one candidate), first kept.
    static func distinct(_ candidates: [Candidate]) -> [Candidate] {
        var seen = Set<String>(), result: [Candidate] = []
        for c in candidates where seen.insert("\(c.label.rawValue)|\(c.amount)|\(c.lastFour ?? "")").inserted {
            result.append(c)
        }
        return result
    }

    /// "Filled 2 balances from the screenshot. Check before saving." (ACC-32)
    public static func bannerText(filled: Int, values: Bool) -> String {
        let noun = values ? (filled == 1 ? "value" : "values") : (filled == 1 ? "balance" : "balances")
        return "Filled \(filled) \(noun) from the screenshot. Check before saving."
    }

    public static let nothingFoundText = "Couldn't find a balance on this screenshot."

    // MARK: - Reading

    /// Reads `lines` (top to bottom; a row's pieces joined left to right, as `OCRService` gives them).
    public static func read(lines rawLines: [String], now: Date = Date(), calendar: Calendar) -> Reading {
        let lines = rawLines.map(Line.init)
        var found: [(line: Int, label: Label, amount: Decimal)] = []
        var usedAmounts = Set<String>()   // "line:token"

        // 1. Same row: each amount belongs to the label before it (else the first one after it).
        for (i, line) in lines.enumerated() where !line.phrases.isEmpty && !line.amounts.isEmpty {
            var owned = Set<Int>()
            for amount in line.amounts {
                let owner = line.phrases.last { $0.start < amount.token } ?? line.phrases.first { $0.start > amount.token }
                guard let owner, let phraseIndex = line.phrases.firstIndex(of: owner) else { continue }
                guard owned.insert(phraseIndex).inserted else { continue }
                usedAmounts.insert("\(i):\(amount.token)")
                if let label = owner.label { found.append((i, label, amount.value)) }
            }
        }
        // 2. A label row and an amount row next to it: the amounts under it, or — bank account lists
        //    ("$4,512.20" / "Available balance") — over it. One label and one amount, or column for
        //    column. When both neighbours are amount rows, the screen's own pattern decides: another
        //    label row two rows down means labels sit under their amounts.
        func amountOnly(_ j: Int) -> Bool {
            lines.indices.contains(j) && lines[j].phrases.isEmpty && lines[j].titleText == nil && !lines[j].amounts.isEmpty
        }
        func labelOnly(_ j: Int) -> Bool {
            lines.indices.contains(j) && !lines[j].phrases.isEmpty && lines[j].amounts.isEmpty
        }
        func fits(_ label: Int, _ amounts: Int) -> Bool {
            amountOnly(amounts) && lines[label].phrases.count == lines[amounts].amounts.count
                && lines[amounts].amounts.allSatisfy { !usedAmounts.contains("\(amounts):\($0.token)") }
        }
        for i in lines.indices where labelOnly(i) {
            let below = fits(i, i + 1), above = fits(i, i - 1)
            guard below || above else { continue }
            let j = below && above ? (labelOnly(i + 2) ? i - 1 : i + 1) : (below ? i + 1 : i - 1)
            for (phrase, amount) in zip(lines[i].phrases, lines[j].amounts) {
                usedAmounts.insert("\(j):\(amount.token)")
                if let label = phrase.label { found.append((j, label, amount.value)) }
            }
        }
        // 4. Account list rows: a title with a last-4 and an amount on its row, or alone on the row under it.
        for (i, line) in lines.enumerated() where line.lastFour != nil && line.phrases.isEmpty {
            if line.amounts.count == 1, !usedAmounts.contains("\(i):\(line.amounts[0].token)") {
                usedAmounts.insert("\(i):\(line.amounts[0].token)")
                found.append((i, .accountRow, line.amounts[0].value))
            } else if line.amounts.isEmpty, i + 1 < lines.count {
                let next = lines[i + 1]
                if next.phrases.isEmpty, next.titleText == nil, next.amounts.count == 1,
                   !usedAmounts.contains("\(i + 1):\(next.amounts[0].token)") {
                    // A label next to it claimed it already (step 2).
                    usedAmounts.insert("\(i + 1):\(next.amounts[0].token)")
                    found.append((i + 1, .accountRow, next.amounts[0].value))
                }
            }
        }

        found.sort { $0.line < $1.line }
        var candidates: [Candidate] = []
        for (n, item) in found.enumerated() {
            // The account: the nearest title line at or above the amount (at most 4 rows up).
            var title: String?, lastFour: String?
            for j in stride(from: item.line, through: max(0, item.line - 4), by: -1) {
                if let t = lines[j].titleText {
                    title = t
                    lastFour = lines[j].lastFour
                    break
                }
            }
            candidates.append(Candidate(id: n, label: item.label, amount: item.amount,
                                        accountTitle: title, lastFour: lastFour))
        }
        return Reading(candidates: candidates, asOf: asOfDate(rawLines, now: now, calendar: calendar))
    }

    // MARK: - Lines

    struct Phrase: Equatable {
        var start: Int   // token index
        var end: Int     // one past its last token
        var label: Label?   // nil = excluded ("Available credit"): owns its amount, never a candidate
    }

    struct Amount: Equatable {
        var token: Int
        var value: Decimal
    }

    struct Line {
        var tokens: [String]
        var words: [String]   // folded token text: lowercase letters and digits only
        var phrases: [Phrase] = []
        var amounts: [Amount] = []
        var lastFour: String?
        /// The line as an account title (masked), nil when it is a label / amount / date line.
        var titleText: String?

        init(_ raw: String) {
            tokens = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            words = tokens.map(BalanceScreenReader.fold)
            phrases = BalanceScreenReader.phrases(in: words)
            amounts = BalanceScreenReader.amounts(in: tokens)
            lastFour = BalanceScreenReader.lastFour(in: raw)
            // "401(k)" is a title too: a letter and at least 3 letters or digits.
            let letters = raw.filter(\.isLetter).count
            let alphanumerics = raw.filter { $0.isLetter || $0.isNumber }.count
            let isDateLine = words.contains("asof") || words.contains("updated")
                || (words.contains("as") && words.contains("of"))
            if phrases.isEmpty, letters >= 1, alphanumerics >= 3, !isDateLine, amounts.isEmpty || lastFour != nil {
                let amountTokens = Set(amounts.map(\.token))
                let text = tokens.enumerated().filter { !amountTokens.contains($0.offset) && $0.element != "$" }
                    .map(\.element).joined(separator: " ")
                titleText = BalanceScreenReader.mask(text)
            }
        }
    }

    /// Lowercase letters and digits of a token ("Today's" → "todays", "(...1234)" → "1234").
    static func fold(_ token: String) -> String {
        token.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func foldedWords(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { fold(String($0)) }.filter { !$0.isEmpty }
    }

    /// Balance labels (word sequences, folded).
    static let labelPhrases: [([String], Label)] = [
        (["available", "balance"], .availableBalance),
        (["current", "balance"], .currentBalance),
        (["present", "balance"], .presentBalance),
        (["balance"], .balance),
        (["statement", "balance"], .statementBalance),
        (["last", "statement", "balance"], .statementBalance),
        (["total", "value"], .totalValue),
        (["account", "value"], .accountValue),
        (["total", "account", "value"], .accountValue),
        (["total", "balance"], .totalBalance),
        (["portfolio", "value"], .portfolioValue),
        (["total", "portfolio", "value"], .portfolioValue),
        (["principal", "balance"], .principalBalance),
        (["unpaid", "principal", "balance"], .unpaidPrincipalBalance),
        (["current", "principal"], .currentPrincipal),
        (["current", "principal", "balance"], .currentPrincipal),
        (["payoff", "amount"], .payoffAmount),
        (["zestimate"], .zestimate),
        (["estimated", "value"], .estimatedValue),
        (["home", "value"], .homeValue),
        (["investing"], .investing),
    ]

    /// Never balances (§5.6): they own the amount next to them, so it is never a candidate.
    static let excludedPhrases: [[String]] = [
        ["available", "credit"], ["credit", "available"], ["credit", "limit"], ["credit", "line"],
        ["minimum", "payment"], ["minimum", "due"], ["payment", "due"], ["amount", "due"], ["past", "due"],
        ["buying", "power"], ["cash", "available"], ["available", "to", "trade"], ["available", "to", "withdraw"],
        ["available", "for", "withdrawal"], ["settled", "cash"],
        ["todays", "change"], ["days", "change"], ["todays", "gain"], ["days", "gain"], ["todays", "return"],
        ["total", "gain"], ["total", "return"], ["gain", "loss"], ["gainloss"],
        ["escrow"], ["escrow", "balance"], ["rewards"], ["rewards", "balance"], ["points"], ["cash", "back"],
        ["pending"], ["interest"], ["apr"], ["last", "payment"], ["next", "payment"], ["monthly", "payment"],
        ["payment", "amount"], ["holds"], ["dividends"], ["rent", "zestimate"],
    ]

    /// Longest match at each word; matches don't overlap.
    static func phrases(in words: [String]) -> [Phrase] {
        let all: [([String], Label?)] = labelPhrases.map { ($0.0, Optional($0.1)) } + excludedPhrases.map { ($0, nil) }
        var result: [Phrase] = []
        var i = 0
        while i < words.count {
            var best: ([String], Label?)?
            for candidate in all where candidate.0.count > (best?.0.count ?? 0) && i + candidate.0.count <= words.count {
                if Array(words[i..<(i + candidate.0.count)]) == candidate.0 { best = candidate }
            }
            if let best {
                // A one-word label ("balance") at most one word after an exclusion is part of it
                // ("Pending balance", "Available credit balance", "Escrow account balance"); a
                // two-column row "Available credit Current balance" keeps its two-word label.
                let afterExcluded = best.0.count == 1 && (result.last.map { $0.label == nil && i - $0.end <= 1 } ?? false)
                result.append(Phrase(start: i, end: i + best.0.count, label: afterExcluded ? nil : best.1))
                i += best.0.count
            } else {
                i += 1
            }
        }
        return result
    }

    /// Money amounts in a row's tokens: `$4,512.20`, `-$803.10`, `$-803.10`, `($1,203.10)`, `$803.10 CR`,
    /// `4,512.20`, `$612,300`, `$ 4,512.20`. Needs a `$` or exactly two decimals. Not: `+$12.00` (a
    /// change), `1.2%`, `€4.00`, `10/22`, `1234`.
    static func amounts(in tokens: [String]) -> [Amount] {
        var result: [Amount] = []
        var i = 0
        while i < tokens.count {
            var text = tokens[i]
            var consumed = 1
            // "$ 4,512.20" / "-$ 4,512.20": the sign or symbol alone, the number next.
            if ["$", "-$", "−$", "($"].contains(text), i + 1 < tokens.count {
                text += tokens[i + 1]
                consumed = 2
            }
            if let value = parseAmount(text) {
                var v = value
                let after = i + consumed
                if after < tokens.count, ["€", "£", "¥", "eur", "gbp", "jpy"].contains(tokens[after].lowercased()) {
                    i += consumed
                    continue
                }
                if after < tokens.count, fold(tokens[after]) == "cr", tokens[after].count <= 3 {
                    v = -abs(v)
                    consumed += 1
                }
                result.append(Amount(token: i, value: v))
            }
            i += consumed
        }
        return result
    }

    static func parseAmount(_ raw: String) -> Decimal? {
        var s = Substring(raw)
        // Trailing punctuation OCR keeps ("$4,512.20," / "$4,512.20.").
        while let last = s.last, last == "," || last == ";" || last == ":" { s.removeLast() }
        var negative = false
        if s.first == "(" && s.last == ")" && s.count > 2 {
            negative = true
            s = s.dropFirst().dropLast()
        }
        if let first = s.first, first == "+" { return nil }   // a change, not a balance
        if let first = s.first, first == "-" || first == "−" || first == "–" { negative = true; s = s.dropFirst() }
        var hasDollar = false
        if s.hasPrefix("US$") { s = s.dropFirst(3); hasDollar = true }
        if s.first == "$" { s = s.dropFirst(); hasDollar = true }
        if let first = s.first, first == "-" || first == "−" || first == "–" { negative = true; s = s.dropFirst() }
        guard let first = s.first, first.isASCII, first.isNumber else { return nil }
        // Only digits, grouping commas and one decimal point.
        guard s.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "," || $0 == "." }) else { return nil }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let integer = parts[0]
        if parts.count == 2 {
            guard parts[1].count == 2 else { return nil }
        } else if !hasDollar {
            return nil
        }
        let groups = integer.split(separator: ",", omittingEmptySubsequences: false)
        guard groups.allSatisfy({ !$0.isEmpty }) else { return nil }
        if groups.count > 1 {
            guard groups[0].count <= 3, groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        }
        let digits = groups.joined() + (parts.count == 2 ? "." + parts[1] : "")
        guard let value = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return negative ? -value : value
    }

    private static let lastFourPattern = try! NSRegularExpression(
        // On-device OCR reads "(...5678)" as "(.5678)" (measured on the A4 fixtures): one dot after "("
        // or after a space counts too.
        pattern: #"(?:(?:\.\s?){2,}|(?:(?<=\()|(?<=\s))\.|…|(?<![A-Za-z])[xX×*•·]+|\bending(?:\s+in)?\s*|#)\s?(\d{4})(?!\d)"#)

    /// A full (or partly masked) account number on a title row: "X12345678", "223344556".
    private static let accountNumberPattern = try! NSRegularExpression(
        pattern: #"(?<![\d/.:,$])\b[A-Za-z]?(\d{6,17})(?![\d/.,:])"#)

    static func lastFour(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        if let match = lastFourPattern.matches(in: text, range: range).last,
           let r = Range(match.range(at: 1), in: text) {
            return String(text[r])
        }
        if let match = accountNumberPattern.matches(in: text, range: range).last,
           let r = Range(match.range(at: 1), in: text) {
            return String(text[r].suffix(4))
        }
        return nil
    }

    /// A run of 5 or more digits (a full account number) shows as "…" + its last 4.
    static func mask(_ text: String) -> String {
        var result = "", run = ""
        func flush() {
            result += run.count >= 5 ? "…" + run.suffix(4) : run
            run = ""
        }
        for ch in text {
            if ch.isASCII && ch.isNumber { run.append(ch) } else { flush(); result.append(ch) }
        }
        flush()
        return result.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Date

    /// A date after "as of" / "updated" on the same row (or alone on the next row). Not after today.
    static func asOfDate(_ lines: [String], now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        for (i, line) in lines.enumerated() {
            let lower = line.lowercased()
            guard let r = lower.range(of: "as of") ?? lower.range(of: "updated") else { continue }
            let rest = String(lower[r.upperBound...])
            let tail = rest.trimmingCharacters(in: .whitespaces).isEmpty && i + 1 < lines.count ? lines[i + 1].lowercased() : rest
            if let date = date(in: tail, today: today, calendar: calendar) { return date }
        }
        return nil
    }

    static func date(in text: String, today: Date, calendar: Calendar) -> Date? {
        let tokens = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:()")) }.filter { !$0.isEmpty }
        let year = calendar.component(.year, from: today)
        func accept(_ d: Date?) -> Date? {
            guard let d else { return nil }
            return calendar.startOfDay(for: d) <= today ? d : nil
        }
        /// No year shown: this year, or last year when that would be after today.
        func yearless(month: Int, day: Int) -> Date? {
            if let d = TextParsing.date(year: year, month: month, day: day, calendar: calendar) {
                return calendar.startOfDay(for: d) <= today ? d : TextParsing.date(year: year - 1, month: month, day: day, calendar: calendar)
            }
            return nil
        }
        for (i, token) in tokens.enumerated() {
            if token == "today" { return calendar.date(bySettingHour: 12, minute: 0, second: 0, of: today) }
            if token.contains("/") {
                let parts = token.split(separator: "/", omittingEmptySubsequences: false)
                if parts.count == 3 { return accept(TextParsing.usSlashDay(token, calendar: calendar)) }
                if parts.count == 2, let m = Int(parts[0]), let d = Int(parts[1]) { return yearless(month: m, day: d) }
            }
            if let month = ReceiptParser.monthNames[String(token.uppercased().prefix(3))], token.allSatisfy(\.isLetter),
               (3...9).contains(token.count), i + 1 < tokens.count, let day = Int(tokens[i + 1]) {
                if i + 2 < tokens.count, tokens[i + 2].count == 4, let y = Int(tokens[i + 2]) {
                    return accept(TextParsing.date(year: y, month: month, day: day, calendar: calendar))
                }
                return yearless(month: month, day: day)
            }
        }
        return nil
    }
}
