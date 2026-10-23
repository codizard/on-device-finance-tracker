import XCTest
@testable import FinanceCore

final class BalancesTests: XCTestCase {
    let checking = Account(name: "Checking", type: .checking, openingBalance: TestSupport.dec("1000"))
    let savings = Account(name: "Savings", type: .savings, openingBalance: TestSupport.dec("500"))
    let card = Account(name: "Card", type: .creditCard, openingBalance: 0)

    private func tx(_ type: TransactionType, _ amount: String, _ account: Account, to: Account? = nil,
                    on date: Date = TestSupport.date(2026, 10, 5)) -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: type,
                    categoryId: type == .transfer ? nil : UUID(), accountId: account.id, toAccountId: to?.id)
    }

    func testAccountBalanceFormula() {
        let txs = [tx(.income, "250.50", checking), tx(.expense, "100.25", checking), tx(.expense, "5", savings)]
        XCTAssertEqual(Balances.balance(of: checking, transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("1150.25"))
        XCTAssertEqual(Balances.balance(of: savings, transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("495"))
    }

    func testTransferMovesBalanceAndPreservesNetWorth() {
        let txs = [tx(.transfer, "300", checking, to: savings)]
        XCTAssertEqual(Balances.balance(of: checking, transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("700"))
        XCTAssertEqual(Balances.balance(of: savings, transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("800"))
        XCTAssertEqual(Balances.netWorth(accounts: [checking, savings], transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("1500"))
    }

    func testTransfersExcludedFromMonthSummary() {
        let txs = [tx(.income, "2000", checking), tx(.expense, "120.10", card),
                   tx(.transfer, "500", checking, to: savings), tx(.transfer, "120.10", checking, to: card)]
        let s = Balances.monthSummary(transactions: txs, month: TestSupport.date(2026, 10, 1), calendar: TestSupport.calendar)
        XCTAssertEqual(s.income, TestSupport.dec("2000"))
        XCTAssertEqual(s.expense, TestSupport.dec("120.10"))
        XCTAssertEqual(s.net, TestSupport.dec("1879.90"))
    }

    func testMonthSummaryBoundaries() {
        let txs = [tx(.expense, "1", checking, on: TestSupport.date(2026, 9, 30, 23)),
                   tx(.expense, "2", checking, on: TestSupport.date(2026, 10, 1, 0)),
                   tx(.expense, "4", checking, on: TestSupport.date(2026, 10, 31, 23)),
                   tx(.expense, "8", checking, on: TestSupport.date(2026, 11, 1, 0))]
        let s = Balances.monthSummary(transactions: txs, month: TestSupport.date(2026, 10, 15), calendar: TestSupport.calendar)
        XCTAssertEqual(s.expense, 6)
        XCTAssertEqual(s.income, 0)
    }

    func testCreditCardNegativeBalanceIsOwedAndPaymentReducesIt() {
        var txs = [tx(.expense, "450.75", card), tx(.expense, "49.25", card)]
        XCTAssertEqual(Balances.balance(of: card, transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("-500"))
        txs.append(tx(.transfer, "200", checking, to: card))
        XCTAssertEqual(Balances.balance(of: card, transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("-300"))
        XCTAssertEqual(Balances.netWorth(accounts: [checking, card], transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("500"))
    }

    func testNetWorthExcludesArchivedAccounts() {
        var old = Account(name: "Old", type: .cash, openingBalance: TestSupport.dec("9999"))
        old.isArchived = true
        let txs = [tx(.income, "1", old), tx(.transfer, "100", old, to: checking)]
        // The transfer still credits checking even though the source is archived.
        XCTAssertEqual(Balances.netWorth(accounts: [checking, savings, old], transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("1600"))
    }

    func testBalancesMapMatchesSingleBalance() {
        let txs = [tx(.income, "10", checking), tx(.transfer, "3", checking, to: savings), tx(.expense, "7", card)]
        let map = Balances.balances(accounts: [checking, savings, card], transactions: txs, valuations: [], calendar: TestSupport.calendar)
        for a in [checking, savings, card] {
            XCTAssertEqual(map[a.id], Balances.balance(of: a, transactions: txs, valuations: [], calendar: TestSupport.calendar))
        }
    }

    func testAsOfExcludesFutureTransactions() {
        let txs = [tx(.expense, "10", checking, on: TestSupport.date(2026, 10, 1)),
                   tx(.expense, "20", checking, on: TestSupport.date(2026, 10, 20))]
        XCTAssertEqual(Balances.balance(of: checking, transactions: txs, valuations: [], calendar: TestSupport.calendar, asOf: TestSupport.date(2026, 10, 5)), TestSupport.dec("990"))
    }

    func testDecimalPrecision() {
        let txs = [tx(.expense, "0.1", checking), tx(.expense, "0.2", checking)]
        let s = Balances.monthSummary(transactions: txs, month: TestSupport.date(2026, 10, 1), calendar: TestSupport.calendar)
        XCTAssertEqual(s.expense, TestSupport.dec("0.3"))
        XCTAssertEqual(Balances.balance(of: checking, transactions: txs, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("999.7"))
        var many: [Transaction] = []
        for _ in 0..<1000 { many.append(tx(.income, "0.01", savings)) }
        XCTAssertEqual(Balances.balance(of: savings, transactions: many, valuations: [], calendar: TestSupport.calendar), TestSupport.dec("510"))
    }

    func testDomainCodableRoundTrip() throws {
        let t = Transaction(date: TestSupport.date(2026, 10, 5), amount: TestSupport.dec("24.82"), type: .expense,
                            categoryId: UUID(), merchant: "Café", accountId: checking.id, notes: "n",
                            receipt: ReceiptAttachment(fileName: "a.jpg", createdAt: TestSupport.date(2026, 10, 5), ocrText: "TOTAL 24.82"),
                            tags: ["x", "y"], createdAt: TestSupport.date(2026, 10, 5))
        let data = try JSONEncoder().encode(t)
        XCTAssertEqual(try JSONDecoder().decode(Transaction.self, from: data), t)
    }
}
