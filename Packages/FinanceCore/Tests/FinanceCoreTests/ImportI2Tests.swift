import XCTest
@testable import FinanceCore

// Import I2 "Any file" (docs/requirements/IMPORT.md §5.2): `;` / tab, day-first dates, decimal
// commas, column mapping (IMP-33), remembered layouts and accounts (IMP-34, IMP-9), pending rows
// (IMP-14), the balance check (IMP-11) and wide values sheets (IMP-46). Fixed "now" (2026-10-16):
// no test depends on today's date.

private typealias F = ImportFixtures

private func layout(_ table: ImportTable, _ columns: [ImportField: Int], purchases: ImportPurchaseSign? = nil,
                    order: ImportDateOrder? = nil, mark: ImportDecimalMark = .point, guessed: [ImportField] = []) -> ImportLayout {
    ImportLayout(signature: ImportLayout.signature(of: table), kind: .transactions,
                 columns: Dictionary(uniqueKeysWithValues: columns.map { ($0.key.rawValue, $0.value) }),
                 purchases: purchases, dateOrder: order, decimalMark: mark, guessed: guessed.map(\.rawValue))
}

private func plan(_ table: ImportTable, _ layout: ImportLayout, account: String = "Credit Union",
                  existing: ImportExisting = ImportExisting(accounts: [], categories: [], transactions: []),
                  choices: ((inout ImportChoices, [ImportFileAccount]) -> Void)? = nil) -> ImportPlan {
    let parsed = ImportParser.parse(table, layout: layout, singleAccountName: account, calendar: F.calendar, now: F.now)
    let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: existing)
    var c = ImportPlan.defaultChoices(fileAccounts: accounts)
    choices?(&c, accounts)
    return ImportPlan.make(files: [ImportPlanFile(name: "f.csv", format: .custom, rows: parsed.rows, unreadable: parsed.errors,
                                                  flagsEveryRow: layout.hasGuesses)],
                           choices: c, existing: existing, calendar: F.calendar, now: F.now)
}

/// IMP-5 (I2): `;` and tab delimiters, from the header line.
final class ImportDelimiterTests: XCTestCase {
    func testSemicolonAndTabAreDetectedFromTheHeader() throws {
        let semicolon = try F.table("semicolon-decimal-comma.csv")
        XCTAssertEqual(semicolon.delimiter, ";")
        XCTAssertEqual(semicolon.rows[1].fields, ["25.09.2025", "REWE Markt", "-1.234,56", "Giro"])
        let tab = F.table(text: "Date\tDescription\tAmount\n10/03/2025\tCoffee, large\t-4.50\n")
        XCTAssertEqual(tab.delimiter, "\t")
        XCTAssertEqual(tab.rows[1].fields, ["10/03/2025", "Coffee, large", "-4.50"])
        // A comma file whose description has a semicolon stays comma-separated; quoted delimiters don't count.
        let comma = F.table(text: "Date,Description,Amount\n10/03/2025,\"a;b;c\",-4.50\n")
        XCTAssertEqual(comma.delimiter, ",")
        XCTAssertEqual(ImportReader.delimiter(of: "\"a;b;c;d\",x\n"), ",")
        XCTAssertEqual(ImportReader.delimiter(of: "\n\nDate;Amount\n"), ";", "blank lines before the header")
        // The I1a formats still read the same.
        XCTAssertEqual(try F.table("monarch.csv").delimiter, ",")
    }
}

/// IMP-13 (I2): day-first dates decided over the whole column; an ambiguous column asks once.
final class ImportDatesTests: XCTestCase {
    func testDayFirstIsDecidedOverTheWholeColumn() {
        XCTAssertEqual(ImportDates.decide(["03/04/2024", "25/04/2024"]), .decided(.dayFirst))
        XCTAssertEqual(ImportDates.decide(["03/04/2024", "04/25/2024"]), .decided(.monthFirst))
        XCTAssertEqual(ImportDates.decide(["25.09.2025", "03.09.2025"]), .decided(.dayFirst))
        XCTAssertEqual(ImportDates.decide(["2025-09-03", "Oct 3, 2025"]), .notNeeded)
        XCTAssertEqual(ImportDates.decide(["01/01/2025", "02/02/2025"]), .notNeeded, "both readings are the same day")
        let c = F.calendar
        XCTAssertEqual(ImportParser.day("03/04/2025", calendar: c, now: F.now, order: .dayFirst), F.day(2025, 4, 3))
        XCTAssertEqual(ImportParser.day("03/04/2025", calendar: c, now: F.now, order: .monthFirst), F.day(2025, 3, 4))
        XCTAssertEqual(ImportParser.day("3.4.25", calendar: c, now: F.now, order: .dayFirst), F.day(2025, 4, 3))
        XCTAssertNil(ImportParser.day("25/04/2025", calendar: c, now: F.now, order: .monthFirst), "never a wrong date")
        // Without an order (the known formats), dots aren't dates and `/` is month first, as before.
        XCTAssertNil(ImportParser.day("03.04.2025", calendar: c, now: F.now))
        XCTAssertEqual(ImportParser.day("03/04/2025", calendar: c, now: F.now), F.day(2025, 3, 4))
        // Month names (Excel's "31-Jan-26"), two-digit years by the century rule.
        XCTAssertEqual(ImportParser.day("31-Jan-25", calendar: c, now: F.now), F.day(2025, 1, 31))
        XCTAssertEqual(ImportParser.day("Jan 31, 2025", calendar: c, now: F.now), F.day(2025, 1, 31))
        XCTAssertEqual(ImportParser.day("31 January 2025", calendar: c, now: F.now), F.day(2025, 1, 31))
        XCTAssertEqual(ImportParser.day("12/31/99", calendar: c, now: F.now), F.day(1999, 12, 31))
    }

