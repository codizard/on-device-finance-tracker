import Foundation

/// Best-effort fields read from OCR'd receipt text. Every field is optional.
public struct ReceiptGuess: Hashable, Sendable {
    public var merchant: String?
    public var amount: Decimal?
    public var date: Date?
    /// 0...1. Merchant 0.25 + date 0.25 + amount 0.5 (labelled TOTAL) or 0.25 (largest-value fallback).
    public var confidence: Double

    public init(merchant: String? = nil, amount: Decimal? = nil, date: Date? = nil, confidence: Double = 0) {
        self.merchant = merchant
        self.amount = amount
        self.date = date
        self.confidence = confidence
    }
}

/// Pure receipt-text heuristics (no Vision here; the app passes recognized lines in reading order).
public enum ReceiptParser {
    public static func parse(lines rawLines: [String], calendar: Calendar, locale: Locale) -> ReceiptGuess {
        let lines = rawLines.map { MerchantSuggester.collapse($0) }.filter { !$0.isEmpty }
        var guess = ReceiptGuess()

        if let (amount, labelled) = findAmount(lines) {
            guess.amount = amount
            guess.confidence += labelled ? 0.5 : 0.25
        }
        if let m = findMerchant(lines) {
            guess.merchant = m
            guess.confidence += 0.25
        }
        if let d = findDate(lines, calendar: calendar, monthFirst: monthFirst(locale)) {
            guess.date = d
            guess.confidence += 0.25
        }
        return guess
    }

    // MARK: - Amount

    /// Keyword lines that are NOT the amount paid.
    static let excludedAmountWords = ["SUBTOTAL", "SUB TOTAL", "SUB-TOTAL", "TAX", "SAVINGS", "SAVED", "DISCOUNT",
                                      "CHANGE", "TIP", "GRATUITY", "ITEMS", "POINTS", "REWARD", "TENDER", "CASH BACK"]
    static let totalWords = ["GRAND TOTAL", "TOTAL DUE", "AMOUNT DUE", "BALANCE DUE", "AMT DUE", "TOTAL", "AMOUNT",
                             "BALANCE", "PURCHASE", "SALE"]

    /// Total-labelled lines win (largest of them, so "Total after tip" beats the pre-tip total);
    /// a label alone on a line takes the money on the next line (OCR often splits columns).
    /// Otherwise the largest money value that is not on an excluded line.
    static func findAmount(_ lines: [String]) -> (Decimal, Bool)? {
        var labelled: [Decimal] = []
        var all: [Decimal] = []
        for (i, line) in lines.enumerated() {
            let key = keywordForm(line)
            let excluded = excludedAmountWords.contains { containsWord(key, $0) }
            let values = moneyValues(in: line)
            if !excluded { all += values }
            guard !excluded, totalWords.contains(where: { containsWord(key, $0) }) else { continue }
            if let v = values.last {
                labelled.append(v)
            } else if i + 1 < lines.count {
                let next = lines[i + 1]
                let nextKey = keywordForm(next)
                if !excludedAmountWords.contains(where: { containsWord(nextKey, $0) }), let v = moneyValues(in: next).last {
                    labelled.append(v)
                }
            }
        }
        if let best = labelled.filter({ $0 > 0 }).max() { return (best, true) }
        if let best = all.filter({ $0 > 0 }).max() { return (best, false) }
        return nil
    }

    /// Uppercased with OCR digit/letter confusions folded to letters, for keyword matching ("T0TAL" -> "TOTAL").
    static func keywordForm(_ s: String) -> String {
        String(s.uppercased().map { ch -> Character in
            switch ch {
            case "0": return "O"
            case "1", "|": return "I"
            case "5": return "S"
            default: return ch
            }
        })
    }

    /// Whole-word containment (so "TOTAL" does not match inside "SUBTOTAL").
    static func containsWord(_ haystack: String, _ word: String) -> Bool {
        var searchStart = haystack.startIndex
        while let r = haystack.range(of: word, range: searchStart..<haystack.endIndex) {
            let beforeOK = r.lowerBound == haystack.startIndex || !haystack[haystack.index(before: r.lowerBound)].isLetter
            let afterOK = r.upperBound == haystack.endIndex || !haystack[r.upperBound].isLetter
            if beforeOK && afterOK { return true }
            searchStart = haystack.index(after: r.lowerBound)
        }
        return false
    }

