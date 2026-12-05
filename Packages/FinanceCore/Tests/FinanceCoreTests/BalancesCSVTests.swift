import XCTest
@testable import FinanceCore

/// Balances CSV export (A2 follow-up): balance updates in their own file, never values.
final class BalancesCSVTests: XCTestCase {
    private let cal = TestSupport.calendar
    private func dec(_ s: String) -> Decimal { TestSupport.dec(s) }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestSupport.date(y, m, d, 12) }

    private let brokerage = Account(name: "Brokerage", type: .investment, sortOrder: 1, investmentKindRaw: "brokerage")
    private let checking = Account(name: "Checking", type: .checking, sortOrder: 0)
    private let card = Account(name: "Visa, \"Gold\"", type: .creditCard, sortOrder: 2)

    func testExportHasOnlyBalanceFamilyOldestFirstWithStoredSignAndSource() {
        let vs = [Valuation(accountId: card.id, date: day(2026, 10, 22), value: dec("-803.10"), note: "statement",
                            sourceRaw: Valuation.balanceSource),
                  Valuation(accountId: checking.id, date: day(2026, 10, 22), value: dec("4512.20"),
                            sourceRaw: Valuation.balanceScreenshotSource),
                  Valuation(accountId: checking.id, date: day(2026, 9, 1), value: dec("-42.1"), note: "line1\nline2",
                            sourceRaw: Valuation.balanceSource),
                  // A newer build's balance-family source is exported verbatim.
                  Valuation(accountId: card.id, date: day(2026, 10, 30), value: 25, sourceRaw: "balancesFile"),
                  // Values (also a screenshot value) never appear.
                  Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: 1000),
                  Valuation(accountId: brokerage.id, date: day(2026, 10, 1), value: 900,
                            sourceRaw: Valuation.valueScreenshotSource)]
        let csv = BalancesCSV.export(valuations: vs, accounts: [brokerage, checking, card], calendar: cal)
        XCTAssertEqual(csv, "date,account,balance_update,source,note\r\n"
                       + "2026-09-01,Checking,-42.1,balance,\"line1\nline2\"\r\n"
                       + "2026-10-22,Checking,4512.2,balanceScreenshot,\r\n"
                       + "2026-10-22,\"Visa, \"\"Gold\"\"\",-803.1,balance,statement\r\n"
                       + "2026-10-30,\"Visa, \"\"Gold\"\"\",25,balancesFile,\r\n")
        XCTAssertEqual(BalancesCSV.count(vs), 4)
    }

    func testEmptyExportIsTheHeaderOnly() {
        XCTAssertEqual(CSVCodec.decode(BalancesCSV.export(valuations: [], accounts: [], calendar: cal)), [BalancesCSV.header])
    }

    /// The file is never read back as investment values (ACC-GR-17): no values or Monarch-balances
    /// match (an unknown layout — the user would have to map it themselves).
    func testExportIsNotDetectedAsAValuesFile() throws {
        let csv = BalancesCSV.export(valuations: [Valuation(accountId: checking.id, date: day(2026, 10, 1), value: 10,
                                                            sourceRaw: Valuation.balanceSource)],
                                     accounts: [checking], calendar: cal)
        guard case let .success((_, decision)) = ImportDetector.detect(data: Data(csv.utf8), fileName: "finance-balances-2026-10-01.csv") else {
            return XCTFail("the file reads")
        }
        if case let .use(kind) = decision {
            XCTFail("detected as \(kind)")
        } else if case let .ask(candidates) = decision {
            for c in candidates {
                if case .values = c.kind { XCTFail("offered as values: \(c.kind)") }
            }
        }
    }
}