    /// Month-only dates ("Jan 2026", "January 2026", "2026-01"): the user chooses first or last day,
    /// once, no default — never a guess; the answer is stored in the layout.
    func testMonthOnlyDatesAskForTheDay() throws {
        XCTAssertEqual(ImportDates.monthOnly("Jan 2026")?.month, 1)
        XCTAssertEqual(ImportDates.monthOnly("January 2026")?.year, 2026)
        XCTAssertEqual(ImportDates.monthOnly("2026-01")?.month, 1)
        XCTAssertNil(ImportDates.monthOnly("2026-01-31"))
        XCTAssertNil(ImportParser.day("Jan 2025", calendar: F.calendar, now: F.now), "no day without the answer")
        XCTAssertEqual(ImportParser.day("Feb 2024", calendar: F.calendar, now: F.now, monthDay: .lastDay), F.day(2024, 2, 29))
        XCTAssertEqual(ImportParser.day("2025-02", calendar: F.calendar, now: F.now, monthDay: .firstDay), F.day(2025, 2, 1))
        // A wide sheet of months: detected, asks (no default), reads each month's chosen day.
        let sheet = F.table(text: "Month,Brokerage,IRA\nJan 2025,10,20\nFeb 2025,11,21\n")
        let shape = try XCTUnwrap(WideSheet.detect(sheet, calendar: F.calendar, now: F.now))
        var l = ImportLayout(signature: "", kind: shape.kind, labelColumn: shape.labelColumn)
        XCTAssertTrue(ImportLayout.needsMonthDay(sheet, layout: l))
        XCTAssertEqual(ImportLayout.dateDecision(sheet, layout: l), .notNeeded, "no day-first question for months")
        XCTAssertEqual(WideSheet.values(sheet, layout: l, calendar: F.calendar, now: F.now).rows, [], "unanswered: nothing read")
        l.monthDay = .lastDay
        XCTAssertEqual(WideSheet.values(sheet, layout: l, calendar: F.calendar, now: F.now).rows.map(\.day),
                       [F.day(2025, 1, 31), F.day(2025, 1, 31), F.day(2025, 2, 28), F.day(2025, 2, 28)])
        let byDate = F.table(text: "Account,Jan 2025,Feb 2025\nBrokerage,10,11\n")
        XCTAssertEqual(WideSheet.detect(byDate, calendar: F.calendar, now: F.now)?.kind, .valuesByDate)
        XCTAssertEqual(ImportLayout.signature(of: byDate, kind: .valuesByDate, calendar: F.calendar, now: F.now), "by-date|,|account",
                       "next month's column is the same sheet")
        // Transactions with month dates: the same question; the answer is part of the layout (golden-pinned key).
        let tx = F.table(text: "Date,Description,Amount\n2025-01,Rent,-1000\n")
        var tl = ImportLayout.suggest(for: tx, calendar: F.calendar, now: F.now)
        tl.purchases = .negative
        XCTAssertTrue(ImportLayout.needsMonthDay(tx, layout: tl))
        XCTAssertEqual(plan(tx, tl).unreadable.map(\.text), ["Row 2: the date '2025-01' isn't a date."])
        tl.monthDay = .firstDay
        XCTAssertEqual(plan(tx, tl).transactions.map(\.date), [F.day(2025, 1, 1)])
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(tl), as: UTF8.self).contains(#""monthDay":"firstDay""#))
    }

    func testAmbiguousColumnAsksOnce() throws {
        let table = try F.table("day-first-ambiguous.csv")
        let suggestion = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        XCTAssertNil(suggestion.dateOrder, "never guessed")
        XCTAssertEqual(ImportLayout.dateDecision(table, layout: suggestion), .ask(example: "03/04/2025"))
        let words = try XCTUnwrap(ImportDates.readings(of: "03/04/2025", calendar: F.calendar, now: F.now))
        XCTAssertEqual(words.monthFirst, "March 4, 2025")
        XCTAssertEqual(words.dayFirst, "3 April 2025")
        // A column that contradicts itself asks too (some rows can't be read either way).
        XCTAssertEqual(ImportDates.decide(["25/04/2024", "04/25/2024", "03/04/2024"]), .ask(example: "03/04/2024"))
        // The answer reads every row in that order.
        var l = suggestion
        l.purchases = .negative
        l.dateOrder = .dayFirst
        let p = plan(table, l)
        XCTAssertEqual(p.transactions.map(\.date), [F.day(2025, 4, 3), F.day(2025, 6, 5), F.day(2025, 7, 7)])
    }
}

/// IMP-5 / §11: a decimal comma only with evidence over the whole file — never a wrong number.
final class ImportNumbersTests: XCTestCase {
    func testDecimalCommaOnlyWithEvidence() {
        XCTAssertEqual(ImportNumbers.decideMark(["-1.234,56", "2.500,00", "-3,20"]), .comma)
        XCTAssertEqual(ImportNumbers.decideMark(["1,234", "1.234"]), .point, "no evidence: as before")
        XCTAssertEqual(ImportNumbers.decideMark(["5,00", "4.50"]), .point, "contradicting evidence: as before")
        XCTAssertEqual(ImportNumbers.amount("-1.234,56", mark: .comma), Decimal(string: "-1234.56"))
        XCTAssertEqual(ImportNumbers.amount("3,2", mark: .comma), Decimal(string: "3.2"))
        XCTAssertEqual(ImportNumbers.amount("1.234,56 €", mark: .comma), Decimal(string: "1234.56"))
        XCTAssertNil(ImportNumbers.amount("12.34.5", mark: .comma), "grouping only in thousands positions")
        XCTAssertNil(ImportNumbers.amount("5,00", mark: .point), "never 500")
        XCTAssertEqual(ImportNumbers.valueCell("5,00", mark: .point), .invalid("Not a number: '5,00'"))
        XCTAssertEqual(ImportNumbers.valueCell("$52,100.00", mark: .point), .number("52100"))
        XCTAssertEqual(ImportNumbers.valueCell("52.100,00", mark: .comma), .number("52100"))
        XCTAssertEqual(ImportNumbers.valueCell("", mark: .point), DecimalText.Cell.none)
    }

