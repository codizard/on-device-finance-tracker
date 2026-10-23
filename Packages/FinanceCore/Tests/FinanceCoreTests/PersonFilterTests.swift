import XCTest
@testable import FinanceCore

final class PersonFilterTests: XCTestCase {
    private let mine = Account(name: "My Checking", type: .checking)
    private let hers = Account(name: "Partner Visa", type: .creditCard, owner: .partner)
    private let joint = Account(name: "Joint", type: .checking, owner: .joint)
    private var accounts: [Account] { [mine, hers, joint] }

    private func txn(_ account: Account, to: Account? = nil, type: TransactionType = .expense) -> Transaction {
        Transaction(date: TestSupport.date(2026, 10, 1), amount: 10, type: type, accountId: account.id,
                    toAccountId: to?.id)
    }

    func testAccountIds() {
        XCTAssertNil(PersonFilter.everyone.accountIds(accounts))
        XCTAssertEqual(PersonFilter.me.accountIds(accounts), [mine.id])
        XCTAssertEqual(PersonFilter.partner.accountIds(accounts), [hers.id])
    }

    func testTransactionsFollowTheirAccount() {
        let ids = PersonFilter.partner.accountIds(accounts)
        XCTAssertTrue(PersonFilter.includes(txn(hers), accountIds: ids))
        XCTAssertFalse(PersonFilter.includes(txn(mine), accountIds: ids))
        XCTAssertFalse(PersonFilter.includes(txn(joint), accountIds: ids), "joint is nobody's alone")
        XCTAssertTrue(PersonFilter.includes(txn(joint), accountIds: nil))
    }

    func testTransferShowsForEitherSide() {
        let t = txn(joint, to: hers, type: .transfer)
        XCTAssertTrue(PersonFilter.includes(t, accountIds: PersonFilter.partner.accountIds(accounts)))
        XCTAssertFalse(PersonFilter.includes(t, accountIds: PersonFilter.me.accountIds(accounts)))
    }

    func testIsHousehold() {
        XCTAssertFalse(PersonFilter.isHousehold([mine]))
        XCTAssertTrue(PersonFilter.isHousehold(accounts))
        var archived = hers
        archived.isArchived = true
        XCTAssertFalse(PersonFilter.isHousehold([mine, archived]))
    }

    func testBackupKeepsOwnerAndOldBackupsDefaultToMe() throws {
        let doc = BackupDocument(exportedAt: TestSupport.date(2026, 10, 8), accounts: accounts)
        let decoded = try BackupCodec.decode(BackupCodec.encode(doc))
        XCTAssertEqual(decoded.accounts.map(\.owner), [.me, .partner, .joint])

        let json = String(data: try BackupCodec.encode(doc), encoding: .utf8)!
            .replacingOccurrences(of: #""owner" : "partner","#, with: "")
            .replacingOccurrences(of: #","owner":"partner""#, with: "")
        XCTAssertFalse(json.contains("partner"), "test setup: the owner key was removed")
        let old = try BackupCodec.decode(Data(json.utf8))
        XCTAssertEqual(old.accounts.map(\.owner), [.me, .me, .joint], "missing owner (pre-0.3) = me")
    }
}
