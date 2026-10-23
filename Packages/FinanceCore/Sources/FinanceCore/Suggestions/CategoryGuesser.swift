import Foundation

/// Guesses an EXPENSE category for a merchant the user has no history with, from on-device keyword
/// rules. Use `CategorySuggester` (history first, expenses only) rather than calling this directly.
///
/// Rules target the default category names (`DefaultDataSeeder`); a rule whose category the user has
/// renamed, archived or deleted simply doesn't match. Scoring:
/// - a keyword phrase in the merchant name scores 3 per word ("uber eats" = 6 beats "uber" = 3);
/// - a keyword in the receipt text scores 1 per word;
/// - `textOnly` words ("table", "server", "water") count in receipt text only: as part of a
///   merchant name they mislead ("Sur La Table", "Water Bar", "Power Yoga");
/// - at least `minimumScore` is needed; the best score wins, ties keep rule order. Rules are ordered
///   specific → general (Gas before Groceries: "Costco Gas"; Healthcare before Travel: "Delta Dental").
/// Pure and deterministic: no network, no learning state.
public enum CategoryGuesser {
    public struct Guess: Hashable, Sendable {
        public var categoryId: UUID
        /// The category name the rule matched (for "Suggested: Groceries").
        public var categoryName: String
        public var score: Int
    }

    struct Rule {
        let category: String
        let keywords: [String]
        var textOnly: [String] = []
    }

    static let rules: [Rule] = [
        Rule(category: "Utilities", keywords: [
            "electric", "electricity", "gas company", "natural gas", "gas & electric", "power company",
            "light & power", "water utility", "water district", "sewer", "comcast", "xfinity", "verizon",
            "at&t", "t-mobile", "internet", "pg&e", "con edison", "duke energy", "puget sound energy",
            "southwest gas", "washington gas", "socalgas",
        ], textOnly: ["kwh", "therms", "meter"]),
        Rule(category: "Gas", keywords: [
            "gas", "fuel", "gas station", "shell", "chevron", "exxon", "mobil", "arco", "valero", "texaco",
            "sunoco", "marathon petroleum", "phillips 66", "conoco", "76 gas",
        ], textOnly: ["unleaded", "gallons", "diesel", "pump"]),
        Rule(category: "Coffee", keywords: [
            "coffee", "cafe", "café", "espresso", "starbucks", "dunkin", "peet's", "peets", "blue bottle",
            "tim hortons", "philz", "coffee shop",
        ], textOnly: ["latte", "cappuccino", "americano", "macchiato"]),
        Rule(category: "Restaurants", keywords: [
            "restaurant", "grill", "bistro", "diner", "pizza", "pizzeria", "burger", "taco", "taqueria",
            "sushi", "ramen", "pho", "bbq", "steakhouse", "chipotle", "mcdonald's", "mcdonalds", "subway",
            "wendy's", "panera", "doordash", "uber eats", "grubhub",
        ], textOnly: ["gratuity", "server", "table", "guests", "entree"]),
        Rule(category: "Healthcare", keywords: [
            "pharmacy", "cvs", "walgreens", "rite aid", "clinic", "medical", "dental", "dentist", "doctor",
            "hospital", "optometry", "healthcare", "health clinic", "urgent care",
        ], textOnly: ["rx", "copay", "prescription"]),
        Rule(category: "Groceries", keywords: [
            "grocery", "groceries", "market", "supermarket", "trader joe's", "trader joes", "whole foods",
            "safeway", "kroger", "aldi", "publix", "wegmans", "sprouts", "qfc", "fred meyer", "h-e-b",
            "heb", "costco", "food lion", "giant food",
        ], textOnly: ["produce", "bananas"]),
        Rule(category: "Parking", keywords: ["parking", "garage", "parkmobile", "spothero"]),
        Rule(category: "Car Maintenance", keywords: [
            "auto repair", "jiffy lube", "oil change", "tire", "tires", "car wash", "autozone", "midas",
        ]),
        Rule(category: "Subscriptions", keywords: [
            "netflix", "spotify", "hulu", "disney plus", "disneyplus", "icloud", "apple.com/bill",
            "youtube premium", "audible", "patreon", "subscription",
        ]),
        Rule(category: "Entertainment", keywords: [
            "cinema", "theater", "theatre", "movies", "amc", "regal cinemas", "ticketmaster", "concert",
            "museum", "bowling", "steam",
        ], textOnly: ["tickets", "admission"]),
        Rule(category: "Travel", keywords: [
            "airline", "airlines", "airways", "air lines", "delta air lines", "united airlines", "alaska air",
            "southwest airlines", "hotel", "marriott", "hilton", "hyatt", "airbnb", "expedia", "booking.com",
        ]),
        Rule(category: "Transportation", keywords: [
            "uber", "lyft", "transit", "metro", "amtrak", "toll road", "tolls", "e-zpass", "fastrak", "taxi",
        ]),
        Rule(category: "Shopping", keywords: [
            "amazon", "target", "walmart", "best buy", "ikea", "home depot", "lowe's", "macy's",
            "nordstrom", "store", "shop", "outlet",
        ]),
    ]

    /// One merchant word, or two receipt-text words. A single word somewhere on a receipt
    /// ("SPARKLING WATER") is not enough to call a store a utility.
    static let minimumScore = 2

    /// The rules with every keyword tokenized once (keystroke-time callers).
    private static let tokenizedRules: [(category: String, keywords: [[String]], textOnly: [[String]])] =
        rules.map { ($0.category, $0.keywords.map(tokens), $0.textOnly.map(tokens)) }

    /// The category names the rules target (all exist in the default seed; an app test checks it).
    public static var ruleCategoryNames: [String] { rules.map(\.category) }