    /// `1,234` / `1.234` alone are no evidence; a `;` file whose every number reads both ways asks
    /// ("Is 1.234 … or …?"), no default — the answer is stored in the layout.
    func testAmbiguousMarksAreNoEvidenceAndAskInSemicolonFiles() {
        XCTAssertEqual(ImportNumbers.decideMark(["1,234", "2,500"]), .point)
        XCTAssertEqual(ImportNumbers.decideMark(["1.234"]), .point)
        XCTAssertEqual(ImportNumbers.markDecision(["1.234", "12.500"], delimiter: ";"), .ask(example: "1.234"))
        XCTAssertEqual(ImportNumbers.markDecision(["1.234", "12.500"], delimiter: ","), .decided(.point), "a comma file: the US reading")
        XCTAssertEqual(ImportNumbers.markDecision(["1.234", "3,50"], delimiter: ";"), .decided(.comma), "evidence wins")
        XCTAssertEqual(ImportNumbers.markDecision(["12"], delimiter: ";"), .decided(.point))
        let table = F.table(text: "Datum;Beschreibung;Betrag\n2025-09-02;Miete;-1.234\n2025-09-03;Lohn;2.500\n")
        var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        XCTAssertEqual(ImportLayout.markDecision(table, layout: l), .ask(example: "-1.234"))
        l.purchases = .negative
        l.decimalMark = .comma
        XCTAssertEqual(plan(table, l).transactions.map(\.amount), [1234, 2500])
        l.decimalMark = .point
        XCTAssertEqual(plan(table, l).transactions.map(\.amount), [Decimal(string: "1.234")!, Decimal(string: "2.5")!])
    }

    func testSemicolonFileWithDecimalCommaAndDayFirstReadsExactly() throws {
        let table = try F.table("semicolon-decimal-comma.csv")
        let s = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        XCTAssertEqual(s.column(.date), 0)
        XCTAssertEqual(s.column(.description), 1)
        XCTAssertEqual(s.column(.amount), 2)
        XCTAssertEqual(s.decimalMark, .comma)
        XCTAssertEqual(s.dateOrder, .dayFirst, "25.09 proves day first")
        var l = s
        l.purchases = .negative
        let p = plan(table, l)
        XCTAssertEqual(p.transactions.map(\.amount), [Decimal(string: "1234.56")!, 2500, Decimal(string: "3.2")!])
        XCTAssertEqual(p.transactions.map(\.type), [.expense, .income, .expense])
        XCTAssertEqual(p.transactions.map(\.date), [F.day(2025, 9, 25), F.day(2025, 9, 3), F.day(2025, 9, 4)])
        XCTAssertEqual(p.transactions[2].merchant, "Bäckerei")
    }
}

/// IMP-33 column mapping, IMP-29 review flags for guesses, IMP-14 pending, IMP-11 / IMP-10a balances.
final class ImportMappingTests: XCTestCase {
    func testHeaderSynonymsPrefillAsGuesses() throws {
        let table = try F.table("credit-union.csv")
        let s = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        XCTAssertEqual(s.column(.date), 0)
        XCTAssertEqual(s.column(.description), 1)
        XCTAssertEqual(s.column(.amount), 2)
        XCTAssertEqual(s.column(.balance), 3)
        XCTAssertEqual(s.column(.status), 4)
        XCTAssertNil(s.column(.account), "a single-account file: Which account? decides")
        XCTAssertNil(s.purchases, "the sign is never prefilled")
        XCTAssertEqual(Set(s.guessed), Set(["date", "description", "amount", "balance", "status"]))
        XCTAssertFalse(s.isComplete, "needs the sign")
        // Debit / Credit → money out / in (never a single amount).
        let dc = ImportLayout.suggest(for: try F.table("credit-union-debit-credit.csv"), calendar: F.calendar, now: F.now)
        XCTAssertEqual(dc.column(.moneyOut), 2)
        XCTAssertEqual(dc.column(.moneyIn), 3)
        XCTAssertNil(dc.column(.amount))
        XCTAssertEqual(dc.column(.notes), 4)
        XCTAssertTrue(dc.isComplete)
        // Nothing recognisable → nothing prefilled.
        let none = ImportLayout.suggest(for: F.table(text: "a,b,c\n1,2,3\n"), calendar: F.calendar, now: F.now)
        XCTAssertEqual(none.columns, [:])
        XCTAssertEqual(none.guessed, [])
    }

    func testMappedLayoutReadsSignsAndColumns() throws {
        let table = try F.table("credit-union.csv")
        var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        l.purchases = .negative
        let p = plan(table, l)
        XCTAssertEqual(p.transactions.count, 5, "the pending row is left out")
        // MERCH1: a mapped layout whose names mostly look like bank text starts with "Clean up names" on.
        XCTAssertTrue(p.cleansNames)
        XCTAssertEqual(p.transactions.map(\.merchant), ["Payroll Acme Corp", "Shell", "Starbucks", "Trader Joe's", "Netflix"])
        XCTAssertEqual(p.cleanedNames.map(\.original), ["PAYROLL ACME CORP", "SHELL OIL 5544", "STARBUCKS #12", "TRADER JOES", "NETFLIX.COM"])
        XCTAssertEqual(p.transactions.map(\.type), [.income, .expense, .expense, .expense, .expense])
        XCTAssertEqual(p.transactions[2].amount, Decimal(string: "4.50"))
        // Positive purchases (Amex style): the same file read the other way round.
        l.purchases = .positive
        XCTAssertEqual(plan(table, l).transactions.map(\.type), [.expense, .income, .income, .income, .income])
        // Debit / Credit columns.
        let dcTable = try F.table("credit-union-debit-credit.csv")
        let dc = plan(dcTable, ImportLayout.suggest(for: dcTable, calendar: F.calendar, now: F.now))
        XCTAssertEqual(dc.transactions.map(\.type), [.expense, .income, .expense])
        XCTAssertEqual(dc.transactions.map(\.amount), [Decimal(string: "54.20")!, Decimal(string: "19.99")!, 38])
        XCTAssertEqual(dc.transactions[0].notes, "weekly")
        // Both columns filled on one row → unreadable, never a guess.
        let both = F.table(text: "Date,Description,Debit,Credit\n2025-09-02,X,5,6\n2025-09-03,Y,,\n")
        let bp = plan(both, ImportLayout.suggest(for: both, calendar: F.calendar, now: F.now))
        XCTAssertEqual(bp.unreadable.map(\.text), ["Row 2: it has both money out and money in.", "Row 3: no amount."])
        // Missing columns are named.
        let missing = ImportParser.parse(table, layout: ImportLayout(signature: "", kind: .transactions), singleAccountName: "A",
                                         calendar: F.calendar, now: F.now)
        XCTAssertEqual(missing.missingColumns, ["Date", "Amount", "Description"])
    }

