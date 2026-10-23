import Foundation
import XCTest
@testable import FinanceCore

/// Shared by the import tests (I1a). A fixed "now" so no test depends on today's date.
enum ImportFixtures {
    static let calendar = TestSupport.calendar
    static let now = TestSupport.date(2026, 10, 16, 12)

    static func data(_ name: String) throws -> Data {
        let parts = name.split(separator: ".")
        let url = try XCTUnwrap(Bundle.module.url(forResource: String(parts[0]), withExtension: String(parts[1]),
                                                  subdirectory: "Fixtures/import"), "missing fixture \(name)")
        return try Data(contentsOf: url)
    }

    static func table(_ name: String) throws -> ImportTable {
        switch ImportReader.read(try data(name), fileName: name) {
        case let .success(t): return t
        case let .failure(e): XCTFail("\(name) refused: \(e)"); throw e
        }
    }

    static func table(text: String) -> ImportTable {
        guard case let .success(t) = ImportReader.read(Data(text.utf8), fileName: "x.csv") else {
            fatalError("refused: \(text.prefix(80))")
        }
        return t
    }

    static func parse(_ text: String, _ format: ImportFormat) -> ImportParseResult {
        ImportParser.parse(table(text: text), format: format, calendar: calendar, now: now)
    }

    /// Parse + default choices + plan.
    static func plan(_ text: String, _ format: ImportFormat, existing: ImportExisting = ImportExisting(accounts: [], categories: [], transactions: []),
                     flagsEveryRow: Bool? = nil, choices: ((inout ImportChoices, [ImportFileAccount]) -> Void)? = nil) -> ImportPlan {
        let parsed = parse(text, format)
        let accounts = ImportPlan.fileAccounts(rows: parsed.rows, existing: existing)
        var c = ImportPlan.defaultChoices(fileAccounts: accounts)
        choices?(&c, accounts)
        return ImportPlan.make(format: format, rows: parsed.rows, unreadable: parsed.errors, choices: c, existing: existing,
                               calendar: calendar, now: now, flagsEveryRow: flagsEveryRow)
    }

    /// What the store would hold after applying `plan` on `existing` (new accounts, categories, rows,
    /// opening balances) — for "import the same file again" tests.
    static func applied(_ plan: ImportPlan, to existing: ImportExisting) -> ImportExisting {
        var e = existing
        e.accounts += plan.newAccounts.map(\.account)
        for change in plan.openingBalanceChanges {
            if let i = e.accounts.firstIndex(where: { $0.id == change.accountId }) { e.accounts[i].openingBalance = change.to }
        }
        e.categories += plan.newCategories
        e.transactions += plan.transactions
        return e
    }

    static func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestSupport.date(y, m, d, 12) }
}
