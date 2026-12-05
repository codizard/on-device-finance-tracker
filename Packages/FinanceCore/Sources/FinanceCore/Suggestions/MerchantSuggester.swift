import Foundation

/// One remembered merchant with the choices last used for it.
public struct MerchantSuggestion: Hashable, Sendable {
    /// Display name as written on the most recent transaction (trimmed, inner whitespace collapsed).
    public var merchant: String
    /// Category of the most recent transaction for this merchant.
    public var categoryId: UUID?
    /// Account of the most recent transaction for this merchant.
    public var accountId: UUID?
    /// Number of transactions with this merchant.
    public var count: Int
    public var lastUsed: Date

    public init(merchant: String, categoryId: UUID?, accountId: UUID?, count: Int, lastUsed: Date) {
        self.merchant = merchant
        self.categoryId = categoryId
        self.accountId = accountId
        self.count = count
        self.lastUsed = lastUsed
    }
}

/// Merchant autocomplete + "remember last choice" from transaction history.
///
/// Merchants are grouped case- and whitespace-insensitively ("Whole  Foods " == "whole foods"), and
/// regardless of apostrophe style and accents ("Joe’s Café" == "joe's cafe", `normalize`).
/// Ranking is deterministic (relative to the newest transaction, never `Date()`):
/// score = count + 10 / (1 + daysSinceLastUse / 30); ties broken by lastUsed, then name.
public enum MerchantSuggester {
    public static func suggestions(prefix: String, transactions: [Transaction], limit: Int = 5) -> [MerchantSuggestion] {
        guard limit > 0 else { return [] }
        let groups = group(transactions)
        guard !groups.isEmpty else { return [] }
        let needle = normalize(prefix)

        let newest = groups.values.map(\.lastUsed).max()!
        func score(_ s: MerchantSuggestion) -> Double {
            let days = max(0, newest.timeIntervalSince(s.lastUsed) / 86_400)
            return Double(s.count) + 10 / (1 + days / 30)
        }

        var ranked: [(tier: Int, suggestion: MerchantSuggestion, score: Double)] = []
        for (key, s) in groups {
            if needle.isEmpty {
                ranked.append((0, s, 0))
            } else if key.hasPrefix(needle) {
                ranked.append((0, s, score(s)))
            } else if key.split(separator: " ").dropFirst().contains(where: { $0.hasPrefix(needle) }) {
                // Word-start match ("foods" -> "Whole Foods") ranks below a true prefix match.
                ranked.append((1, s, score(s)))
            }
        }
        ranked.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if needle.isEmpty {
                // Empty prefix = most recent merchants.
                if a.suggestion.lastUsed != b.suggestion.lastUsed { return a.suggestion.lastUsed > b.suggestion.lastUsed }
            } else if a.score != b.score {
                return a.score > b.score
            }
            if a.suggestion.lastUsed != b.suggestion.lastUsed { return a.suggestion.lastUsed > b.suggestion.lastUsed }
            return a.suggestion.merchant.lowercased() < b.suggestion.merchant.lowercased()
        }
        return ranked.prefix(limit).map(\.suggestion)
    }

    /// The most recent category/account used with `merchant` (case/whitespace-insensitive), or nil if never seen.
    public static func lastChoice(for merchant: String, transactions: [Transaction]) -> MerchantSuggestion? {
        let key = normalize(merchant)
        guard !key.isEmpty else { return nil }
        return group(transactions.filter { normalize($0.merchant) == key })[key]
    }

    /// The merchant match key: lowercased, trimmed, inner whitespace collapsed to single spaces, and
    /// folded so the same name typed on another keyboard matches — every apostrophe (’ ‘ ʼ ´ ` ′) is
    /// `'` ("Joe’s" = "Joe's") and accents are dropped ("Café" = "Cafe"). Used by suggestions (chips),
    /// last choice and `DuplicateFinder`. Import account / group keys use `caseKey` (unchanged since I1).
    static func normalize(_ s: String) -> String {
        let folded = caseKey(s).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(folded.map { apostrophes.contains($0) ? "'" : $0 })
    }

    /// Lowercased, trimmed, inner whitespace collapsed to single spaces (the key before the A2-era
    /// folding; import file-account and unpaired-group keys keep it so a plan reads as before).
    static func caseKey(_ s: String) -> String {
        collapse(s).lowercased()
    }

    private static let apostrophes: Set<Character> = ["\u{2019}", "\u{2018}", "\u{02BC}", "\u{00B4}", "`", "\u{2032}"]

    static func collapse(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func group(_ transactions: [Transaction]) -> [String: MerchantSuggestion] {
        var result: [String: MerchantSuggestion] = [:]
        for t in transactions {
            let key = normalize(t.merchant)
            if key.isEmpty { continue }
            if var existing = result[key] {
                existing.count += 1
                // Same-instant ties: the later one in the input wins.
                if t.date >= existing.lastUsed {
                    existing.lastUsed = t.date
                    existing.merchant = collapse(t.merchant)
                    existing.categoryId = t.categoryId
                    existing.accountId = t.accountId
                }
                result[key] = existing
            } else {
                result[key] = MerchantSuggestion(merchant: collapse(t.merchant), categoryId: t.categoryId,
                                                 accountId: t.accountId, count: 1, lastUsed: t.date)
            }
        }
        return result
    }
}
