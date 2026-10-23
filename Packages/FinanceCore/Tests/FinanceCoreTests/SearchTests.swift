import XCTest
@testable import FinanceCore

final class SearchTests: XCTestCase {
    let chase = Account(name: "Chase Sapphire", type: .creditCard)
    let checking = Account(name: "BofA Checking", type: .checking)
    let savings = Account(name: "Ally Savings", type: .savings)
    let food = Category(name: "Food & Dining")
    lazy var groceries = Category(name: "Groceries", parentId: food.id)
    let salary = Category(name: "Paycheck")

    lazy var ctx = SearchContext(accounts: [chase, checking, savings], categories: [food, groceries, salary],
                                 calendar: TestSupport.calendar)

    lazy var wholeFoods = Transaction(date: TestSupport.date(2026, 10, 4), amount: TestSupport.dec("24.82"), type: .expense,
                                      categoryId: groceries.id, merchant: "Whole Foods Market", accountId: chase.id,
                                      notes: "weekly shop", tags: ["Groceries", "#family"])
    lazy var dinner = Transaction(date: TestSupport.date(2026, 9, 28), amount: 120, type: .expense,
                                  categoryId: food.id, merchant: "Nopa", accountId: chase.id, notes: "birthday dinner",
                                  tags: ["date-night"])
    lazy var pay = Transaction(date: TestSupport.date(2026, 10, 1), amount: TestSupport.dec("3500"), type: .income,
                               categoryId: salary.id, merchant: "ACME Corp", accountId: checking.id)
    lazy var move = Transaction(date: TestSupport.date(2026, 10, 2), amount: 500, type: .transfer,
                                merchant: "", accountId: checking.id, toAccountId: savings.id)
    lazy var all = [wholeFoods, dinner, pay, move]

    private func ids(_ q: String) -> [UUID] { Search.filter(all, text: q, context: ctx).map(\.id) }
    private func names(_ q: String) -> Set<String> {
        Set(Search.filter(all, text: q, context: ctx).map { $0.merchant.isEmpty ? "transfer" : $0.merchant })
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertEqual(ids(""), all.map(\.id))
        XCTAssertEqual(ids("   "), all.map(\.id))
        XCTAssertTrue(SearchQuery.parse("").isEmpty)
    }

    func testFreeTextFields() {
        XCTAssertEqual(names("whole"), ["Whole Foods Market"]) // merchant
        XCTAssertEqual(names("BIRTHDAY"), ["Nopa"]) // notes, case-insensitive
        XCTAssertEqual(names("groceries"), ["Whole Foods Market"]) // category + tag
        XCTAssertEqual(names("dining"), ["Whole Foods Market", "Nopa"]) // parent name reaches child txn
        XCTAssertEqual(names("sapphire"), ["Whole Foods Market", "Nopa"]) // account name
        XCTAssertEqual(names("ally"), ["transfer"]) // destination account name
        XCTAssertEqual(names("family"), ["Whole Foods Market"]) // tag text
        XCTAssertEqual(names("nothing-here"), [])
    }

    func testAndAcrossTokensAndLiteralAND() {
        XCTAssertEqual(names("chase dinner"), ["Nopa"])
        XCTAssertEqual(names("chase AND dinner"), ["Nopa"])
        XCTAssertEqual(names("chase acme"), [])
    }

    func testQuotedPhrases() {
        XCTAssertEqual(names("\"whole foods\""), ["Whole Foods Market"])
        XCTAssertEqual(names("\"foods whole\""), [])
        XCTAssertEqual(SearchQuery.parse("\"type:income\"").terms, [.text("type:income")]) // quoted = literal
        XCTAssertEqual(SearchQuery.parse("\"whole foods").terms, [.text("whole foods")]) // unterminated
        XCTAssertEqual(SearchQuery.parse("account:\"chase sapphire\"").terms, [.account("chase sapphire")])
    }

    func testAmountComparisons() {
        XCTAssertEqual(names(">100"), ["Nopa", "ACME Corp", "transfer"])
        XCTAssertEqual(names(">120"), ["ACME Corp", "transfer"])
        XCTAssertEqual(names(">=120"), ["Nopa", "ACME Corp", "transfer"])
        XCTAssertEqual(names("<50"), ["Whole Foods Market"])
        XCTAssertEqual(names("<=24.82"), ["Whole Foods Market"])
        XCTAssertEqual(names("=24.82"), ["Whole Foods Market"])
        XCTAssertEqual(names("=$3,500"), ["ACME Corp"])
        XCTAssertEqual(names(">$1,000.00"), ["ACME Corp"])
        XCTAssertEqual(names("20..120"), ["Whole Foods Market", "Nopa"])
        XCTAssertEqual(names("120..20"), ["Whole Foods Market", "Nopa"]) // reversed bounds
        XCTAssertEqual(names("500.."), ["ACME Corp", "transfer"])
        XCTAssertEqual(names("..24.82"), ["Whole Foods Market"])
        XCTAssertEqual(names("amount:>400"), ["ACME Corp", "transfer"])
    }

