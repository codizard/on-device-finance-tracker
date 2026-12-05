import Foundation

// IMP-18 / IMP-19 (docs/requirements/IMPORT.md §7.4, iteration I1b): which of the user's categories a
// file's category goes to. Pure. Rules, first that applies:
// (1) transfer markers → no category (the parser already leaves their path empty);
// (2) the file's category matched to one of the user's categories by folded name — UNIQUE match only
//     (a folded name matching more than one category, active or archived, is never matched);
// (3) a fixed, reviewed per-source synonym table (only unambiguous pairs) → marked "suggested" (✨);
// (4) migration sources (the old app's categories are the user's own curation) → Create it, as a
//     child when the file gives a parent — but a name (or parent name) shared by more than one of
//     the user's categories is left uncategorised with a note (creating would add another alike on
//     every import);
// (5) bank sources → the user's own history for that description → a keyword guess (✨) → none.
//     Bank categories are NEVER created. (No bank format exists before I3; the rule is pinned here.)

/// Where a file category's rows go.
public enum ImportCategoryTarget: Hashable, Sendable {
    case existing(UUID)
    /// Create the file's category (migration sources only).
    case create
    /// Leave uncategorised.
    case none
}

/// One distinct category of the file (IMP-19's list row).
public struct ImportFileCategory: Hashable, Sendable, Identifiable {
    /// Folded path ("food > coffee shop").
    public var id: String
    /// As the file writes it ("Coffee Shops", "Food > Coffee").
    public var name: String
    /// Rows this import adds with it (expense and income).
    public var rowCount: Int
    /// The rule's answer before any choice.
    public var defaultTarget: ImportCategoryTarget
    /// The default came from the synonym table (✨, "suggested"): those rows are flagged for review
    /// unless the user picks the target themselves.
    public var suggested: Bool
    /// "More than one category is named Food." when a unique match failed.
    public var note: String?
    /// True when more of its rows are income than expense (the list says so).
    public var mostlyIncome: Bool
}

public enum CategoryMapper {
    /// Case-, space- and punctuation-insensitive; `&` = "and"; a trailing "s" of each word ignored.
    public static func fold(_ name: String) -> String {
        let spaced = name.lowercased().replacingOccurrences(of: "&", with: " and ")
        let words = spaced.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { word -> Substring in
            word.count > 1 && word.hasSuffix("s") ? word.dropLast() : word
        }
        return words.joined(separator: " ")
    }

    /// The file's path split into at most two levels: `A > B > C` → ("A", "B C") (only two levels exist).
    public static func levels(_ path: String) -> (parent: String?, name: String)? {
        let parts = path.components(separatedBy: ">").map { MerchantSuggester.collapse($0) }.filter { !$0.isEmpty }
        guard let first = parts.first else { return nil }
        if parts.count == 1 { return (nil, first) }
        return (first, parts.dropFirst().joined(separator: " "))
    }

    /// The folded id of a path: "food > coffee shop" / "coffee shop".
    public static func key(_ path: String) -> String {
        guard let l = levels(path) else { return "" }
        return l.parent.map { "\(fold($0)) > \(fold(l.name))" } ?? fold(l.name)
    }

    public enum Match: Hashable, Sendable {
        case unique(UUID)
        /// More than one category has this folded name (the name as the file writes it): never one picked.
        case ambiguous(String)
        case none
    }

    /// Rule (2): a single name matches any category (active or archived, any level) whose folded name
    /// equals it; `Parent > Child` matches the child under the uniquely named top-level parent.
    public static func match(_ path: String, in categories: [Category]) -> Match {
        guard let l = levels(path) else { return .none }
        if let parentName = l.parent {
            let parents = categories.filter { $0.isParent && fold($0.name) == fold(parentName) }
            guard parents.count == 1 else { return parents.isEmpty ? .none : .ambiguous(parentName) }
            let children = categories.filter { $0.parentId == parents[0].id && fold($0.name) == fold(l.name) }
            if children.count == 1 { return .unique(children[0].id) }
            return children.isEmpty ? .none : .ambiguous(l.name)
        }
        let same = categories.filter { fold($0.name) == fold(l.name) }
        if same.count == 1 { return .unique(same[0].id) }
        return same.isEmpty ? .none : .ambiguous(l.name)
    }