    /// IMP-29: every row is flagged while a column is still the app's guess; none once the user chose them.
    func testGuessedMappingFlagsEveryRow() throws {
        let table = try F.table("credit-union.csv")
        var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        l.purchases = .negative
        let guessed = plan(table, l)
        XCTAssertTrue(guessed.flagsEveryRow)
        XCTAssertTrue(guessed.transactions.allSatisfy(\.needsReview))
        l.guessed = []
        let confirmed = plan(table, l)
        XCTAssertFalse(confirmed.flagsEveryRow)
        // No category column: a bank-style keyword guess may still flag single rows (✨), but not all of them.
        XCTAssertLessThan(confirmed.transactions.filter(\.needsReview).count, confirmed.transactions.count)
    }

    /// IMP-14: pending rows are not added and are counted.
    func testPendingRowsAreNotAdded() throws {
        let table = try F.table("credit-union.csv")
        var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        l.purchases = .negative
        let p = plan(table, l)
        XCTAssertEqual(p.pending.map(\.description), ["CORNER CAFE"])
        XCTAssertEqual(p.pending.map(\.line), [6])
        XCTAssertEqual(p.notAddedCount, 1)
        XCTAssertFalse(p.transactions.contains { $0.merchant == "CORNER CAFE" })
        // Imported again after it posted: only that row is added.
        let posted = F.table(text: "Posted Date,Payee,Amount,Running Balance,Status\n09/24/2025,CORNER CAFE,-8.25,3604.15,Posted\n"
                                   + "09/22/2025,PAYROLL ACME CORP,2500.00,3612.40,Posted\n")
        var lp = ImportLayout.suggest(for: posted, calendar: F.calendar, now: F.now)
        lp.purchases = .negative
        let account = p.newAccounts[0].account
        let again = plan(posted, lp, existing: F.applied(p, to: ImportExisting(accounts: [], categories: [], transactions: [])),
                         choices: { c, fa in c.targets[fa[0].id] = .existing(account.id) })
        XCTAssertEqual(again.transactions.map(\.merchant), ["CORNER CAFE"])
        XCTAssertEqual(again.alreadyThere.count, 1)
    }

    /// IMP-10a: a new account's starting balance from the balance column; IMP-11: an existing account's
    /// balance next to the file's — information only, nothing changes because of it.
    func testBalanceColumnGivesStartingBalanceAndCheck() throws {
        let table = try F.table("credit-union.csv")
        var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        l.purchases = .negative
        let created = plan(table, l)
        let line = try XCTUnwrap(created.newAccounts.first)
        // Oldest day Sep 15: balance 1220.00 after NETFLIX −15.49 → opening 1235.49.
        XCTAssertEqual(line.account.openingBalance, Decimal(string: "1235.49"))
        XCTAssertEqual(line.balanceFromFile?.fromBalanceColumn, true)
        XCTAssertEqual(line.balanceFromFile?.balance, Decimal(string: "1220.00"))
        // Today's balance = the file's newest balance (Sep 22: 3612.40).
        XCTAssertEqual(line.balanceToday, Decimal(string: "3612.40"))
        XCTAssertEqual(created.balanceChecks, [], "no check for an account the import creates")

        // Existing account: opening 1000 on Sep 1, nothing saved → after import as of Sep 22 = 1000 + Σ rows.
        let mine = Account(name: "My Credit Union", type: .checking, openingBalance: 1000, createdAt: F.day(2025, 9, 1))
        let existing = ImportExisting(accounts: [mine], categories: [], transactions: [])
        let checked = plan(table, l, existing: existing, choices: { c, fa in c.targets[fa[0].id] = .existing(mine.id) })
        let check = try XCTUnwrap(checked.balanceChecks.first)
        XCTAssertEqual(check.fileBalance, Decimal(string: "3612.40"))
        XCTAssertEqual(check.appBalance, Decimal(string: "3376.91"))   // 1000 + 2500 − 41.10 − 4.50 − 62 − 15.49
        XCTAssertEqual(check.difference, Decimal(string: "-235.49"))
        XCTAssertEqual(check.date, F.day(2025, 9, 22))
        XCTAssertEqual(checked.openingBalanceChanges, [], "rows after the account's start: nothing to keep")
        // The same plan without the balance column: identical inserts and changes.
        var noBalance = l
        noBalance.columns[ImportField.balance.rawValue] = nil
        let without = plan(table, noBalance, existing: existing, choices: { c, fa in c.targets[fa[0].id] = .existing(mine.id) })
        XCTAssertEqual(without.transactions.map(\.amount), checked.transactions.map(\.amount))
        XCTAssertEqual(without.openingBalanceChanges, checked.openingBalanceChanges)
        XCTAssertEqual(without.balanceChecks, [])
    }

