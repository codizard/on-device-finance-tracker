import Foundation

/// One transaction read from a bank alert (an SMS, a push notification's text, an email's text) or
/// from Shortcuts' Wallet "Transaction" automation (ALERT1). Everything here is a guess the user
/// confirms in To review; only `amount` is never guessed (it is read exactly from the text).
public struct BankAlert: Hashable, Sendable {
    public enum Confidence: Int, Comparable, Sendable {
        case low = 0, medium, high
        public static func < (a: Confidence, b: Confidence) -> Bool { a.rawValue < b.rawValue }
    }

    /// Exact, > 0 (from the text's digits, never via Double).
    public var amount: Decimal
    /// `.expense` or `.income` (never `.transfer`: a transfer needs both accounts; see `possibleTransfer`).
    public var type: TransactionType
    /// "Payment to your card", "transfer", "autopay": still added as `type`, flagged for the user.
    public var possibleTransfer: Bool
    /// Cleaned name ("Blue Bottle Coffee"); "" when the alert names none.
    public var merchant: String
    /// The card's / account's last 4 digits ("ending in 1234", "…1234", "x1234", "card 1234").
    public var lastFour: String?
    /// The explicit date in the text (noon that day), else the time the alert was received.
    public var date: Date
    public var dateFromText: Bool
    public var confidence: Confidence

    public init(amount: Decimal, type: TransactionType, possibleTransfer: Bool = false, merchant: String,
                lastFour: String? = nil, date: Date, dateFromText: Bool = false, confidence: Confidence) {
        self.amount = amount
        self.type = type
        self.possibleTransfer = possibleTransfer
        self.merchant = merchant
        self.lastFour = lastFour
        self.date = date
        self.dateFromText = dateFromText
        self.confidence = confidence
    }
}

/// Why a text adds nothing. Shown nowhere but the one-line result ("Not a transaction — nothing added").
public enum BankAlertRejection: String, Hashable, Sendable {
    case empty, tooLong
    /// OTP / verification / security codes.
    case verificationCode
    /// "Available balance is …", low-balance, balance-only alerts.
    case balance
    /// A declined / failed / suspicious-activity check: no money moved.
    case declined
    case statement
    /// Sign-in, new device, password alerts.
    case login
    /// "Payment due", "scheduled", reminders: nothing has happened yet.
    case reminder
    /// No money amount with a currency marker ($, USD) in the text: an amount is never guessed.
    case noAmount
    /// An amount but no sign of a transaction (no "purchase", "at …", "deposit", …).
    case unclear
}

public enum BankAlertParseResult: Hashable, Sendable {
    case transaction(BankAlert)
    case notATransaction(BankAlertRejection)

    public var alert: BankAlert? {
        if case .transaction(let a) = self { return a }
        return nil
    }
}

/// Pure, on-device parser for bank alert text (ALERT1). No network, no state; Linux-tested
/// (`BankAlertParserTests`). The rules, in order:
/// 1. Non-transaction alerts are refused first (codes, declines, statements, sign-ins, reminders).
/// 2. Amounts need a currency marker (`$12.50`, `USD 12.00`, `12.00 USD`, `($USD) 12.00`); an amount
///    right after a balance / limit / threshold word is not the transaction's. No amount → nothing.
/// 3. Direction from words (deposit/credit/refund/received → income; else expense), transfer words flag.
/// 4. Merchant after "at / with / to / from" (Venmo's "You paid X" / "X paid you" too), trailing
///    "on <date>", "ending in …", punctuation stripped; ALL CAPS becomes Title Case.
public enum BankAlertParser {
    public static let maxLength = 2000