    /// Rule (3): the synonym table's target for this source, resolved against the user's categories
    /// (unique folded match of the target path); nil when the table has no entry or the target isn't there.
    public static func synonym(_ path: String, format: ImportFormat, in categories: [Category]) -> UUID? {
        guard let l = levels(path), let target = synonyms[format.id]?[fold(l.name)] else { return nil }
        if case let .unique(id) = match(target, in: categories) { return id }
        return nil
    }

    /// Rules (2)–(4) for a migration source; (2), (3), none for a bank source.
    public static func defaultTarget(_ path: String, format: ImportFormat, categories: [Category])
        -> (target: ImportCategoryTarget, suggested: Bool, note: String?) {
        let found = match(path, in: categories)
        if case let .unique(id) = found { return (.existing(id), false, nil) }
        if let id = synonym(path, format: format, in: categories) {
            if case let .ambiguous(name) = found { return (.existing(id), true, "More than one category is named \(name).") }
            return (.existing(id), true, nil)
        }
        // A name shared by more than one of yours (a parent or the category itself): Leave
        // uncategorised, never create another one alike — each import would add one more (I1b review).
        if case let .ambiguous(name) = found { return (.none, false, "More than one category is named \(name).") }
        return (format.isMigrationSource ? .create : .none, false, nil)
    }

    /// Rule (5) for a row of a bank source with no usable file category: the user's own last choice for
    /// this description (same type), else the keyword guess (expenses only) — both suggestions.
    public static func bankGuess(description: String, type: TransactionType, history: [Transaction],
                                 categories: [Category]) -> UUID? {
        if let id = bankHistory(description: description, type: type, history: history, categories: categories) { return id }
        guard type == .expense else { return nil }
        return CategoryGuesser.guess(merchant: description, categories: categories.filter { !$0.isArchived })?.categoryId
    }

    /// Rule (5)'s first step: the category of the user's latest row with this description (same type).
    public static func bankHistory(description: String, type: TransactionType, history: [Transaction],
                                   categories: [Category]) -> UUID? {
        let folded = MerchantSuggester.normalize(description)
        guard !folded.isEmpty,
              let last = history.filter({ $0.type == type && $0.categoryId != nil && MerchantSuggester.normalize($0.merchant) == folded })
                  .max(by: { $0.date < $1.date }), let id = last.categoryId,
              categories.contains(where: { $0.id == id && !$0.isArchived }) else { return nil }
        return id
    }

    // MARK: - Synonym tables (rule 3)

