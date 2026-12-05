import XCTest
@testable import FinanceCore

final class PortfolioImportAndSampleTests: XCTestCase {
    func testAccountGuessFromName() {
        func g(_ n: String) -> String {
            let r = TransactionCSV.guessAccount(n)
            return "\(r.type.rawValue)/\(r.kind?.rawValue ?? "-")"
        }
        XCTAssertEqual(g("Fidelity 401(k)"), "investment/retirement401k")
        XCTAssertEqual(g("TIAA 403b"), "investment/retirement401k")
        XCTAssertEqual(g("Vanguard Roth IRA"), "investment/rothIRA")
        XCTAssertEqual(g("Rollover IRA"), "investment/ira")
        XCTAssertEqual(g("HSA Bank"), "investment/hsa")
        XCTAssertEqual(g("NY 529"), "investment/plan529")
        XCTAssertEqual(g("Coinbase"), "investment/crypto")
        XCTAssertEqual(g("Schwab Brokerage"), "investment/brokerage")
        XCTAssertEqual(g("Investments"), "investment/-")
        // Unchanged guesses; whole words only for the short new ones.
        XCTAssertEqual(g("Chase Checking"), "checking/-")
        XCTAssertEqual(g("Amex Card"), "creditCard/-")
        XCTAssertEqual(g("Marshalls"), "other/-")
        XCTAssertEqual(g("Wallet"), "cash/-")
    }

    func testSampleInvestmentsAreDeterministicAndConsistent() {
        let cal = TestSupport.calendar
        let asOf = TestSupport.date(2026, 10, 12, 15)
        let a = SampleData.generate(asOf: asOf, calendar: cal, categories: [])
        let b = SampleData.generate(asOf: asOf, calendar: cal, categories: [])
        XCTAssertEqual(a.valuations, b.valuations)
        let brokerage = a.accounts.first { $0.name == "Brokerage" }!
        let retirement = a.accounts.first { $0.name == "401(k)" }!
        let bv = a.valuations.filter { $0.accountId == brokerage.id }
        XCTAssertEqual(bv.count, 6)   // the start + 5 month ends
        XCTAssertEqual(a.valuations.filter { $0.accountId == retirement.id }.count, 6)
        XCTAssertTrue(a.valuations.filter { $0.family == .value }
            .allSatisfy { $0.value >= 0 && $0.date <= asOf && Valuation.normalize($0.value) == $0.value })
        XCTAssertTrue(a.valuations.allSatisfy { $0.date <= asOf && Valuation.normalize($0.value) == $0.value })
        // A monthly $300 transfer into the brokerage; nothing logged into the 401(k).
        let into = a.transactions.filter { $0.toAccountId == brokerage.id }
        XCTAssertEqual(into.count, 6)
        XCTAssertTrue(into.allSatisfy { $0.amount == 300 && $0.type == .transfer })
        XCTAssertTrue(a.transactions.allSatisfy { $0.accountId != retirement.id && $0.toAccountId != retirement.id })
        // Brokerage: the latest value (Sep 30) + the Oct 6 transfer.
        let latest = bv.max { $0.date < $1.date }!
        XCTAssertEqual(Balances.balance(of: brokerage, transactions: a.transactions, valuations: a.valuations,
                                        calendar: cal, asOf: asOf), latest.value + 300)
    }

    /// PORT-P2-26: the Brokerage's latest value is made of 5 holdings that add up to it exactly.
    func testSampleHoldingsSumToTheLatestBrokerageValue() throws {
        let cal = TestSupport.calendar
        for asOf in [TestSupport.date(2026, 10, 12, 15), TestSupport.date(2026, 3, 1, 9), TestSupport.date(2027, 1, 31, 20)] {
            let a = SampleData.generate(asOf: asOf, calendar: cal, categories: [])
            XCTAssertEqual(a.holdings, SampleData.generate(asOf: asOf, calendar: cal, categories: []).holdings)
            let brokerage = try XCTUnwrap(a.accounts.first { $0.name == "Brokerage" })
            let latest = try XCTUnwrap(a.valuations.filter { $0.accountId == brokerage.id }.max { $0.date < $1.date })
            XCTAssertEqual(a.holdings.count, 5)
            XCTAssertTrue(a.holdings.allSatisfy { $0.valuationId == latest.id && $0.accountId == brokerage.id })
            XCTAssertEqual(a.holdings.reduce(Decimal(0)) { $0 + $1.value }, latest.value)
            XCTAssertEqual(a.holdings.map(\.symbol), ["VTI", "VXUS", "AAPL", "BND", "SPAXX"])
            XCTAssertEqual(a.holdings.map(\.kind), [.security, .security, .security, .security, .cash])
            XCTAssertGreaterThan(a.holdings[4].value, 0)
            for h in a.holdings.prefix(4) {
                XCTAssertEqual(DecimalText.canonical(h.quantityText), h.quantityText)
                XCTAssertEqual(DecimalText.canonical(h.priceText), h.priceText)
                let q = try XCTUnwrap(DecimalText.decimal(h.quantityText)), p = try XCTUnwrap(DecimalText.decimal(h.priceText))
                XCTAssertEqual(Valuation.normalize(q * p), h.value)
            }
            // The stock has fractional shares to 8 dp.
            let fraction = a.holdings[2].quantityText.split(separator: ".").last.map(String.init) ?? ""
            XCTAssertTrue(a.holdings[2].quantityText.contains("."))
            XCTAssertLessThanOrEqual(fraction.count, 8)
            XCTAssertGreaterThanOrEqual(fraction.count, 6)
        }
    }
}
