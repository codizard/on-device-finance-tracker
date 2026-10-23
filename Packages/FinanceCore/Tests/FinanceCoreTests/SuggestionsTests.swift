import XCTest
@testable import FinanceCore

final class SuggestionsTests: XCTestCase {
    let groceries = UUID(), dining = UUID(), coffee = UUID()
    let checking = UUID(), card = UUID()

    private func tx(_ merchant: String, _ day: Int, cat: UUID? = nil, acct: UUID? = nil, month: Int = 10) -> Transaction {
        Transaction(date: TestSupport.date(2026, month, day), amount: 10, type: .expense,
                    categoryId: cat, merchant: merchant, accountId: acct ?? checking)
    }

    func testGroupsCaseAndWhitespaceInsensitively() {
        let txs = [tx("Whole Foods", 1), tx("  whole   FOODS ", 2), tx("WHOLE FOODS", 3)]
        let s = MerchantSuggester.suggestions(prefix: "who", transactions: txs)
        XCTAssertEqual(s.count, 1)
        XCTAssertEqual(s[0].count, 3)
        XCTAssertEqual(s[0].merchant, "WHOLE FOODS") // display name from the most recent
        XCTAssertEqual(s[0].lastUsed, TestSupport.date(2026, 10, 3))
    }

    func testCategoryAndAccountComeFromMostRecentTransaction() {
        let txs = [tx("Starbucks", 5, cat: dining, acct: card), tx("Starbucks", 1, cat: coffee, acct: checking),
                   tx("starbucks", 9, cat: coffee, acct: checking), tx("Starbucks", 7, cat: dining, acct: card)]
        let s = MerchantSuggester.suggestions(prefix: "star", transactions: txs)[0]
        XCTAssertEqual(s.categoryId, coffee)
        XCTAssertEqual(s.accountId, checking)
        XCTAssertEqual(s.count, 4)
    }

    func testEmptyPrefixReturnsMostRecentMerchants() {
        let txs = [tx("A", 1), tx("A", 2), tx("A", 3), tx("B", 10), tx("C", 5), tx("", 20), tx("   ", 21)]
        let s = MerchantSuggester.suggestions(prefix: "  ", transactions: txs)
        XCTAssertEqual(s.map(\.merchant), ["B", "C", "A"])
    }

    func testRanksByFrequencyAndRecency() {
        // "Safeway" used 6x earlier this month, "Sweetgreen" once recently, "Subway" once long ago.
        var txs = (1...6).map { tx("Safeway", $0) }
        txs.append(tx("Sweetgreen", 30))
        txs.append(tx("Subway", 1, month: 1))
        let s = MerchantSuggester.suggestions(prefix: "s", transactions: txs)
        XCTAssertEqual(s.map(\.merchant), ["Safeway", "Sweetgreen", "Subway"])
        // A single recent use beats a single old use.
        let t2 = [tx("Subway", 1, month: 1), tx("Sweetgreen", 30)]
        XCTAssertEqual(MerchantSuggester.suggestions(prefix: "s", transactions: t2).map(\.merchant), ["Sweetgreen", "Subway"])
    }

    func testPrefixMatchBeatsWordStartMatchAndLimitApplies() {
        let txs = [tx("Whole Foods", 1), tx("Foodland", 2), tx("Trader Joe's", 3), tx("Food 4 Less", 4)]
        let s = MerchantSuggester.suggestions(prefix: "FOO", transactions: txs)
        XCTAssertEqual(s.map(\.merchant), ["Food 4 Less", "Foodland", "Whole Foods"])
        XCTAssertEqual(MerchantSuggester.suggestions(prefix: "foo", transactions: txs, limit: 1).count, 1)
        XCTAssertEqual(MerchantSuggester.suggestions(prefix: "foo", transactions: txs, limit: 0), [])
        XCTAssertEqual(MerchantSuggester.suggestions(prefix: "zzz", transactions: txs), [])
        XCTAssertEqual(MerchantSuggester.suggestions(prefix: "", transactions: []), [])
    }

    func testLastChoice() {
        let txs = [tx("Shell", 1, cat: dining, acct: checking), tx("SHELL ", 4, cat: coffee, acct: card), tx("Chevron", 9)]
        let c = MerchantSuggester.lastChoice(for: " shell", transactions: txs)
        XCTAssertEqual(c?.categoryId, coffee)
        XCTAssertEqual(c?.accountId, card)
        XCTAssertEqual(c?.count, 2)
        XCTAssertEqual(c?.merchant, "SHELL")
        XCTAssertNil(MerchantSuggester.lastChoice(for: "Exxon", transactions: txs))
        XCTAssertNil(MerchantSuggester.lastChoice(for: "", transactions: txs))
    }
}
