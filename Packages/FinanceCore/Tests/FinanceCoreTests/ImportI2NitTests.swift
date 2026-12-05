import XCTest
@testable import FinanceCore

/// I2 sign-off NITs (backlog): the guessed kind of a switched-off bank-looking account, one line per
/// negative column, and the current month's "last day" never a future date.
final class ImportI2NitTests: XCTestCase {
    private typealias F = ImportFixtures

    func testOffBankLookingAccountShowsNoGuessedKind() throws {
        let t = F.table(text: "Date,Chase Checking,Fidelity 401k,Kids fund\n2025-01-31,1000,52100,500\n")
        let shape = try XCTUnwrap(WideSheet.detect(t, calendar: F.calendar, now: F.now))
        let file = WideSheet.values(t, layout: ImportLayout(signature: "", kind: shape.kind, labelColumn: shape.labelColumn),
                                    calendar: F.calendar, now: F.now)
        let p = ValuesImportPlan.make(file: file, accounts: [], valuations: [], holdings: [], calendar: F.calendar)
        let byName = Dictionary(p.newAccounts.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let checking = try XCTUnwrap(byName["Chase Checking"])
        XCTAssertFalse(checking.showsGuessedKind(included: false), "off by default: no \"(Brokerage)\" claim")
        XCTAssertTrue(checking.showsGuessedKind(included: true), "switched on, it is created with that kind: say so")
        XCTAssertTrue(try XCTUnwrap(byName["Kids fund"]).showsGuessedKind(included: false), "a neutral name keeps its kind")
        XCTAssertTrue(try XCTUnwrap(byName["Fidelity 401k"]).showsGuessedKind(included: true))
    }

    func testOneLinePerNegativeColumn() throws {
        let t = F.table(text: "Date,Brokerage,Visa,IRA\n1/31/2025,10,-300,-5\n2/28/2025,11,-250.10,6\n3/31/2025,12,-99,7\n")
        let shape = try XCTUnwrap(WideSheet.detect(t, calendar: F.calendar, now: F.now))
        let f = WideSheet.values(t, layout: ImportLayout(signature: "", kind: shape.kind, labelColumn: shape.labelColumn),
                                 calendar: F.calendar, now: F.now)
        XCTAssertEqual(f.rows.map(\.value), [10, 11, 6, 12, 7])
        XCTAssertEqual(Set(f.skipped.map(\.reason)), ["Visa: 3 values can't be negative (the first: -300) — left out",
                                                      "IRA: A value can't be negative (-5)"])
        XCTAssertEqual(f.skipped.map(\.row), [2, 2], "at the first negative's line")
        // By date (one row per account): the same, one line for the account.
        let byDate = F.table(text: "Account,Jan 2025,Feb 2025\nVisa,-1,-2\nBrokerage,10,11\n")
        var l = ImportLayout(signature: "", kind: .valuesByDate, labelColumn: 0)
        l.monthDay = .lastDay
        XCTAssertEqual(WideSheet.values(byDate, layout: l, calendar: F.calendar, now: F.now).skipped.map(\.reason),
                       ["Visa: 2 values can't be negative (the first: -1) — left out"])
    }

    func testCurrentMonthsLastDayIsTodayNotAFutureDate() throws {
        // F.now is Oct 16, 2026.
        XCTAssertEqual(ImportParser.day("Oct 2026", calendar: F.calendar, now: F.now, monthDay: .lastDay), F.day(2026, 10, 16))
        XCTAssertEqual(ImportParser.day("Sep 2026", calendar: F.calendar, now: F.now, monthDay: .lastDay), F.day(2026, 9, 30))
        XCTAssertEqual(ImportParser.day("Oct 2026", calendar: F.calendar, now: F.now, monthDay: .firstDay), F.day(2026, 10, 1))
        XCTAssertEqual(ImportParser.day("Nov 2026", calendar: F.calendar, now: F.now, monthDay: .lastDay), F.day(2026, 11, 30),
                       "a later month stays in the future (and is skipped as such)")
        let sheet = F.table(text: "Month,Brokerage\nSep 2026,10\nOct 2026,11\nNov 2026,12\n")
        var l = ImportLayout(signature: "", kind: .valuesByAccount, labelColumn: 0)
        l.monthDay = .lastDay
        let f = WideSheet.values(sheet, layout: l, calendar: F.calendar, now: F.now)
        XCTAssertEqual(f.rows.map(\.day), [F.day(2026, 9, 30), F.day(2026, 10, 16)])
        XCTAssertEqual(f.skipped.map(\.reason), ["The date Nov 2026 is in the future"])
    }
}