    /// Money tokens with exactly two decimals: `24.82`, `$1,234.56`, `24,82`, `1.234,56`, `-3.00`, `2O.15` (OCR O→0).
    static func moneyValues(in line: String) -> [Decimal] {
        var results: [Decimal] = []
        let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == ":" || $0 == "=" || $0 == "*" })
        for tok in tokens {
            var t = String(tok)
            guard t.contains(where: \.isNumber) else { continue }
            // OCR fixes inside numeric tokens only.
            if t.count > 1, t.first == "S", t.dropFirst().first?.isNumber == true { t = "$" + t.dropFirst() }
            t = String(t.map { ch -> Character in
                switch ch {
                case "O", "o": return "0"
                case "l", "I", "|": return "1"
                default: return ch
                }
            })
            // Strip currency/trailing markers like "USD", "$", trailing "A"/"T"/"F" tax flags.
            t = t.trimmingCharacters(in: CharacterSet(charactersIn: "$€£USDuAaTtFfNnBbX#()"))
            if let v = parseMoney(t) { results.append(v) }
        }
        return results
    }

    static func parseMoney(_ s: String) -> Decimal? {
        var t = s
        var negative = false
        if t.hasPrefix("-") { negative = true; t.removeFirst() }
        if t.hasSuffix("-") { negative = true; t.removeLast() }
        guard t.count >= 4, t.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == ",") }) else { return nil }
        let chars = Array(t)
        let sep = chars[chars.count - 3]
        guard sep == "." || sep == ",", chars[chars.count - 2].isNumber, chars[chars.count - 1].isNumber else { return nil }
        let intPart = String(chars[..<(chars.count - 3)])
        let frac = String(chars[(chars.count - 2)...])
        let thousands: Character = sep == "." ? "," : "."
        guard !intPart.isEmpty, intPart.first!.isNumber else { return nil }
        // Thousands separators must sit in groups of three.
        let groups = intPart.split(separator: thousands, omittingEmptySubsequences: false)
        guard groups.allSatisfy({ $0.allSatisfy(\.isNumber) && !$0.isEmpty }) else { return nil }
        if groups.count > 1 { guard groups.dropFirst().allSatisfy({ $0.count == 3 }), groups[0].count <= 3 else { return nil } }
        guard let v = Decimal(string: groups.joined() + "." + frac, locale: TextParsing.posix) else { return nil }
        return negative ? -v : v
    }

    // MARK: - Merchant

    /// Lines equal to / starting with these are boilerplate.
    static let merchantNoisePrefixes = ["WELCOME", "RECEIPT", "THANK", "STORE", "TEL", "PHONE", "ORDER", "SERVER",
                                        "TABLE", "GUEST", "CASHIER", "REGISTER", "TRANS", "INVOICE", "DATE", "TIME"]
    /// Lines containing these anywhere are boilerplate.
    static let merchantNoiseAnywhere = ["WWW.", "HTTP", ".COM", "THANK YOU", "CUSTOMER COPY", "MERCHANT COPY"]
    static let streetWords = ["ST", "STREET", "AVE", "AVENUE", "RD", "ROAD", "BLVD", "DR", "DRIVE", "HWY", "LN", "LANE",
                              "WAY", "SUITE", "STE", "PKWY", "CT"]

    /// First plausible line among the top few: mostly letters, not an address/phone/date/amount/boilerplate.
    static func findMerchant(_ lines: [String]) -> String? {
        for raw in lines.prefix(6) {
            var line = raw
            let upper = line.uppercased()
            for prefix in ["WELCOME TO ", "THANK YOU FOR SHOPPING AT "] where upper.hasPrefix(prefix) {
                line = String(line.dropFirst(prefix.count))
            }
            // Drop trailing store numbers: "SAFEWAY #1234", "Shell 0042".
            var words = line.split(separator: " ").map(String.init)
            while let last = words.last, words.count > 1,
                  last.hasPrefix("#") || last.allSatisfy({ $0.isNumber || $0 == "#" || $0 == "-" }) {
                words.removeLast()
            }
            line = words.joined(separator: " ")
            let up = line.uppercased()
            let letters = line.filter(\.isLetter).count
            let digits = line.filter(\.isNumber).count
            guard letters >= 3, Double(letters) / Double(max(1, line.count)) >= 0.5, digits <= 2 else { continue }
            if merchantNoisePrefixes.contains(where: { up == $0 || up.hasPrefix($0 + " ") || up.hasPrefix($0 + ":") })
                || merchantNoiseAnywhere.contains(where: up.contains) {
                continue
            }
            let upWords = up.split(separator: " ").map(String.init)
            if raw.first?.isNumber == true, upWords.contains(where: streetWords.contains) { continue } // address
            if !moneyValues(in: raw).isEmpty { continue }
            return prettify(line)
        }
        return nil
    }

    /// ALL-CAPS OCR → Title Case; mixed case is left alone.
    static func prettify(_ s: String) -> String {
        var core = Substring(s)
        let keep: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "'" || $0 == ")" }
        while let f = core.first, !keep(f) { core.removeFirst() }
        while let l = core.last, !keep(l) { core.removeLast() }
        let trimmed = String(core).trimmingCharacters(in: .whitespaces)
        guard trimmed == trimmed.uppercased() else { return trimmed }
        return trimmed.split(separator: " ").map { word -> String in
            let w = word.lowercased()
            if w.count <= 3, ["cvs", "ups", "ikea", "bp", "kfc"].contains(w) { return w.uppercased() }
            return w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    // MARK: - Date

    static func monthFirst(_ locale: Locale) -> Bool {
        let region = locale.region?.identifier ?? ""
        return region.isEmpty || ["US", "PH", "CA", "FM", "MH", "PW"].contains(region)
    }

    static let monthNames: [String: Int] = [
        "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6, "JUL": 7, "AUG": 8, "SEP": 9, "SEPT": 9,
        "OCT": 10, "NOV": 11, "DEC": 12,
    ]

    /// First parseable date: yyyy-MM-dd, numeric d/m/y with `/`, `-` or `.` (order from locale, swapped
    /// when unambiguous), or textual months ("Oct 4, 2026", "04 OCT 2026").
    static func findDate(_ lines: [String], calendar: Calendar, monthFirst: Bool) -> Date? {
        for line in lines {
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            for (i, tok) in tokens.enumerated() {
                let t = tok.trimmingCharacters(in: CharacterSet(charactersIn: ",;()"))
                if let d = numericDate(t, calendar: calendar, monthFirst: monthFirst) { return d }
                if let d = textDate(Array(tokens[i...].prefix(3)), calendar: calendar) { return d }
            }
        }
        return nil
    }

    static func numericDate(_ t: String, calendar: Calendar, monthFirst: Bool) -> Date? {
        guard let sep = ["/", "-", "."].first(where: { t.contains($0) }) else { return nil }
        let parts = t.components(separatedBy: sep)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]) else { return nil }
        if parts[0].count == 4 { return TextParsing.date(year: a, month: b, day: c, calendar: calendar) }
        guard parts[2].count == 4 || parts[2].count == 2, parts[0].count <= 2, parts[1].count <= 2 else { return nil }
        let year = parts[2].count == 2 ? 2000 + c : c
        var (month, day) = monthFirst ? (a, b) : (b, a)
        if month > 12, day <= 12 { swap(&month, &day) }
        return TextParsing.date(year: year, month: month, day: day, calendar: calendar)
    }

    static func textDate(_ tokens: [String], calendar: Calendar) -> Date? {
        let clean = tokens.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",.")).uppercased() }
        guard clean.count == 3 else { return nil }
        func month(_ s: String) -> Int? {
            guard (3...9).contains(s.count), s.allSatisfy(\.isLetter) else { return nil }
            return monthNames[String(s.prefix(3))]
        }
        // "OCT 4 2026"
        if let m = month(clean[0]), let d = Int(clean[1]), clean[2].count == 4, let y = Int(clean[2]) {
            return TextParsing.date(year: y, month: m, day: d, calendar: calendar)
        }
        // "4 OCT 2026"
        if let d = Int(clean[0]), let m = month(clean[1]), clean[2].count == 4, let y = Int(clean[2]) {
            return TextParsing.date(year: y, month: m, day: d, calendar: calendar)
        }
        return nil
    }
}