    func testBareNumberMatchesAmountOrText() {
        XCTAssertEqual(names("24.82"), ["Whole Foods Market"])
        XCTAssertEqual(SearchQuery.parse("$24.82").terms, [.number(TestSupport.dec("24.82"), text: "$24.82")])
    }

    func testTagAccountCategoryType() {
        XCTAssertEqual(names("#groceries"), ["Whole Foods Market"])
        XCTAssertEqual(names("#FAMILY"), ["Whole Foods Market"]) // stored "#family" normalised
        XCTAssertEqual(names("#gro"), []) // tag is equality, not prefix
        XCTAssertEqual(names("tag:date-night"), ["Nopa"])
        XCTAssertEqual(names("account:chase"), ["Whole Foods Market", "Nopa"])
        XCTAssertEqual(names("account:savings"), ["transfer"])
        XCTAssertEqual(names("category:food"), ["Whole Foods Market", "Nopa"]) // parent matches child txn
        XCTAssertEqual(names("category:groc"), ["Whole Foods Market"])
        XCTAssertEqual(names("type:income"), ["ACME Corp"])
        XCTAssertEqual(names("type:EXPENSE"), ["Whole Foods Market", "Nopa"])
        XCTAssertEqual(names("type:transfer"), ["transfer"])
    }

    func testDates() {
        XCTAssertEqual(names("2026-10"), ["Whole Foods Market", "ACME Corp", "transfer"])
        XCTAssertEqual(names("2026-09"), ["Nopa"])
        XCTAssertEqual(names("2026-10-04"), ["Whole Foods Market"])
        XCTAssertEqual(names("after:2026-10-02"), ["Whole Foods Market", "transfer"]) // inclusive
        XCTAssertEqual(names("before:2026-10-01"), ["Nopa"]) // exclusive
        XCTAssertEqual(names("after:2026-10-01 before:2026-10-04"), ["ACME Corp", "transfer"])
        XCTAssertEqual(names("after:2026-10"), ["Whole Foods Market", "ACME Corp", "transfer"])
    }

    func testDatesUseInjectedCalendar() {
        var la = Calendar(identifier: .gregorian)
        la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // 2026-10-01 03:00 UTC is still Sept 30 in Los Angeles.
        let late = Transaction(date: TestSupport.date(2026, 10, 1, 3), amount: 1, type: .expense, accountId: chase.id)
        let laCtx = SearchContext(accounts: [chase], categories: [], calendar: la)
        XCTAssertTrue(SearchQuery.parse("2026-09").matches(late, context: laCtx))
        XCTAssertFalse(SearchQuery.parse("2026-09").matches(late, context: ctx))
    }

    func testCombinedQuery() {
        XCTAssertEqual(names("account:chase >50 2026-09 #date-night"), ["Nopa"])
        XCTAssertEqual(names("type:expense 2026-10 groceries <30"), ["Whole Foods Market"])
    }

    func testUnknownSyntaxFallsBackToFreeText() {
        let cases: [(String, SearchTerm)] = [
            ("foo:bar", .text("foo:bar")),
            ("type:snacks", .text("type:snacks")),
            ("after:yesterday", .text("after:yesterday")),
            (">abc", .text(">abc")),
            ("2026-13", .text("2026-13")),
            ("2026-02-30", .text("2026-02-30")),
            ("..", .text("..")),
            ("#", .text("#")),
            ("account:", .text("account:")),
            (">-5", .text(">-5")),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(SearchQuery.parse(input).terms, [expected], input)
        }
        // Garbage never crashes and just returns no matches.
        for junk in ["\"", "\"\"", ":::", "<<>>", "$", "1..2..3", "\u{1F600}", "a:\"b"] {
            _ = Search.filter(all, text: junk, context: ctx)
        }
        XCTAssertEqual(SearchQuery.parse("\"\"").terms, [])
    }

    func testParsedTerms() {
        XCTAssertEqual(SearchQuery.parse("#Food account:Chase category:dining type:income >10 2026-10 after:2026-09-01").terms, [
            .tag("food"), .account("chase"), .category("dining"), .type(.income), .amount(.greaterThan(10)),
            .on(SearchDate(year: 2026, month: 10)), .after(SearchDate(year: 2026, month: 9, day: 1)),
        ])
    }
}
