import XCTest

/// Accounts & net worth A2 "Correct any balance" (docs/requirements/ACCOUNTS_NET_WORTH.md §7.2, §7.3,
/// §7.5; ACC-11…15, ACC-37): Update on both Dashboard cards and on the Accounts page's section
/// headers, the Update Balances sheet ("In the app", "Not in your transactions"), the account
/// detail's balance updates (delete → back to the old balance), a card's credit, AX XL and Dark.
/// Queries are scoped to the top list and scrolling uses short drags (SESSION_HANDOFF §5). Dates are
/// today's at run time (never a fixed day).
final class BalanceUpdateTests: FinanceUITestCase {
    private var today: String { Date().formatted(.dateTime.month(.abbreviated).day()) }

    private func openAccounts() {
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
    }

    /// The detail header's combined element (static text or other) containing `text`, in the list.
    private func headerLine(_ text: String) -> XCUIElement {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let asText = topList.staticTexts.containing(predicate).firstMatch
        return asText.exists ? asText : topList.otherElements.containing(predicate).firstMatch
    }

    /// Types `text` into a field: first brings it clear of the keyboard and its hide bar
    /// (`scrollListTo`), then taps it and waits up to 5 s for keyboard focus (tapping again if the
    /// first tap was lost under load) before typing — `typeText` into an unfocused field fails.
    private func type(_ text: String, into field: XCUIElement) {
        scrollListTo(field)
        field.tap()
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 5) != .completed {
            field.tap()
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 5)
        }
        field.typeText(text)
    }

    /// ACC-11 / ACC-13 from the Dashboard Accounts card: one field per non-investment account in
    /// view with "In the app" above it, the difference once typed; Save writes 2 of 4 rows; the rows
    /// show the new balances "as of" today.
    func testUpdateBalancesFromTheDashboard() {
        launch(sampleData: true)
        let update = id("dashboard.updateBalances")
        scrollListTo(update)
        snap("01-dashboard-update-buttons")
        wait(update).tap()
        wait(app.navigationBars["Update Balances"])
        // The first row now; the others are lazy rows below (checked as the list scrolls).
        XCTAssertTrue(app.textFields["balances.field.Checking"].exists)
        XCTAssertFalse(app.textFields["values.field.Brokerage"].exists, "investments are in Update Values")
        XCTAssertFalse(id("values.importPositions").exists, "no positions file row in Update Balances")
        XCTAssertTrue(app.staticTexts["balances.inApp.Checking"].label.hasPrefix("In the app: $"))
        type("1234.56", into: app.textFields["balances.field.Checking"])
        let difference = wait(app.staticTexts["balances.difference.Checking"])
        XCTAssertTrue(difference.label.hasPrefix("Not in your transactions: "), difference.label)
        for name in ["Savings", "Cash", "Credit Card"] {
            scrollListTo(app.textFields["balances.field.\(name)"])
            XCTAssertTrue(app.textFields["balances.field.\(name)"].exists, name)
            if name == "Cash" {
                // Same-day spending is inside the update: count at the end of the day.
                XCTAssertEqual(app.staticTexts["balances.cashHint"].label, "Count what's in your wallet at the end of the day.")
            }
        }
        let card = app.textFields["balances.field.Credit Card"]
        scrollListTo(card)
        XCTAssertTrue(app.staticTexts["balances.inApp.Credit Card"].label.hasPrefix("You owe $"))
        XCTAssertEqual(card.label, "Credit Card what you owe")
        // More than the sample card can owe on any day (what it owes depends on today's date; A3 review).
        type("99999", into: card)
        // A card's difference in what-you-owe terms (the app owes less than 99,999 → "more").
        let cardDifference = wait(app.staticTexts["balances.difference.Credit Card"])
        XCTAssertTrue(cardDifference.label.hasPrefix("You owe $") && cardDifference.label.hasSuffix("more than the app shows"),
                      cardDifference.label)
        snap("02-update-balances-typed")
        XCTAssertTrue(id("balances.save").isEnabled)
        id("balances.save").tap()
        waitGone(app.navigationBars["Update Balances"])
        let checking = listButton(beginsWith: "Checking")
        scrollListTo(checking)
        XCTAssertTrue(checking.label.contains("$1,234.56"), checking.label)
        XCTAssertTrue(checking.label.contains("as of \(today)"), checking.label)
        snap("03-dashboard-after-update")
        // The card owes $99,999.00: −$99,999.00 on its row (Accounts page lists every account).
        openAccounts()
        let cardRow = listButton(beginsWith: "Credit Card")
        scrollListTo(cardRow)
        XCTAssertTrue(cardRow.label.contains("99,999.00"), cardRow.label)
        XCTAssertTrue(cardRow.label.contains("negative"), "spoken as negative (owed): \(cardRow.label)")
    }

    /// ACC-12 / §7.1: one Update per section — Cash & credit opens Update Balances for exactly its
    /// accounts, Investments opens Update Values (the old in-list row is gone); the Dashboard's
    /// Investments card has only its header Update.
    func testSectionUpdateButtonsOpenTheirSheets() {
        launch(sampleData: true)
        let values = id("dashboard.updateValues")
        scrollListTo(values)
        XCTAssertFalse(app.buttons["Update Values"].exists, "the in-card Update Values row moved to the header")
        wait(values).tap()
        wait(app.navigationBars["Update Values"])
        XCTAssertTrue(app.textFields["values.field.Brokerage"].exists)
        XCTAssertFalse(app.textFields["balances.field.Checking"].exists)
        app.navigationBars["Update Values"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["Update Values"])

        openAccounts()
        let balances = wait(id("accounts.updateBalances"))
        snap("04-accounts-section-headers")
        balances.tap()
        wait(app.navigationBars["Update Balances"])
        XCTAssertTrue(app.textFields["balances.field.Cash"].exists)
        XCTAssertFalse(app.textFields["values.field.401(k)"].exists)
        app.navigationBars["Update Balances"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["Update Balances"])
        let investments = id("accounts.updateValues")
        scrollListTo(investments)
        wait(investments).tap()
        wait(app.navigationBars["Update Values"])
        XCTAssertTrue(app.textFields["values.field.401(k)"].exists)
        XCTAssertTrue(id("values.importPositions").exists)
        XCTAssertFalse(app.textFields["balances.field.Cash"].exists)
    }

    /// ACC-15 / §5.3: from the account detail — Update Balance, the header "Updated <today>", the
    /// Balance updates list with the first update compared with the app's balance; swipe → delete
    /// (one confirmation) → the balance is the old formula again.
    func testUpdateFromTheDetailThenDelete() {
        launch(sampleData: true)
        openAccounts()
        let row = listButton(beginsWith: "Savings")
        scrollListTo(row)
        wait(row).tap()
        wait(app.navigationBars["Savings"])
        let balance = id("accountDetail.balance").firstMatch
        let before = wait(balance).label
        XCTAssertFalse(app.staticTexts["Balance updates"].exists, "no list before the first update")
        wait(id("accountDetail.updateBalance")).tap()
        wait(app.navigationBars["Update Balance"])
        type("12345.67", into: app.textFields["balances.field.Savings"])
        XCTAssertTrue(wait(app.staticTexts["balances.difference.Savings"]).exists)
        id("balances.save").tap()
        waitGone(app.navigationBars["Update Balance"])
        XCTAssertTrue(balance.label.contains("$12,345.67"), balance.label)
        XCTAssertTrue(headerLine("Updated \(today)").exists, "the header says Updated <today>")
        let entry = app.buttons.matching(identifier: "accountDetail.balanceUpdate").firstMatch
        scrollListTo(entry)
        XCTAssertTrue(entry.label.contains("in the app"), entry.label)
        XCTAssertTrue(entry.label.contains("not in your transactions"), entry.label)
        snap("05-detail-balance-updates")
        entry.swipeLeft()
        wait(app.buttons["Delete"]).tap()
        wait(app.buttons["Delete Balance Update"]).tap()
        waitGone(entry)
        XCTAssertEqual(balance.label, before, "back to the balance from its transactions")
        XCTAssertFalse(headerLine("Updated \(today)").exists)
        snap("06-detail-after-delete")
    }

    /// ACC-37 + ACC-13 at Accessibility XL: a card's "What you owe" made negative with ± is a credit
    /// (+$25.00 on its row); labels wrap and Save stays visible.
    func testCardCreditAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        openAccounts()
        let update = id("accounts.updateBalances")
        scrollListTo(update)
        wait(update).tap()
        wait(app.navigationBars.firstMatch)
        let card = app.textFields["balances.field.Credit Card"]
        scrollListTo(card)
        card.tap()
        // ± first, while the row is above the keyboard (the lines above the field grow once typed).
        let sign = app.buttons["balances.sign.Credit Card"]
        scrollListTo(sign)      // clear of the keyboard
        XCTAssertTrue(sign.isHittable)
        sign.tap()
        card.typeText("25")
        XCTAssertEqual(value(of: card), "-25")
        let difference = app.staticTexts["balances.difference.Credit Card"]
        scrollListTo(difference)
        XCTAssertTrue(difference.exists)
        XCTAssertTrue(id("balances.save").isHittable, "Save visible at AX XL")
        snap("07-update-balances-ax-xl")
        id("balances.save").tap()
        waitGone(card, timeout: 15)
        let row = listButton(beginsWith: "Credit Card")
        scrollListTo(row)
        XCTAssertTrue(row.label.contains("$25.00"), row.label)
        XCTAssertFalse(row.label.contains("negative"), "a credit is a positive balance: \(row.label)")
        snap("08-accounts-ax-xl-after-credit")
    }

    /// The Update flow in Dark (screenshots for review).
    func testUpdateFlowInDark() {
        launch(sampleData: true)
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        wait(id("settings.appearance")).tap()
        wait(app.buttons["Dark"]).tap()
        app.navigationBars.buttons["More"].tap()
        wait(app.buttons["Accounts"])
        tab("Dashboard").tap()
        let update = id("dashboard.updateBalances")
        scrollListTo(update)
        wait(update).tap()
        wait(app.navigationBars["Update Balances"])
        type("2500", into: app.textFields["balances.field.Checking"])
        XCTAssertTrue(wait(app.staticTexts["balances.difference.Checking"]).exists)
        snap("09-update-balances-dark")
        id("balances.save").tap()
        waitGone(app.navigationBars["Update Balances"])
        openAccounts()
        let checking = listButton(beginsWith: "Checking")
        scrollListTo(checking)
        wait(checking).tap()
        wait(app.navigationBars["Checking"])
        scrollListTo(app.buttons.matching(identifier: "accountDetail.balanceUpdate").firstMatch)
        snap("10-detail-dark")
    }
}