    /// ACC-10 (A2): the balance check of an account with a balance update starts from the update —
    /// rows dated on or before it are inside it (information only; nothing changes).
    func testBalanceCheckFollowsABalanceUpdate() throws {
        let table = try F.table("credit-union.csv")
        var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        l.purchases = .negative
        let mine = Account(name: "My Credit Union", type: .checking, openingBalance: 1000, createdAt: F.day(2025, 9, 1))
        let u = Valuation(accountId: mine.id, date: F.day(2025, 9, 18), value: 1100, sourceRaw: Valuation.balanceSource,
                          createdAt: F.day(2025, 9, 18), updatedAt: F.day(2025, 9, 18))
        let existing = ImportExisting(accounts: [mine], categories: [], transactions: [], valuations: [u])
        let checked = plan(table, l, existing: existing, choices: { c, fa in c.targets[fa[0].id] = .existing(mine.id) })
        let check = try XCTUnwrap(checked.balanceChecks.first)
        XCTAssertEqual(check.appBalance, Decimal(string: "3558.90"), "1100 + 2500 − 41.10 (the Sep 18 rows are inside it)")
        XCTAssertEqual(checked.openingBalanceChanges, [])
        XCTAssertEqual(checked.anchoredLines.map(\.rowsBefore), [3])
        XCTAssertEqual(checked.anchoredLines.map(\.rowsAfter), [2])
    }

    /// IMP-18: a mapped layout's categories are treated as a bank's — never created by default; Create
    /// only as the user's choice.
    /// I2 review: a header of only generic names says nothing about which bank (the sign is asked again).
    func testGenericHeadersAreDetected() throws {
        XCTAssertTrue(ImportLayout.isGeneric(F.table(text: "Date,Description,Amount\n2025-01-01,a,1\n")))
        XCTAssertTrue(ImportLayout.isGeneric(F.table(text: "date;payee;amount;balance\n2025-01-01;a;1;2\n")))
        XCTAssertFalse(ImportLayout.isGeneric(try F.table("credit-union.csv")), "Posted Date, Running Balance, Status")
    }

    func testCustomLayoutNeverCreatesCategoriesUnlessChosen() {
        let table = F.table(text: "Date,Description,Amount,Category\n2025-09-02,Lunch place,-12.00,Eating Out\n")
        var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        l.purchases = .negative
        l.guessed = []
        let p = plan(table, l)
        XCTAssertEqual(p.newCategories, [])
        XCTAssertEqual(p.fileCategories.first?.defaultTarget, ImportCategoryTarget.none)
        let chosen = plan(table, l, choices: { c, _ in c.categoryTargets[CategoryMapper.key("Eating Out")] = .create })
        XCTAssertEqual(chosen.newCategories.map(\.name), ["Eating Out"])
        XCTAssertEqual(chosen.transactions[0].categoryId, chosen.newCategories[0].id)
        XCTAssertFalse(chosen.transactions[0].needsReview, "the user's own choice is not a guess")
    }
}

/// IMP-34 remembered layouts, IMP-9 remembered accounts (pinned JSON in `WireFormatGoldenTests`).
final class ImportRememberTests: XCTestCase {
    func testLayoutStoreKeepsFiftyNewestAndFindsBySignature() throws {
        let table = try F.table("credit-union.csv")
        var store = ImportLayoutStore()
        for i in 0..<55 {
            store = store.remembering(ImportLayout(signature: "sig\(i)", kind: .transactions, savedAt: Date(timeIntervalSinceReferenceDate: Double(i))))
        }
        XCTAssertEqual(store.layouts.count, 50)
        XCTAssertEqual(store.layouts.first?.signature, "sig5", "oldest dropped")
        var mine = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
        mine.purchases = .negative
        mine.savedAt = 100
        store = store.remembering(mine)
        XCTAssertEqual(store.layout(for: table, calendar: F.calendar, now: F.now), mine)
        XCTAssertEqual(store.layouts.count, 50)
        // The same header in another delimiter is another layout.
        let tab = F.table(text: "Posted Date\tPayee\tAmount\tRunning Balance\tStatus\n09/22/2025\tX\t1\t1\tPosted\n")
        XCTAssertNil(store.layout(for: tab, calendar: F.calendar, now: F.now))
        // A by-date values sheet is found again after next month's column is added.
        let jan = F.table(text: "Account,1/31/2025\nFidelity,100\n")
        let feb = F.table(text: "Account,1/31/2025,2/28/2025\nFidelity,100,110\n")
        let byDate = ImportLayout(signature: ImportLayout.signature(of: jan, kind: .valuesByDate, calendar: F.calendar, now: F.now),
                                  kind: .valuesByDate, savedAt: Date(timeIntervalSinceReferenceDate: 200), labelColumn: 0)
        XCTAssertEqual(store.remembering(byDate).layout(for: feb, calendar: F.calendar, now: F.now), byDate)
    }

    func testAccountMapPreselectsOnlyFromEvidence() {
        let card = Account(name: "Visa …1234", type: .creditCard)
        let checking = Account(name: "Checking", type: .checking)
        let old = Account(name: "Old card", type: .creditCard, isArchived: true)
        let key = ImportAccountMap.sourceKey(formatId: "layout-abc", lastFour: "1234")
        XCTAssertEqual(key, "layout-abc:1234")
        // Remembered and still there.
        let map = ImportAccountMap(entries: [key: checking.id])
        XCTAssertEqual(ImportAccountMap.preselect(sourceKey: key, lastFour: "1234", map: map, accounts: [card, checking])?.reason, .remembered)
        XCTAssertEqual(ImportAccountMap.preselect(sourceKey: key, lastFour: "1234", map: map, accounts: [card, checking])?.accountId, checking.id)
        // Remembered but archived or gone → the unique last-4 match, else nothing.
        let toOld = ImportAccountMap(entries: [key: old.id])
        XCTAssertEqual(ImportAccountMap.preselect(sourceKey: key, lastFour: "1234", map: toOld, accounts: [card, checking, old])?.accountId, card.id)
        XCTAssertNil(ImportAccountMap.preselect(sourceKey: key, lastFour: nil, map: toOld, accounts: [card, checking, old]))
        // Two accounts with the last 4 → nothing (never one picked).
        let card2 = Account(name: "Amex 1234", type: .creditCard)
        XCTAssertNil(ImportAccountMap.preselect(sourceKey: key, lastFour: "1234", map: nil, accounts: [card, card2]))
        XCTAssertNil(ImportAccountMap.preselect(sourceKey: key, lastFour: nil, map: nil, accounts: [card, checking]), "no guess")
    }