    /// Fixed, reviewed per-source tables: folded file category name → a target path in the app's
    /// default categories. Only unambiguous pairs (a "Bills & Utilities" or "Gym" is left to rule 4).
    /// A target the user deleted or renamed simply doesn't resolve (then rule 4 creates the file's).
    public static let synonyms: [String: [String: String]] = {
        func table(_ pairs: [(String, String)]) -> [String: String] {
            Dictionary(pairs.map { (fold($0.0), $0.1) }, uniquingKeysWith: { a, _ in a })
        }
        let mint = table([
            ("Auto & Transport", "Transportation"), ("Gas & Fuel", "Transportation > Gas"),
            ("Parking", "Transportation > Parking"), ("Service & Parts", "Transportation > Car Maintenance"),
            ("Public Transportation", "Transportation"),
            ("Food & Dining", "Food"), ("Coffee Shops", "Food > Coffee"), ("Fast Food", "Food > Restaurants"),
            ("Restaurants", "Food > Restaurants"), ("Groceries", "Food > Groceries"),
            ("Home", "Housing"), ("Mortgage & Rent", "Housing"), ("Utilities", "Housing > Utilities"),
            ("Clothing", "Shopping"), ("Books", "Shopping"), ("Electronics & Software", "Shopping"),
            ("Hobbies", "Shopping"), ("Sporting Goods", "Shopping"),
            ("Amusement", "Entertainment"), ("Arts", "Entertainment"), ("Movies & DVDs", "Entertainment"),
            ("Music", "Entertainment"),
            ("Health & Fitness", "Healthcare"), ("Doctor", "Healthcare"), ("Dentist", "Healthcare"),
            ("Pharmacy", "Healthcare"), ("Eyecare", "Healthcare"),
            ("Air Travel", "Travel"), ("Hotel", "Travel"), ("Rental Car & Taxi", "Travel"), ("Vacation", "Travel"),
            ("Paycheck", "Income > Salary"), ("Bonus", "Income > Other Income"),
            ("Interest Income", "Income > Other Income"), ("Rental Income", "Income > Other Income"),
        ])
        let monarch = table([
            ("Paychecks", "Income > Salary"), ("Interest", "Income > Other Income"),
            ("Business Income", "Income > Other Income"),
            ("Food & Dining", "Food"), ("Restaurants & Bars", "Food > Restaurants"), ("Coffee Shops", "Food > Coffee"),
            ("Groceries", "Food > Groceries"),
            ("Auto & Transport", "Transportation"), ("Gas", "Transportation > Gas"),
            ("Auto Maintenance", "Transportation > Car Maintenance"), ("Parking & Tolls", "Transportation > Parking"),
            ("Public Transit", "Transportation"), ("Taxi & Ride Shares", "Transportation"),
            ("Housing", "Housing"), ("Mortgage", "Housing > Mortgage"), ("Rent", "Housing"),
            ("Home Improvement", "Housing"),
            ("Gas & Electric", "Housing > Utilities"), ("Water", "Housing > Utilities"), ("Garbage", "Housing > Utilities"),
            ("Clothing", "Shopping"), ("Electronics", "Shopping"), ("Furniture & Housewares", "Shopping"),
            ("Travel & Vacation", "Travel"), ("Entertainment & Recreation", "Entertainment"),
            ("Health & Wellness", "Healthcare"), ("Medical", "Healthcare"), ("Dentist", "Healthcare"),
        ])
        // I3 bank categories (rule 5: a bank's guess, suggested ✨, never created). Only unambiguous pairs.
        let chase = table([
            ("Food & Drink", "Food"), ("Groceries", "Food > Groceries"), ("Gas", "Transportation > Gas"),
            ("Shopping", "Shopping"), ("Travel", "Travel"), ("Entertainment", "Entertainment"),
            ("Health & Wellness", "Healthcare"), ("Automotive", "Transportation"),
        ])
        let amex = table([
            ("Restaurant-Restaurant", "Food > Restaurants"), ("Merchandise & Supplies-Groceries", "Food > Groceries"),
            ("Transportation-Fuel", "Transportation > Gas"), ("Travel-Airline", "Travel"), ("Travel-Lodging", "Travel"),
            ("Entertainment-Associations", "Entertainment"),
        ])
        let capitalOne = table([
            ("Dining", "Food > Restaurants"), ("Grocery", "Food > Groceries"), ("Entertainment", "Entertainment"),
            ("Airfare", "Travel"), ("Lodging", "Travel"), ("Health Care", "Healthcare"), ("Utilities", "Housing > Utilities"),
        ])
        let discover = table([
            ("Restaurants", "Food > Restaurants"), ("Supermarkets", "Food > Groceries"), ("Gasoline", "Transportation > Gas"),
            ("Medical Services", "Healthcare"),
        ])
        return ["mint": mint, "monarch": monarch, "chaseCard": chase, "amex": amex, "capitalOne": capitalOne,
                "discover": discover]
    }()
}
