import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// ALERT1 guardrails: an alert writes at most ONE transaction and only into To review; a duplicate
/// delivery, the opt-in off, a held data-operation gate and non-transaction alerts write nothing.
@MainActor
final class BankAlertServiceTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private var defaults: UserDefaults!
    private var suiteName = ""
    private var checking: AccountRecord!
    private var card: AccountRecord!

    override func setUp() async throws {
        container = try PersistenceController.makeInMemoryContainer()
        suiteName = "BankAlertServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.set(true, forKey: BankAlertService.enabledKey)
        checking = AccountRecord(name: "Checking", typeRaw: AccountType.checking.rawValue, sortOrder: 0)
        card = AccountRecord(name: "Chase card …1234", typeRaw: AccountType.creditCard.rawValue, sortOrder: 1,
                             institution: "Chase")
        context.insert(checking)
        context.insert(card)
        try context.save()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        container = nil
    }

    private var now: Date { Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 10))! }

    private func text(_ message: String, sender: String? = nil, gate: DataOperationGate = DataOperationGate(),
                      at date: Date? = nil) -> String {
        BankAlertService.receiveText(message, sender: sender, now: date ?? now, defaults: defaults, gate: gate) { container }
    }

    private func transactions() throws -> [TransactionRecord] {
        try context.fetch(FetchDescriptor<TransactionRecord>())
    }

    func testAlertsWriteOnlyNeedsReviewTransactions() throws {
        XCTAssertEqual(text("Chase: You made a $12.50 transaction with BLUE BOTTLE on card ending in 1234."),
                       "Added $12.50 at Blue Bottle to To review.")
        XCTAssertEqual(BankAlertService.receiveWallet(merchant: "Joe's Pizza", amount: "$8.40", card: "Apple Card", name: nil,
                                                      now: now, defaults: defaults, gate: DataOperationGate()) { container },
                       "Added $8.40 at Joe's Pizza to To review.")
        // The paste sheet's path (preview → commit) too.
        guard case .add(let plan) = BankAlertService.preview(text: "BofA: A deposit of $1,250.00 was made to your account.",
                                                             sender: nil, source: .paste, now: now, context: context,
                                                             defaults: defaults) else { return XCTFail("no plan") }
        XCTAssertEqual(BankAlertService.commit(plan, context: context, defaults: defaults, gate: DataOperationGate(), now: now),
                       "Added $1,250.00 to To review.")

        let saved = try transactions().sorted { $0.amount < $1.amount }
        XCTAssertEqual(saved.count, 3)
        XCTAssertTrue(saved.allSatisfy(\.needsReview), "an alert never writes a final transaction")
        XCTAssertEqual(saved.map(\.amount), [Decimal(string: "8.40")!, Decimal(string: "12.50")!, 1250])
        XCTAssertEqual(saved.map(\.tags), [["from-wallet"], ["from-bank-text"], ["from-bank-alert"]])
        XCTAssertEqual(saved.map(\.transactionType), [.expense, .expense, .income])
        XCTAssertEqual(saved[1].accountId, card.id, "last 4 in the account's name")
        XCTAssertTrue(saved.allSatisfy { $0.notes.isEmpty && $0.receiptOCRText == nil }, "the alert text is never stored")
    }

    func testDuplicateDeliveryWritesNothing() throws {
        let alert = "Citi Alert: A $23.45 transaction was made at TARGET on card ending in 7788."
        XCTAssertTrue(text(alert).hasPrefix("Added"))
        XCTAssertEqual(text("  citi alert:  a $23.45 TRANSACTION was made at target on card ending in 7788. "),
                       BankAlertService.alreadyAddedMessage)
        XCTAssertEqual(try transactions().count, 1)
        // Discarded in To review, then delivered again: still nothing.
        context.delete(try XCTUnwrap(transactions().first))
        try context.save()
        XCTAssertEqual(text(alert), BankAlertService.alreadyAddedMessage)
        XCTAssertEqual(try transactions().count, 0)
        // The same words on another day is another purchase.
        XCTAssertTrue(text(alert, at: now.addingTimeInterval(86_400)).hasPrefix("Added"))
        // Wallet: the same run twice in a minute adds one.
        for _ in 0..<2 {
            _ = BankAlertService.receiveWallet(merchant: "Cafe", amount: "4.00", card: "Apple Card", name: nil, now: now,
                                               defaults: defaults, gate: DataOperationGate()) { container }
        }
        XCTAssertEqual(try transactions().count, 2)
    }

    func testOffWritesNothing() throws {
        defaults.set(false, forKey: BankAlertService.enabledKey)
        XCTAssertEqual(text("Purchase of $5.00 at Cafe"), BankAlertService.offMessage)
        XCTAssertEqual(BankAlertService.receiveWallet(merchant: "Cafe", amount: "$5", card: nil, name: nil, now: now,
                                                      defaults: defaults, gate: DataOperationGate()) { container },
                       BankAlertService.offMessage)
        defaults.removeObject(forKey: BankAlertService.enabledKey)
        XCTAssertEqual(text("Purchase of $5.00 at Cafe"), BankAlertService.offMessage, "never turned on = off")
        XCTAssertEqual(try transactions().count, 0)
        XCTAssertTrue(BankAlertService.log(defaults).isEmpty)
    }

    func testNonTransactionAlertsWriteNothing() throws {
        let alerts = [
            "BofA: Your Online Banking verification code is 123456. Never share it.",
            "Wells Fargo: Your available balance in account XXXX1234 is $1,234.56 as of 11/07.",
            "Chase: A $250.00 transaction at BEST BUY was declined.",
            "Capital One: Your statement is ready.",
            "BofA: New sign-in to your account from a new device.",
            "Chase: Your credit card payment of $35.00 is due on 11/15.",
        ]
        for alert in alerts { XCTAssertEqual(text(alert), BankAlertService.notTransactionMessage, alert) }
        XCTAssertEqual(text("Purchase at Cafe of 12.50"), BankAlertService.noAmountMessage)
        XCTAssertEqual(try transactions().count, 0)
        XCTAssertTrue(BankAlertService.log(defaults).isEmpty)
    }

    func testHeldGateAndNewerStoreWriteNothing() throws {
        let gate = DataOperationGate()
        let hold = gate.begin()
        XCTAssertEqual(text("Purchase of $5.00 at Cafe", gate: gate), BankAlertService.busyMessage)
        guard case .add(let plan) = BankAlertService.preview(text: "Purchase of $5.00 at Cafe", sender: nil, source: .paste,
                                                             now: now, context: context, defaults: defaults)
        else { return XCTFail("no plan") }
        XCTAssertEqual(BankAlertService.commit(plan, context: context, defaults: defaults, gate: gate, now: now),
                       BankAlertService.busyMessage)
        hold.end()
        let refused = BankAlertService.receiveText("Purchase of $5.00 at Cafe", sender: nil, now: now, defaults: defaults,
                                                   gate: DataOperationGate()) {
            throw StoreOpenError.writtenByNewerVersion(found: 99, supported: 1)
        }
        XCTAssertEqual(refused, QuickExpenseLogger.newerStoreMessage)
        XCTAssertEqual(try transactions().count, 0)
    }

    /// Guardrails review (ALERT1 side writes): an alert reads the settings row without creating one,
    /// and writes its one row in its own context — the app's unrelated unsaved edits stay unsaved.
    func testAlertCreatesNoSettingsRowAndSavesNoUnrelatedEdits() throws {
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AppSettingsRecord>()), 0, "the store starts without settings")
        // Unrelated unsaved edits in the main context (e.g. a form the user hasn't saved yet).
        checking.name = "Checking (editing)"
        context.insert(CategoryRecord(name: "Unsaved category"))
        XCTAssertTrue(context.hasChanges)

        // No last-4 match → the default-account path (reads the settings row) — and the intents' path.
        XCTAssertEqual(text("Purchase of $5.00 at Cafe"), "Added $5.00 at Cafe to To review.")
        // …and the paste sheet's path (commit with the shared main context).
        guard case .add(let plan) = BankAlertService.preview(text: "Purchase of $7.00 at Deli", sender: nil, source: .paste,
                                                             now: now, context: context, defaults: defaults)
        else { return XCTFail("no plan") }
        XCTAssertEqual(BankAlertService.commit(plan, context: context, defaults: defaults, gate: DataOperationGate(), now: now),
                       "Added $7.00 at Deli to To review.")

        let fresh = ModelContext(container)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<AppSettingsRecord>()), 0, "no settings row created")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<AppSettingsRecord>()), 0, "none inserted unsaved either")
        let saved = try fresh.fetch(FetchDescriptor<TransactionRecord>())
        XCTAssertEqual(saved.count, 2, "each alert's one row is saved")
        XCTAssertTrue(saved.allSatisfy(\.needsReview))
        XCTAssertEqual(try fresh.fetch(FetchDescriptor<AccountRecord>()).first { $0.id == checking.id }?.name, "Checking",
                       "the unsaved rename is not saved by an alert")
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<CategoryRecord>()), 0, "the unsaved insert is not saved by an alert")
        XCTAssertTrue(context.hasChanges, "the app's own edits are still pending in its context")
        XCTAssertEqual(checking.name, "Checking (editing)")
    }

    func testAccountChoiceLearnedAndDefaultFlagged() throws {
        // No last-4 match: the default account, flagged for the card.
        _ = text("Wells Fargo: Purchase of $9.00 at SAFEWAY with card ...4321", sender: "Wells Fargo")
        let first = try XCTUnwrap(transactions().first)
        XCTAssertEqual(first.accountId, checking.id)
        let entry = try XCTUnwrap(BankAlertService.entry(for: first.id, defaults: defaults))
        XCTAssertTrue(entry.accountGuessed)
        XCTAssertEqual(entry.sourceKey, "last4:4321")
        // The user moves it to the card in To review → remembered for …4321.
        first.apply { $0.accountId = card.id }
        try context.save()
        BankAlertService.learnAccount(recordId: first.id, accountId: card.id, defaults: defaults)
        XCTAssertEqual(BankAlertService.rememberedAccountCount(defaults), 1)
        _ = text("Wells Fargo: Purchase of $3.00 at CVS with card ...4321")
        let second = try XCTUnwrap(transactions().first { $0.id != first.id })
        XCTAssertEqual(second.accountId, card.id)
        XCTAssertEqual(BankAlertService.entry(for: second.id, defaults: defaults)?.accountGuessed, false)
        // Forget: back to the default.
        BankAlertService.forgetAccounts(defaults)
        XCTAssertEqual(BankAlertService.rememberedAccountCount(defaults), 0)
    }

    /// Follow-up: BULK1's bulk "Account…" on alert rows teaches the account memory like a single edit
    /// in To review; a row without an alert tag and a non-account bulk change teach nothing.
    func testBulkAccountChangeTeachesAlertAccounts() throws {
        _ = text("Wells Fargo: Purchase of $9.00 at SAFEWAY with card ...4321", sender: "Wells Fargo")
        _ = text("Wells Fargo: Purchase of $4.00 at PEETS with card ...9876", sender: "Wells Fargo", at: now.addingTimeInterval(60))
        let rows = try transactions()
        XCTAssertEqual(rows.count, 2)
        let tagged = try XCTUnwrap(rows.first { $0.merchant.localizedCaseInsensitiveContains("safeway") })
        let untagged = try XCTUnwrap(rows.first { $0.merchant.localizedCaseInsensitiveContains("peets") })
        XCTAssertEqual(tagged.accountId, checking.id)
        untagged.apply { $0.tags = $0.tags.filter { tag in BankAlertService.Source.of([tag]) == nil } }
        let typed = TransactionRecord(FinanceCore.Transaction(date: now, amount: 2, type: .expense, merchant: "Kiosk",
                                                              accountId: checking.id))
        context.insert(typed)
        try context.save()

        // A category change teaches nothing.
        let all = try transactions()
        try TransactionEditing.applyBatch(BulkEdit.plan(.category(nil), for: all.toDomain()), records: all, in: context,
                                          now: now.addingTimeInterval(120), alertDefaults: defaults)
        XCTAssertEqual(BankAlertService.rememberedAccountCount(defaults), 0)

        // Account… → the card: only the tagged alert row's card (…4321) is remembered.
        let plan = BulkEdit.plan(.account(card.id), for: all.toDomain())
        XCTAssertEqual(plan.rows.count, 3)
        try TransactionEditing.applyBatch(plan, records: all, in: context, now: now.addingTimeInterval(180), alertDefaults: defaults)
        XCTAssertEqual(BankAlertService.rememberedAccountCount(defaults), 1)
        XCTAssertEqual(BankAlertService.entry(for: tagged.id, defaults: defaults)?.accountGuessed, false)
        XCTAssertEqual(BankAlertService.entry(for: untagged.id, defaults: defaults)?.accountId, checking.id, "untagged: not learned")
        _ = text("Wells Fargo: Purchase of $3.00 at CVS with card ...4321", at: now.addingTimeInterval(240))
        let next = try XCTUnwrap(transactions().first { $0.merchant.localizedCaseInsensitiveContains("cvs") })
        XCTAssertEqual(next.accountId, card.id, "the next alert for …4321 goes to the card, as after a single edit")
    }

    /// Guardrails review (BULK1 undo vs learned alert account): undoing a bulk Account change puts the
    /// account memory it taught back — the earlier remembered account, and the log entry's account.
    func testUndoOfBulkAccountChangeRestoresTheLearnedAccount() throws {
        let savings = AccountRecord(name: "Savings", typeRaw: AccountType.savings.rawValue, sortOrder: 2)
        context.insert(savings)
        try context.save()
        // …4321 already remembered → the card (a single edit in To review).
        _ = text("Wells Fargo: Purchase of $9.00 at SAFEWAY with card ...4321", sender: "Wells Fargo")
        let first = try XCTUnwrap(transactions().first)
        first.apply { $0.accountId = card.id }
        try context.save()
        BankAlertService.learnAccount(recordId: first.id, accountId: card.id, defaults: defaults)
        let mapBefore = defaults.dictionary(forKey: BankAlertService.learnedAccountsKey) as? [String: String]
        XCTAssertEqual(mapBefore?["last4:4321"], card.id.uuidString)
        let entryBefore = try XCTUnwrap(BankAlertService.entry(for: first.id, defaults: defaults))

        // Bulk Account… → Savings teaches …4321 → Savings; Undo puts the card back.
        let all = try transactions()
        let undo = try TransactionEditing.applyBatch(BulkEdit.plan(.account(savings.id), for: all.toDomain()), records: all,
                                                     in: context, now: now.addingTimeInterval(60), alertDefaults: defaults)
        XCTAssertEqual((defaults.dictionary(forKey: BankAlertService.learnedAccountsKey) as? [String: String])?["last4:4321"],
                       savings.id.uuidString)
        XCTAssertEqual(BankAlertService.entry(for: first.id, defaults: defaults)?.accountId, savings.id)
        let result = try TransactionEditing.undoBatch(undo, records: try transactions(), in: context, alertDefaults: defaults)
        XCTAssertEqual(result.restored, 1)
        XCTAssertEqual(defaults.dictionary(forKey: BankAlertService.learnedAccountsKey) as? [String: String], mapBefore,
                       "the earlier remembered account is back")
        XCTAssertEqual(BankAlertService.entry(for: first.id, defaults: defaults), entryBefore)
        _ = text("Wells Fargo: Purchase of $3.00 at CVS with card ...4321", at: now.addingTimeInterval(120))
        XCTAssertEqual(try XCTUnwrap(transactions().first { $0.merchant.localizedCaseInsensitiveContains("cvs") }).accountId, card.id,
                       "the next alert goes where it went before the undone change")

        // A key the change created (nothing remembered before) is removed again by Undo.
        BankAlertService.forgetAccounts(defaults)
        let rows = try transactions()
        let second = try TransactionEditing.applyBatch(BulkEdit.plan(.account(savings.id), for: rows.toDomain()), records: rows,
                                                       in: context, now: now.addingTimeInterval(180), alertDefaults: defaults)
        XCTAssertEqual(BankAlertService.rememberedAccountCount(defaults), 1)
        try TransactionEditing.undoBatch(second, records: try transactions(), in: context, alertDefaults: defaults)
        XCTAssertEqual(BankAlertService.rememberedAccountCount(defaults), 0)
    }

    func testMatchingTransactionStillAddedAndMarked() throws {
        let food = CategoryRecord(name: "Coffee")
        context.insert(food)
        context.insert(TransactionRecord(FinanceCore.Transaction(date: now.addingTimeInterval(-86_400), amount: 12.5, type: .expense,
                                                                 categoryId: food.id, merchant: "Blue Bottle Coffee",
                                                                 accountId: checking.id)))
        try context.save()
        let line = text("Apple Card: $12.50 at Blue Bottle")
        XCTAssertEqual(line, "Added $12.50 at Blue Bottle to To review." + BankAlertService.duplicateSuffix)
        XCTAssertEqual(try transactions().filter(\.needsReview).count, 1)
        XCTAssertEqual(try transactions().count, 2, "still added, to be discarded by the user")
        // The merchant's own history suggests its category.
        _ = text("Apple Card: $3.10 at Blue Bottle Coffee")
        XCTAssertEqual(try transactions().first { $0.amount == Decimal(string: "3.10") }?.categoryId, food.id)
    }
}