    func testLastFourFromFileName() {
        XCTAssertEqual(ImportAccountMap.lastFour(fileName: "Chase1234_Activity_20261001.CSV"), "1234")
        XCTAssertEqual(ImportAccountMap.lastFour(fileName: "October2018_9999.csv"), "9999", "a year isn't an account")
        XCTAssertNil(ImportAccountMap.lastFour(fileName: "export-2025.csv"))
        XCTAssertNil(ImportAccountMap.lastFour(fileName: "card 1111 and 2222.csv"), "two candidates: none")
        XCTAssertNil(ImportAccountMap.lastFour(fileName: "Pasted rows"))
        // "New account…" defaults: a name, and a type only from clear words (a credit union is no card).
        XCTAssertEqual(ImportAccountMap.defaultAccountName(fileName: "Chase1234_Activity_20261001.CSV", lastFour: "1234"), "Chase …1234")
        XCTAssertEqual(ImportAccountMap.defaultAccountName(fileName: "October2018_9999.csv", lastFour: "9999"), "Account …9999")
        XCTAssertEqual(ImportAccountMap.defaultAccountName(fileName: "export-2025-10-01.csv", lastFour: nil), "Account")
        XCTAssertEqual(ImportAccountMap.defaultAccountName(fileName: "import-credit-union.csv", lastFour: nil), "import credit union")
        XCTAssertEqual(ImportAccountMap.guessedType(forFileNamed: "import-credit-union.csv", accountName: "import credit union"), .other)
        XCTAssertEqual(ImportAccountMap.guessedType(forFileNamed: "visa_statement.csv", accountName: "visa statement"), .creditCard)
        XCTAssertEqual(ImportAccountMap.guessedType(forFileNamed: "Pasted rows", accountName: "Pasted rows"), .other)
    }