    /// - Parameters:
    ///   - merchant: the merchant name (typed or read from the receipt).
    ///   - text: optional receipt text (OCR lines), weaker evidence.
    ///   - categories: the user's categories; archived ones are ignored.
    public static func guess(merchant: String, text: [String] = [], categories: [Category]) -> Guess? {
        let merchantWords = tokens(merchant)
        // Numbers on a receipt are prices and codes ("TOTAL 12.76"), never evidence.
        let textWords = tokens(text.joined(separator: "\n")).filter { !$0.allSatisfy(\.isNumber) }
        guard !merchantWords.isEmpty || !textWords.isEmpty else { return nil }

        let active = categories.filter { !$0.isArchived }
        var best: Guess?
        for rule in tokenizedRules {
            guard let category = active.first(where: { $0.name.caseInsensitiveCompare(rule.category) == .orderedSame })
            else { continue }
            var score = 0
            for phrase in rule.keywords {
                if contains(merchantWords, phrase) { score += 3 * phrase.count }
                if contains(textWords, phrase) { score += phrase.count }
            }
            for phrase in rule.textOnly where contains(textWords, phrase) {
                score += phrase.count
            }
            if score >= minimumScore, score > (best?.score ?? 0) {
                best = Guess(categoryId: category.id, categoryName: category.name, score: score)
            }
        }
        return best
    }

    /// Lower-cased words of letters, digits and the joiners ' & - (so "trader joe's", "at&t" and
    /// "h-e-b" stay one word). Keywords go through the same function, so "booking.com" matches
    /// "BOOKING.COM" and "Netflix.com" contains "netflix".
    static func tokens(_ s: String) -> [String] {
        let joiners: Set<Character> = ["'", "’", "&", "-"]
        var words: [String] = []
        var current = ""
        for ch in s.lowercased() {
            if ch.isLetter || ch.isNumber || joiners.contains(ch) {
                current.append(ch == "’" ? "'" : ch)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty { words.append(current) }
        return words.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'&-")) }.filter { !$0.isEmpty }
    }

    /// True if `phrase` occurs as consecutive words in `words`.
    static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        for start in 0...(words.count - phrase.count) where Array(words[start..<start + phrase.count]) == phrase {
            return true
        }
        return false
    }
}

/// The one place that decides a merchant's category suggestion, for the entry form (typed merchant)
/// and the receipt flow alike:
/// 1. that merchant's last category in history of the SAME type (an "Amazon" paycheck doesn't take the
///    Shopping category of Amazon purchases), active categories only;
/// 2. else, for EXPENSES, a `CategoryGuesser` keyword guess ("Amazon" pay is not Shopping);
///    for INCOME, `incomeDefault` (most income is pay), also when no merchant is typed yet — but
///    only for new entries (`allowsIncomeDefault`), and not for a payer the user has only paid
///    (a "Target" income is a refund, not Salary).
public enum CategorySuggester {
    public struct Suggestion: Hashable, Sendable {
        public var categoryId: UUID
        /// true = keyword guess (show it as a guess); false = the merchant's own history.
        public var isGuess: Bool
    }

    /// - Parameter allowsIncomeDefault: false when editing a saved transaction: fixing a typo in the
    ///   payer must not turn an uncategorized income into Salary (its history still applies).
    public static func suggest(merchant: String, text: [String] = [], type: TransactionType,
                               history: [Transaction], categories: [Category],
                               allowsIncomeDefault: Bool = true) -> Suggestion? {
        guard type != .transfer else { return nil }
        let active = Set(categories.filter { !$0.isArchived }.map(\.id))
        let name = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let sameType = history.filter { $0.type == type }
        if !name.isEmpty, let id = MerchantSuggester.lastChoice(for: name, transactions: sameType)?.categoryId,
           active.contains(id) {
            return Suggestion(categoryId: id, isGuess: false)
        }
        if type == .income {
            let onlyPaidThem = !name.isEmpty
                && MerchantSuggester.lastChoice(for: name, transactions: history.filter { $0.type == .expense }) != nil
            guard allowsIncomeDefault, !onlyPaidThem else { return nil }
            return incomeDefault(history: history, categories: categories).map { Suggestion(categoryId: $0, isGuess: true) }
        }
        guard let guess = CategoryGuesser.guess(merchant: name, text: text, categories: categories)
        else { return nil }
        return Suggestion(categoryId: guess.categoryId, isGuess: true)
    }

    /// The category a new income starts with when its payer has no income history: the active
    /// category the user files income under most often (ties: the most recent), else the seeded
    /// Income > Salary (an active "Salary" under a group named "Income", else any active "Salary").
    /// nil when neither exists — never a made-up choice.
    public static func incomeDefault(history: [Transaction], categories: [Category]) -> UUID? {
        let active = categories.filter { !$0.isArchived }
        let activeIds = Set(active.map(\.id))
        var uses: [UUID: (count: Int, last: Date)] = [:]
        for t in history where t.type == .income {
            guard let id = t.categoryId, activeIds.contains(id) else { continue }
            let old = uses[id] ?? (0, .distantPast)
            uses[id] = (old.count + 1, max(old.last, t.date))
        }
        if let best = uses.max(by: { a, b in
            if a.value.count != b.value.count { return a.value.count < b.value.count }
            if a.value.last != b.value.last { return a.value.last < b.value.last }
            return a.key.uuidString > b.key.uuidString
        }) {
            return best.key
        }
        func named(_ c: Category, _ name: String) -> Bool {
            c.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame
        }
        let incomeGroups = Set(active.filter { $0.parentId == nil && named($0, "Income") }.map(\.id))
        let salaries = active.filter { named($0, "Salary") }
        return (salaries.first { $0.parentId.map(incomeGroups.contains) ?? false } ?? salaries.first)?.id
    }
}