    public static func parse(_ raw: String, receivedAt: Date, calendar: Calendar) -> BankAlertParseResult {
        let text = collapse(raw)
        guard !text.isEmpty else { return .notATransaction(.empty) }
        guard text.count <= maxLength else { return .notATransaction(.tooLong) }
        let lower = text.lowercased()

        let amounts = moneyMatches(in: text)
        if let rejection = rejection(lower, hasAmount: !amounts.isEmpty) { return .notATransaction(rejection) }

        let usable = amounts.filter { !isBalanceAmount(text, before: $0.range.lowerBound) }
        guard let money = usable.first else {
            return .notATransaction(amounts.isEmpty ? .noAmount : .balance)
        }

        let income = firstIndex(of: incomeWords, in: lower)
        let expense = firstIndex(of: expenseWords, in: lower)
        let type: TransactionType
        switch (income, expense) {
        case let (i?, e?): type = i < e ? .income : .expense
        case (_?, nil): type = .income
        default: type = .expense
        }
        // "Your payment of $300.00 posted / was received": a card payment (money between own accounts).
        let cardPayment = lower.contains("payment") && (lower.contains("posted") || lower.contains("received")
            || lower.contains("thank you")) && !lower.contains("you made a payment") && !lower.contains("payment sent")
        let transfer = firstIndex(of: transferWords, in: lower) != nil || cardPayment

        let merchant = merchant(in: text, lower: lower, type: type, amountEnd: money.range.upperBound)
        let lastFour = lastFour(in: text)
        let explicit = explicitDate(in: text, receivedAt: receivedAt, calendar: calendar)

        let signals = (income != nil || expense != nil || transfer ? 1 : 0) + (merchant.isEmpty ? 0 : 1)
        guard signals > 0 else { return .notATransaction(.unclear) }
        let confidence: BankAlert.Confidence = signals == 2 ? .high : .medium

        return .transaction(BankAlert(amount: money.value, type: type, possibleTransfer: transfer, merchant: merchant,
                                      lastFour: lastFour, date: explicit ?? receivedAt, dateFromText: explicit != nil,
                                      confidence: confidence))
    }

    /// Shortcuts' Wallet "Transaction" automation: Merchant, Amount (text such as "$12.50" or a plain
    /// number), Card or Pass, Name. A Wallet transaction is a purchase (a negative amount: a refund).
    public static func wallet(merchant rawMerchant: String, amount rawAmount: String, card: String?,
                              receivedAt: Date) -> BankAlertParseResult {
        let amountText = collapse(rawAmount)
        guard !amountText.isEmpty else { return .notATransaction(.noAmount) }
        var negative = false
        let value: Decimal?
        if let m = moneyMatches(in: amountText).first {
            value = m.value
            negative = amountText.hasPrefix("-") || amountText.hasPrefix("(")
        } else if let plain = plainNumber(amountText) {
            value = abs(plain)
            negative = plain < 0
        } else {
            value = nil
        }
        guard let amount = value, amount > 0 else { return .notATransaction(.noAmount) }
        let name = clean(collapse(rawMerchant))
        return .transaction(BankAlert(amount: amount, type: negative ? .income : .expense, merchant: name,
                                      lastFour: card.flatMap(lastFour(in:)), date: receivedAt,
                                      confidence: name.isEmpty ? .medium : .high))
    }