    /// IMP-GR-7: a damaged value is reported (replaced only at the next import), a newer build's never.
    func testUnreadableAndNewerValuesAreReportedNotRewritten() {
        XCTAssertEqual(ImportLayoutStore.read(nil), .absent)
        XCTAssertEqual(ImportLayoutStore.read(Data("not json".utf8)), .unreadable)
        XCTAssertEqual(ImportLayoutStore.read(Data(#"{"version":2,"layouts":[{"x":1}]}"#.utf8)), .newer)
        XCTAssertFalse(ImportLayoutStore.read(Data(#"{"version":2}"#.utf8)).mayReplace)
        XCTAssertTrue(ImportLayoutStore.read(Data("not json".utf8)).mayReplace)
        XCTAssertEqual(ImportAccountMap.read(Data(#"{"version":9,"entries":{}}"#.utf8)), .newer)
        XCTAssertEqual(ImportAccountMap.read(Data(#"{"version":1,"entries":{"a":"not-a-uuid"}}"#.utf8)), .unreadable)
        let map = ImportAccountMap(entries: ["layout-x": UUID()])
        XCTAssertEqual(ImportAccountMap.read(map.encoded()), .readable(map))
    }
}

/// IMP-46: wide portfolio sheets — the user's own case.
final class WideSheetTests: XCTestCase {
    private func values(_ name: String, skipped: [String]? = nil, order: ImportDateOrder? = nil) throws -> (ImportLayout, ValuesFile) {
        let table = try F.table(name)
        let shape = try XCTUnwrap(WideSheet.detect(table, calendar: F.calendar, now: F.now), name)
        var l = ImportLayout(signature: ImportLayout.signature(of: table, kind: shape.kind, calendar: F.calendar, now: F.now),
                             kind: shape.kind, labelColumn: shape.labelColumn)
        l.skipped = skipped ?? WideSheet.defaultSkipped(table, layout: l)
        l.dateOrder = order ?? ImportLayout.decidedOrder(table, layout: l)
        l.decimalMark = ImportLayout.decidedMark(table, layout: l)
        return (l, WideSheet.values(table, layout: l, calendar: F.calendar, now: F.now))
    }

    func testBothOrientationsAreDetectedByShape() throws {
        XCTAssertEqual(WideSheet.detect(try F.table("values-wide-by-account.csv"), calendar: F.calendar, now: F.now)?.kind, .valuesByAccount)
        XCTAssertEqual(WideSheet.detect(try F.table("values-wide-by-date.csv"), calendar: F.calendar, now: F.now)?.kind, .valuesByDate)
        // Transactions files and other text are not wide sheets.
        XCTAssertNil(WideSheet.detect(try F.table("credit-union.csv"), calendar: F.calendar, now: F.now))
        XCTAssertNil(WideSheet.detect(try F.table("monarch.csv"), calendar: F.calendar, now: F.now))
        XCTAssertNil(WideSheet.detect(try F.table("non-financial.csv"), calendar: F.calendar, now: F.now))
        XCTAssertNil(WideSheet.detect(try F.table("values-native.csv"), calendar: F.calendar, now: F.now), "a long values file")
        // Detection doesn't see them as a known format either (→ the mapping screen).
        XCTAssertEqual(ImportDetector.detect(try F.table("values-wide-by-account.csv")), [])
    }

    func testEmptyCellsAreSkippedNeverZero() throws {
        let (_, file) = try values("values-wide-by-account.csv")
        XCTAssertEqual(file.rows.count, 7, "3 months × 3 accounts − 2 empty cells; the total is off")
        XCTAssertFalse(file.rows.contains { $0.value == 0 })
        XCTAssertFalse(file.rows.contains { $0.accountName == "Robinhood" && $0.day == F.day(2025, 1, 31) })
        XCTAssertEqual(file.rows.first { $0.accountName == "Fidelity 401k" && $0.day == F.day(2025, 1, 31) }?.value, 52100)
        XCTAssertEqual(file.skipped, [])
        // A bad cell is listed with its line and account; a negative one too.
        let bad = F.table(text: "Date,Brokerage,IRA\n1/31/2025,abc,-5\n2/28/2025,10,\n3/31/2025,12,13\n4/30/2025,14,15\n5/31/2025,16,17\n"
                                + "6/30/2025,-,n/a\n7/31/2025,--,18\n8/31/2025, - ,N/A\n")
        let shape = try XCTUnwrap(WideSheet.detect(bad, calendar: F.calendar, now: F.now))
        let f = WideSheet.values(bad, layout: ImportLayout(signature: "", kind: shape.kind, labelColumn: shape.labelColumn),
                                 calendar: F.calendar, now: F.now)
        XCTAssertEqual(f.rows.map(\.value), [10, 12, 13, 14, 15, 16, 17, 18], "`-`, `--`, `n/a` are skipped, never 0")
        XCTAssertEqual(f.skipped.map(\.reason), ["Brokerage: Value: Not a number: 'abc'", "IRA: A value can't be negative (-5)"])
    }

    /// I2 review: new accounts that look like bank, card, loan or property accounts start switched off
    /// ("values here are for investments"); investment-looking and neutral names stay on.
    func testBankAndLoanLookingNewAccountsStartOff() throws {
        let t = F.table(text: "Date,Chase Checking,Savings,Visa,Mortgage,Fidelity 401k,Kids fund,Home\n"
                        + "2025-01-31,1000,2000,300,250000,52100,500,400000\n")
        let shape = try XCTUnwrap(WideSheet.detect(t, calendar: F.calendar, now: F.now))
        let file = WideSheet.values(t, layout: ImportLayout(signature: "", kind: shape.kind, labelColumn: shape.labelColumn),
                                    calendar: F.calendar, now: F.now)
        let p = ValuesImportPlan.make(file: file, accounts: [], valuations: [], holdings: [], calendar: F.calendar)
        XCTAssertEqual(p.newAccounts.filter(\.looksLikeBankOrLoan).map(\.name), ["Chase Checking", "Savings", "Visa", "Mortgage", "Home"])
        let changes = p.changes(skippedNewAccounts: p.defaultSkippedNewAccounts, accounts: [], calendar: F.calendar, now: F.now)
        XCTAssertEqual(changes.newAccounts.map(\.name), ["Fidelity 401k", "Kids fund"], "only these are added by default")
        XCTAssertEqual(p.newAccounts.count, 7, "the others are listed, off")
        XCTAssertFalse(ValuesImportPlan.looksLikeBankOrLoan("Health Savings HSA"))
        XCTAssertFalse(ValuesImportPlan.looksLikeBankOrLoan("Schwab Brokerage Cash"))
        XCTAssertTrue(ValuesImportPlan.looksLikeBankOrLoan("Car loan"))
    }

    func testTotalsAreListedAndOffByDefault() throws {
        let table = try F.table("values-wide-by-account.csv")
        let l = ImportLayout(signature: "", kind: .valuesByAccount, labelColumn: 0)
        let series = WideSheet.series(table, layout: l)
        XCTAssertEqual(series.map(\.name), ["Fidelity 401k", "Vanguard IRA", "Robinhood", "Total"])
        XCTAssertEqual(series.map(\.isTotal), [false, false, false, true])
        XCTAssertEqual(series.map(\.valueCount), [2, 3, 2, 3])
        XCTAssertEqual(WideSheet.defaultSkipped(table, layout: l), ["Total"])
        let (_, withTotal) = try values("values-wide-by-account.csv", skipped: [])
        XCTAssertEqual(withTotal.rows.filter { $0.accountName == "Total" }.count, 3, "listed: the user may switch it on")
        let (_, byDate) = try values("values-wide-by-date.csv")
        XCTAssertFalse(byDate.rows.contains { $0.accountName == "Net worth" })
        XCTAssertTrue(WideSheet.isTotal("Net Worth"))
        XCTAssertTrue(WideSheet.isTotal("Total assets"))
        XCTAssertFalse(WideSheet.isTotal("Totally Fine Brokerage"))
    }

    /// A wide sheet plans exactly like its long form (`date,account,value`): the values rules are unchanged.
    func testWideSheetPlansLikeItsLongForm() throws {
        let (_, wide) = try values("values-wide-by-account.csv")
        let (_, byDate) = try values("values-wide-by-date.csv")
        let long = ValuesCSV.parse(text: String(decoding: try F.data("values-wide-long.csv"), as: UTF8.self), preset: .native,
                                   calendar: F.calendar, now: F.now)
        let fidelity = Account(name: "Fidelity 401k", type: .investment, investmentKindRaw: "retirement401k")
        let mine = Valuation(accountId: fidelity.id, date: F.day(2025, 2, 28), value: 53000)
        func shape(_ f: ValuesFile) -> [String] {
            let p = ValuesImportPlan.make(file: f, accounts: [fidelity], valuations: [mine], holdings: [], calendar: F.calendar)
            return p.additions.map { "\($0.accountName)|\($0.day)|\($0.value)|\($0.accountId?.uuidString ?? "new")" }.sorted()
                + p.differences.map { "diff|\($0.accountName)|\($0.fileValue)" } + p.newAccounts.map { "new|\($0.name)|\($0.valueCount)" }.sorted()
                + ["same \(p.alreadyThere)"]
        }
        XCTAssertEqual(shape(wide), shape(long))
        XCTAssertEqual(shape(byDate), shape(long))
        let p = ValuesImportPlan.make(file: wide, accounts: [fidelity], valuations: [mine], holdings: [], calendar: F.calendar)
        XCTAssertEqual(p.differences.count, 1, "a differing value of yours: Keep yours by default (GR-14)")
        XCTAssertEqual(p.changes(accounts: [fidelity], calendar: F.calendar, now: F.now).updates, [], "never replaced unless chosen")
    }

    func testDatesInAnyFormatAndAsHeaderText() throws {
        // ISO, month names, day-first proven by the column.
        let iso = F.table(text: "Date,Brokerage\n2025-01-31,10\n2025-02-28,11\n")
        let dayFirst = F.table(text: "Date;Brokerage\n31/01/2025;10,50\n28/02/2025;11\n")
        let names = F.table(text: "Account,Jan 31 2025,28-Feb-2025\nBrokerage,10,11\n")
        for t in [iso, dayFirst, names] {
            let shape = try XCTUnwrap(WideSheet.detect(t, calendar: F.calendar, now: F.now))
            var l = ImportLayout(signature: "", kind: shape.kind, labelColumn: shape.labelColumn)
            l.dateOrder = ImportLayout.decidedOrder(t, layout: l)
            l.decimalMark = ImportLayout.decidedMark(t, layout: l)
            let f = WideSheet.values(t, layout: l, calendar: F.calendar, now: F.now)
            XCTAssertEqual(f.rows.map(\.day), [F.day(2025, 1, 31), F.day(2025, 2, 28)], t.text)
        }
        XCTAssertEqual(WideSheet.values(dayFirst, layout: {
            var l = ImportLayout(signature: "", kind: .valuesByAccount, labelColumn: 0)
            l.dateOrder = .dayFirst
            l.decimalMark = ImportLayout.decidedMark(dayFirst, layout: l)
            return l
        }(), calendar: F.calendar, now: F.now).rows.first?.value, Decimal(string: "10.5"))
        // Ambiguous header dates ask (never a guess); a future date is listed.
        let ambiguous = F.table(text: "Account,03/04/2025,05/06/2025\nBrokerage,10,11\n")
        let l = ImportLayout(signature: "", kind: .valuesByDate, labelColumn: 0)
        XCTAssertEqual(ImportLayout.dateDecision(ambiguous, layout: l), .ask(example: "03/04/2025"))
        let future = F.table(text: "Date,Brokerage\n2025-01-31,10\n2027-01-31,11\n")
        let ff = WideSheet.values(future, layout: ImportLayout(signature: "", kind: .valuesByAccount, labelColumn: 0),
                                  calendar: F.calendar, now: F.now)
        XCTAssertEqual(ff.rows.count, 1)
        XCTAssertEqual(ff.skipped.map(\.reason), ["The date 2027-01-31 is in the future"])
    }
}

/// IMP-GR-9 for the I2 readers: delimiter detection, mapping suggestions, mapped parsing, wide sheets,
/// date / decimal decisions — 1,000 seeded inputs, no crash, within a time bound.
final class ImportI2FuzzTests: XCTestCase {
    func testI2ParsersNeverCrashOrHang() throws {
        let seeds = try ["credit-union.csv", "credit-union-debit-credit.csv", "semicolon-decimal-comma.csv",
                         "values-wide-by-account.csv", "values-wide-by-date.csv", "day-first-ambiguous.csv"].map { [UInt8](try F.data($0)) }
        let alphabet = Array("\",\r\n;\t-$()0123456789./ abcxyzé€’Jan,".utf8)
        var rng = ImportFuzzAndPerformanceTests.LCG(state: 20261020)
        let start = Date()
        var readable = 0
        for i in 0..<1000 {
            var bytes: [UInt8]
            if i % 4 == 3 {
                bytes = (0..<rng.int(400)).map { _ in alphabet[rng.int(alphabet.count)] }
            } else {
                bytes = seeds[rng.int(seeds.count)]
                for _ in 0..<(1 + rng.int(12)) where !bytes.isEmpty {
                    let at = rng.int(bytes.count)
                    switch rng.int(4) {
                    case 0: bytes[at] = UInt8(truncatingIfNeeded: rng.next())
                    case 1: bytes.insert(alphabet[rng.int(alphabet.count)], at: at)
                    case 2: bytes.remove(at: at)
                    default: bytes = Array(bytes.prefix(at))
                    }
                }
            }
            guard case let .success(table) = ImportReader.read(Data(bytes), fileName: "fuzz.csv") else { continue }
            readable += 1
            var l = ImportLayout.suggest(for: table, calendar: F.calendar, now: F.now)
            l.purchases = i % 2 == 0 ? .negative : .positive
            l.dateOrder = l.dateOrder ?? (i % 3 == 0 ? .dayFirst : .monthFirst)
            _ = ImportLayout.dateDecision(table, layout: l)
            let p = plan(table, l)
            XCTAssertTrue(p.transactions.allSatisfy { $0.amount > 0 })
            if let shape = WideSheet.detect(table, calendar: F.calendar, now: F.now) {
                let wl = ImportLayout(signature: "", kind: shape.kind, labelColumn: shape.labelColumn)
                let f = WideSheet.values(table, layout: wl, calendar: F.calendar, now: F.now)
                XCTAssertTrue(f.rows.allSatisfy { $0.value >= 0 })
            }
            // Any column may be the label of a values sheet the user chose.
            for kind in [ImportLayoutKind.valuesByAccount, .valuesByDate] {
                _ = WideSheet.values(table, layout: ImportLayout(signature: "", kind: kind, labelColumn: rng.int(4)),
                                     calendar: F.calendar, now: F.now)
            }
        }
        XCTAssertGreaterThan(readable, 100)
        XCTAssertLessThan(Date().timeIntervalSince(start), 60, "1,000 inputs within the time bound")
    }
}