    /// Duplicate-delivery key: normalized text (case, spacing, apostrophes folded) + amount + day,
    /// hashed (FNV-1a 64, hex). Only this hash is ever kept — never the text.
    public static func fingerprint(text: String, alert: BankAlert, calendar: Calendar) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: alert.date)
        let key = MerchantSuggester.normalize(text) + "|" + DuplicateFinder.rounded(alert.amount).description
            + "|\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)"
        return fnv1a(key)
    }

    /// Wallet key: merchant + amount + card + the minute it was received (one tap = one automation run).
    public static func walletFingerprint(merchant: String, card: String?, alert: BankAlert, receivedAt: Date) -> String {
        let minute = Int(receivedAt.timeIntervalSince1970 / 60)
        return fnv1a("wallet|" + MerchantSuggester.normalize(merchant) + "|" + MerchantSuggester.normalize(card ?? "")
                     + "|" + DuplicateFinder.rounded(alert.amount).description + "|\(minute)")
    }

    /// The match key for card names, senders and account names (case, spacing, apostrophes, accents folded).
    public static func key(_ s: String) -> String { MerchantSuggester.normalize(s) }

    // MARK: - Rules

    private static let codeWords = ["verification code", "security code", "one-time", "one time code", "one time pass",
                                    "passcode", "otp", "do not share", "don't share", "never share", "auth code",
                                    "authentication code", "login code", "sign-in code", "confirmation code"]
    private static let declineWords = ["declined", "was not approved", "not authorized", "denied", "unsuccessful",
                                       "could not be processed", "couldn't be processed", "was blocked", "suspicious",
                                       "did you attempt", "insufficient funds", "failed"]
    private static let statementWords = ["statement is ready", "statement is available", "new statement",
                                         "e-statement", "estatement", "statement has been"]
    private static let loginWords = ["signed in", "sign-in", "sign in", "logged in", "log in", "login", "new device",
                                     "password", "profile was updated", "contact information"]
    private static let reminderWords = ["is due", "due on", "due date", "minimum payment", "scheduled for",
                                        "is scheduled", "upcoming", "reminder", "will be debited", "will be charged"]

    /// Sign-in words also sit in purchase alerts' footers ("Log in to view details"): they refuse only
    /// an alert without an amount.
    private static func rejection(_ lower: String, hasAmount: Bool) -> BankAlertRejection? {
        if contains(codeWords, in: lower) { return .verificationCode }
        if contains(declineWords, in: lower) { return .declined }
        if contains(statementWords, in: lower) { return .statement }
        if contains(reminderWords, in: lower) { return .reminder }
        if !hasAmount && contains(loginWords, in: lower) { return .login }
        if contains(["low balance", "balance is below", "balance fell below", "balance alert", "balance is low"], in: lower) {
            return .balance
        }
        return nil
    }

    /// Words just before an amount that make it a balance / limit, not the transaction (40 chars).
    private static let balanceWords = ["balance", "available", "limit", "threshold", "alert amount", "exceeds",
                                       "over", "above", "below", "more than", "greater than"]

    private static func isBalanceAmount(_ text: String, before index: String.Index) -> Bool {
        let start = text.index(index, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        let window = text[start..<index].lowercased()
        // Only the clause the amount is in (". Available balance $…" is another clause than "Purchase of").
        let clause = window.split(omittingEmptySubsequences: false,
                                  whereSeparator: { $0 == "." || $0 == ";" || $0 == "!" || $0 == "\n" }).last.map(String.init) ?? ""
        return firstIndex(of: balanceWords, in: clause) != nil
    }

    private static let incomeWords = ["direct deposit", "deposit", "credited", "a credit of", "credit of", "credit for",
                                      "refund", "received", "paid you", "sent you", "you got", "cash back", "cashback",
                                      "daily cash", "reversal", "returned to"]
    private static let expenseWords = ["purchase", "charge", "charged", "debit", "withdrawal", "withdrawn",
                                       "transaction", "spent", "you paid", "you sent", "payment sent", "made a payment",
                                       "used for", "used at", "you made", "atm", "bill pay", "was used"]
    private static let transferWords = ["transfer", "payment to your card", "payment to your credit card",
                                        "payment received", "payment was received", "payment has been received",
                                        "thank you for your payment", "received your payment", "card payment",
                                        "autopay", "payment posted", "payment to your account"]

    // MARK: - Amounts

    struct Money { var value: Decimal; var range: Range<String.Index> }

    private static let moneyRegex = try! NSRegularExpression(
        pattern: #"(?:\(\$?USD\)\s?|USD\s?\$?|US\$\s?|\$\s?)([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(\.[0-9]{1,2})?(?![0-9])|(?<![0-9.,])([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(\.[0-9]{2})\s?USD\b"#,
        options: [.caseInsensitive])

    static func moneyMatches(in text: String) -> [Money] {
        let ns = NSRange(text.startIndex..., in: text)
        return moneyRegex.matches(in: text, range: ns).compactMap { m in
            let groups: (Int, Int) = m.range(at: 1).location != NSNotFound ? (1, 2) : (3, 4)
            guard let whole = Range(m.range(at: groups.0), in: text), let full = Range(m.range, in: text) else { return nil }
            var digits = String(text[whole]).replacingOccurrences(of: ",", with: "")
            if let cents = Range(m.range(at: groups.1), in: text) { digits += String(text[cents]) }
            guard let value = TextParsing.decimal(digits), value > 0 else { return nil }
            return Money(value: value, range: full)
        }
    }

    private static func plainNumber(_ s: String) -> Decimal? {
        TextParsing.decimal(s.replacingOccurrences(of: " ", with: ""))
    }

    // MARK: - Merchant

    /// Words that are never a merchant (the account / card / payment service itself).
    private static let notMerchant = ["your", "you", "card", "account", "acct", "checking", "savings", "zelle", "venmo",
                                      "apple pay", "apple cash", "apple card", "debit card", "credit card", "the", "a", "an", "us"]
    private static let stops = [" on ", " using ", " with your", " with card", " with zelle", " with venmo", " ending",
                                " was ", " were ", " has ", " have ", " is ", " for ", " via ", " exceeds", " from your",
                                " to your", " at your", " at ", " posted", " today", " reply", " if ", " call ",
                                " card ", " acct", " account", " has been", " authorized", " approved", " pending",
                                " - ", " — ", " | ", " in the amount", " of $", " of usd", " (", " ref", " transaction"]

    private static func merchant(in text: String, lower: String, type: TransactionType, amountEnd: String.Index) -> String {
        // Venmo / Zelle: "You paid Jane Doe $25.00", "Jane Doe paid you $25.00", "Jane Doe sent you $50.00".
        if let name = capture(#"\b(?i:you paid) ([A-Za-z][^$\n]{0,40}?)\s*\$"#, in: text) { return clean(name) }
        if let name = capture(#"(?:^|[:.]\s*)([A-Z][A-Za-z.'&\- ]{1,40}?) (?:paid|sent) you\b"#, in: text) { return clean(name) }

        let preps = type == .income ? [" from ", " by ", " at ", " to "] : [" at ", " with ", " to ", " from ", " @ "]
        // After the amount first (the merchant follows it in most alerts), then anywhere; the earliest
        // preposition that leads to a name wins.
        for searchStart in [amountEnd, text.startIndex] {
            var hits: [Range<String.Index>] = []
            for prep in preps {
                var cursor = searchStart
                while let r = text.range(of: prep, options: .caseInsensitive, range: cursor..<text.endIndex) {
                    hits.append(r)
                    cursor = r.upperBound
                }
            }
            for r in hits.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                let cleaned = clean(cut(String(text[r.upperBound...])))
                if isMerchant(cleaned) { return cleaned }
            }
        }
        return ""
    }

    private static func cut(_ rest: String) -> String {
        var end = rest.endIndex
        for stop in stops {
            if let r = rest.range(of: stop, options: .caseInsensitive), r.lowerBound < end, r.lowerBound > rest.startIndex {
                end = r.lowerBound
            }
        }
        var result = String(rest[..<end])
        // Sentence end: ". " or a final "." / "," / "!" / ";" / newline (not "AMAZON.COM").
        for sep in [". ", ", ", "! ", "; ", "\n"] {
            if let r = result.range(of: sep) { result = String(result[..<r.lowerBound]) }
        }
        return result
    }

    private static func isMerchant(_ name: String) -> Bool {
        let n = name.lowercased()
        guard n.count >= 2, n.count <= 50, n.contains(where: \.isLetter) else { return false }
        // A time ("8:12 AM") or a date ("11/07") is not a name.
        if n.range(of: #"^\d{1,2}[:/]\d{2}"#, options: .regularExpression) != nil { return false }
        if notMerchant.contains(n) { return false }
        let first = n.split(separator: " ").first.map(String.init) ?? n
        if ["your", "you", "card", "account", "acct", "the"].contains(first) && !n.hasPrefix("the ") { return false }
        if n.hasPrefix("your ") || n.hasPrefix("card ") || n.hasPrefix("account ") { return false }
        if moneyRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil { return false }
        return true
    }

    /// Trims punctuation and store numbers, Title-cases ALL CAPS ("WHOLE FOODS #123." → "Whole Foods").
    static func clean(_ raw: String) -> String {
        let edge = CharacterSet(charactersIn: " .,;:!?-*\"'()[]")
        var s = collapse(raw).trimmingCharacters(in: edge)
        s = s.replacingOccurrences(of: #"\s+on\s+\S+.*$"#, with: "", options: .regularExpression) // "on 11/07"
        s = s.replacingOccurrences(of: #"\s*#\s?\d+$"#, with: "", options: .regularExpression)     // "#1234"
        s = s.replacingOccurrences(of: #"\s+\d{3,}$"#, with: "", options: .regularExpression)      // "STORE 0042"
        s = s.trimmingCharacters(in: edge)
        let letters = s.filter(\.isLetter)
        if !letters.isEmpty, letters == letters.uppercased(), letters.count > 3 {
            s = s.split(separator: " ").map { word -> String in
                let w = String(word)
                // Keep short all-caps tokens (ATM, CVS, USA) and domain names' dots as written, lowercased.
                if w.count <= 2 || acronyms.contains(w) { return w }
                return w.prefix(1).uppercased() + w.dropFirst().lowercased()
            }.joined(separator: " ")
        }
        return s
    }

    private static let acronyms: Set<String> = ["ATM", "CVS", "KFC", "USA", "AMC", "UPS", "DMV", "IKEA", "BJ'S", "H&M", "AT&T"]

    // MARK: - Last 4

    private static let lastFourRegex = try! NSRegularExpression(
        pattern: #"(?:ending(?: in| with)?:?\s*|\.\.\.|…|[xX*•]{1,12}\s?|(?:card|acct|account)\s(?:no\.?\s|number\s|#\s?)?)([0-9]{4,5})(?![0-9])"#,
        options: [.caseInsensitive])

    static func lastFour(in text: String) -> String? {
        guard let m = lastFourRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r].suffix(4))
    }

    // MARK: - Dates

    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6, "jul": 7, "aug": 8,
                                 "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12]

    static func explicitDate(in text: String, receivedAt: Date, calendar: Calendar) -> Date? {
        let now = calendar.dateComponents([.year], from: receivedAt)
        var found: Date?
        if let m = captures(#"\b(\d{4})-(\d{1,2})-(\d{1,2})\b"#, in: text), m.count == 3,
           let y = Int(m[0]), let mo = Int(m[1]), let d = Int(m[2]) {
            found = TextParsing.date(year: y, month: mo, day: d, calendar: calendar)
        } else if let m = captures(#"(?<![\d$.,/])(\d{1,2})/(\d{1,2})(?:/(\d{2}|\d{4}))?(?![\d/])"#, in: text), m.count >= 2,
                  let mo = Int(m[0]), let d = Int(m[1]) {
            var y = now.year ?? 2000
            if m.count == 3, let yy = Int(m[2]) { y = m[2].count == 2 ? 2000 + yy : yy }
            found = TextParsing.date(year: y, month: mo, day: d, calendar: calendar)
            if m.count == 2, let f = found, f > receivedAt.addingTimeInterval(86_400) {
                found = TextParsing.date(year: y - 1, month: mo, day: d, calendar: calendar)
            }
        } else if let m = captures(#"\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Sept|Oct|Nov|Dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?\b"#,
                                   in: text, options: [.caseInsensitive]), m.count >= 2,
                  let mo = months[m[0].lowercased()], let d = Int(m[1]) {
            var y = now.year ?? 2000
            if m.count == 3, let yy = Int(m[2]) { y = yy }
            found = TextParsing.date(year: y, month: mo, day: d, calendar: calendar)
            if m.count == 2, let f = found, f > receivedAt.addingTimeInterval(86_400) {
                found = TextParsing.date(year: y - 1, month: mo, day: d, calendar: calendar)
            }
        }
        // A future date (beyond a day of time-zone slack) or one over a year old is not this alert's.
        guard let date = found, date <= receivedAt.addingTimeInterval(86_400),
              date >= receivedAt.addingTimeInterval(-366 * 86_400) else { return nil }
        return date
    }

    // MARK: - Helpers

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\u{00A0}" })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func contains(_ words: [String], in lower: String) -> Bool {
        firstIndex(of: words, in: lower) != nil
    }

    /// Earliest whole-word occurrence of any of `words`.
    private static func firstIndex(of words: [String], in lower: String) -> String.Index? {
        var best: String.Index?
        for w in words {
            var cursor = lower.startIndex
            while let r = lower.range(of: w, range: cursor..<lower.endIndex) {
                cursor = r.upperBound
                let beforeOK = r.lowerBound == lower.startIndex || !lower[lower.index(before: r.lowerBound)].isLetter
                let afterOK = r.upperBound == lower.endIndex || !lower[r.upperBound].isLetter
                    || w.hasSuffix(" ")
                // "charge" also matches "charged"; "deposit" matches "deposited".
                let stemOK = afterOK || ["charge", "deposit", "debit", "refund", "purchase", "transfer", "withdrawal"]
                    .contains(where: { w == $0 })
                if beforeOK && stemOK {
                    if best.map({ r.lowerBound < $0 }) ?? true { best = r.lowerBound }
                    break
                }
            }
        }
        return best
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        captures(pattern, in: text)?.first
    }

    private static func captures(_ pattern: String, in text: String,
                                 options: NSRegularExpression.Options = []) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        var out: [String] = []
        for i in 1..<m.numberOfRanges {
            if let r = Range(m.range(at: i), in: text) { out.append(String(text[r])) }
        }
        return out
    }

    private static func fnv1a(_ s: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in s.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }
}

extension DuplicateFinder {
    /// ALERT1: a saved transaction that looks like the alert's — same type, same amount, within
    /// ±2 days, similar merchant (equal, one contains the other, or the same first word; an alert
    /// without a merchant matches on amount and date alone). Only informs ("Looks like one you
    /// already have"); the alert still goes to review.
    public static func alertMatches(amount: Decimal, merchant: String, date: Date, type: TransactionType,
                                    in transactions: [Transaction], calendar: Calendar) -> [Transaction] {
        guard type != .transfer, amount > 0 else { return [] }
        let key = MerchantSuggester.normalize(merchant)
        let target = rounded(amount)
        let day = calendar.startOfDay(for: date)
        return transactions.filter { t in
            guard t.type == type, rounded(t.amount) == target else { return false }
            let days = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: t.date)).day ?? 99
            guard abs(days) <= 2 else { return false }
            return similar(key, MerchantSuggester.normalize(t.merchant))
        }
    }

    static func similar(_ a: String, _ b: String) -> Bool {
        if a.isEmpty || b.isEmpty { return true }
        if a == b || a.contains(b) || b.contains(a) { return true }
        let fa = a.split(separator: " ").first.map(String.init) ?? a
        let fb = b.split(separator: " ").first.map(String.init) ?? b
        return fa.count >= 3 && fa == fb
    }
}
