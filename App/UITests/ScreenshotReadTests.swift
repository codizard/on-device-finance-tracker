import XCTest

/// Accounts & net worth A4 "From a screenshot" (docs/requirements/ACCOUNTS_NET_WORTH.md §5.6;
/// ACC-29…34): "Read from a screenshot" on Update Balances / Update Values and the new-account form,
/// with the synthetic screenshots in App/TestFixtures (`-UITestBalanceScreenshot`; real on-device OCR
/// runs on them). Fields are filled as guesses (banner + sparkle), the rest is listed or offered as
/// chips, a typed field is never replaced, nothing is saved before Save, and saved points say "From a
/// screenshot". AX XL and Dark screenshots. Queries are scoped to the top list, scrolling uses short
/// drags (SESSION_HANDOFF §5).
final class ScreenshotReadTests: FinanceUITestCase {
    private func openAccounts() {
        tab("More").tap()
        wait(topList.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
    }

    private func openUpdateBalancesFromTheDashboard() {
        let update = id("dashboard.updateBalances")
        scrollListTo(update)
        wait(update).tap()
        wait(app.navigationBars["Update Balances"])
    }

    /// Reads the next fixture screenshot; waits for the read (OCR) to finish.
    private func readScreenshot(_ prefix: String) {
        let read = id("\(prefix).readScreenshot")
        // It is the top row: back up with short drags (the list may be scrolled to a lower field).
        for _ in 0..<12 where !(read.exists && read.isHittable) { dragListDown() }
        wait(read).tap()
        // Real OCR on the simulator: allow for a loaded host.
        let done = NSPredicate(format: "exists == true")
        let banner = id("\(prefix).screenshotBanner"), message = id("\(prefix).screenshotMessage")
        let chip = id("\(prefix).screenshotChip.0"), choose = id("\(prefix).screenshotChoose.0")
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if banner.exists || message.exists || chip.exists || choose.exists { return }
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: done, object: banner)], timeout: 1)
        }
        XCTFail("the screenshot read never finished")
    }

    /// Types `text` into a field once it has keyboard focus (tapping again if a tap was lost).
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

    /// ACC-31 / ACC-32 / ACC-33 (the main flow): the Chase-like overview on Update Balances fills
    /// Checking and Credit Card (exact names), lists the savings tile under "Also on the screenshot";
    /// "Choose account" → Savings fills it; Save writes three points, each "From a screenshot".
    func testOverviewFillsTwoListsTheThirdAndSavesFromAScreenshot() {
        launch(sampleData: true, balanceScreenshots: ["balance-chase-overview.png"])
        openUpdateBalancesFromTheDashboard()
        snap("01-update-balances-read-row")
        readScreenshot("balances")
        let banner = wait(id("balances.screenshotBanner"))
        XCTAssertTrue(banner.label.contains("Filled 2 balances from the screenshot. Check before saving."), banner.label)
        let checking = app.textFields["balances.field.Checking"]
        scrollListTo(checking)
        XCTAssertEqual(value(of: checking), "4512.20")
        XCTAssertTrue(app.images["balances.sparkle.Checking"].exists, "a sparkle on each filled field")
        XCTAssertEqual(value(of: app.textFields["balances.field.Savings"]), "", "the savings tile isn't matched")
        snap("02-update-balances-filled")
        let card = app.textFields["balances.field.Credit Card"]
        scrollListTo(card)
        XCTAssertEqual(value(of: card), "803.10", "what you owe, as shown; never the available credit")
        XCTAssertTrue(app.images["balances.sparkle.Credit Card"].exists)
        // The third one: listed, never pre-chosen.
        let choose = id("balances.screenshotChoose.0")
        for _ in 0..<12 where !(choose.exists && choose.isHittable) { dragListDown() }
        XCTAssertTrue(choose.label.contains("Available balance $10,250.00"), choose.label)
        snap("03-also-on-the-screenshot")
        choose.tap()
        wait(app.buttons["Savings"]).tap()
        waitLabel(id("balances.screenshotBanner"), contains: "Filled 3 balances")
        let savings = app.textFields["balances.field.Savings"]
        scrollListTo(savings)
        XCTAssertEqual(value(of: savings), "10250.00")
        XCTAssertFalse(id("balances.screenshotChoose.0").exists, "chosen: no longer listed")
        id("balances.save").tap()
        waitGone(app.navigationBars["Update Balances"])
        openAccounts()
        let row = listButton(beginsWith: "Checking")
        scrollListTo(row)
        XCTAssertTrue(row.label.contains("$4,512.20"), row.label)
        wait(row).tap()
        wait(app.navigationBars["Checking"])
        let entry = app.buttons.matching(identifier: "accountDetail.balanceUpdate").firstMatch
        scrollListTo(entry)
        XCTAssertTrue(entry.label.contains("from a screenshot"), entry.label)
        XCTAssertTrue(topList.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "From a screenshot")).firstMatch.exists)
        snap("04-detail-from-a-screenshot")
    }

    /// ACC-31 one account + ACC-32 nothing saved before Save, in Dark: a card's screen fills only its
    /// current balance (the date too); Cancel saves nothing; read again → Save → "From a screenshot".
    func testCardScreenshotInDarkFillsOnlyItsCurrentBalance() {
        launch(sampleData: true, balanceScreenshots: ["balance-card-dark.png"])
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        wait(id("settings.appearance")).tap()
        wait(app.buttons["Dark"]).tap()
        app.navigationBars.buttons["More"].tap()
        wait(topList.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
        let row = listButton(beginsWith: "Credit Card")
        scrollListTo(row)
        wait(row).tap()
        wait(app.navigationBars["Credit Card"])
        wait(id("accountDetail.updateBalance")).tap()
        wait(app.navigationBars["Update Balance"])
        readScreenshot("balances")
        let banner = wait(id("balances.screenshotBanner"))
        XCTAssertTrue(banner.label.hasPrefix("Filled 1 balance from the screenshot. Check before saving."), banner.label)
        XCTAssertTrue(banner.label.contains("Date from the screenshot"), banner.label)
        let field = app.textFields["balances.field.Credit Card"]
        XCTAssertEqual(value(of: field), "1203.10")
        XCTAssertFalse(id("balances.screenshotChip.0").exists, "one best label: filled, no chips")
        snap("05-card-dark-filled")
        // Nothing is saved before Save.
        app.navigationBars["Update Balance"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["Update Balance"])
        XCTAssertFalse(app.buttons.matching(identifier: "accountDetail.balanceUpdate").firstMatch.exists,
                       "Cancel after a read saves nothing")
        wait(id("accountDetail.updateBalance")).tap()
        wait(app.navigationBars["Update Balance"])
        readScreenshot("balances")
        XCTAssertEqual(value(of: app.textFields["balances.field.Credit Card"]), "1203.10")
        id("balances.save").tap()
        waitGone(app.navigationBars["Update Balance"])
        let entry = app.buttons.matching(identifier: "accountDetail.balanceUpdate").firstMatch
        scrollListTo(entry)
        XCTAssertTrue(entry.label.contains("from a screenshot"), entry.label)
        XCTAssertTrue(entry.label.contains("1,203.10"), entry.label)
        snap("06-card-dark-detail")
    }

    /// ACC-34: a photo that isn't a finance screen → "Couldn't find a balance on this screenshot."; the
    /// sheet is unchanged (no field filled, Save stays off).
    func testNonFinanceImageFindsNothingAndChangesNothing() {
        launch(sampleData: true, balanceScreenshots: ["balance-not-finance.png"])
        openUpdateBalancesFromTheDashboard()
        readScreenshot("balances")
        XCTAssertEqual(wait(id("balances.screenshotMessage")).label, "Couldn't find a balance on this screenshot.")
        XCTAssertFalse(id("balances.screenshotBanner").exists)
        XCTAssertEqual(value(of: app.textFields["balances.field.Checking"]), "")
        XCTAssertFalse(id("balances.save").isEnabled, "nothing to save")
        snap("07-not-a-finance-screen")
    }

    /// ACC-32 at Accessibility XL: a field the user typed in is never replaced by a later read (its
    /// candidate is listed instead); the others fill.
    func testTypedFieldIsNeverReplacedAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL",
               balanceScreenshots: ["balance-chase-overview.png"])
        openUpdateBalancesFromTheDashboard()
        let checking = app.textFields["balances.field.Checking"]
        type("100", into: checking)
        // Keyboard down (its bar's hide control), then read.
        let hide = app.buttons["form.hideKeyboard"]
        if hide.exists { hide.tap() }
        readScreenshot("balances")
        waitLabel(id("balances.screenshotBanner"), contains: "Filled 1 balance")
        snap("08-ax-xl-banner")
        scrollListTo(checking)
        XCTAssertEqual(value(of: checking), "100", "typed: never replaced by a read")
        snap("08-ax-xl-typed-kept")
        let card = app.textFields["balances.field.Credit Card"]
        scrollListTo(card)
        XCTAssertEqual(value(of: card), "803.10")
        snap("09-ax-xl-card-filled")
    }

    /// Update Values (investments): the brokerage summary fills both accounts by name; the all-accounts
    /// total is listed, never filled (wrong suggestions are worse than none).
    func testUpdateValuesFromABrokerageSummary() {
        launch(sampleData: true, balanceScreenshots: ["balance-fidelity-summary.png"])
        let update = id("dashboard.updateValues")
        scrollListTo(update)
        wait(update).tap()
        wait(app.navigationBars["Update Values"])
        readScreenshot("values")
        waitLabel(id("values.screenshotBanner"), contains: "Filled 2 values from the screenshot.")
        XCTAssertEqual(value(of: app.textFields["values.field.Brokerage"]), "98765.43")
        let retirement = app.textFields["values.field.401(k)"]
        scrollListTo(retirement)
        XCTAssertEqual(value(of: retirement), "54444.99")
        snap("10-update-values-filled")
    }

    /// ACC-29 new account: a list screenshot for a new checking account → chips (which one?), a tap
    /// fills the opening balance with a sparkle; nothing is created before Save.
    func testNewAccountChipsThenFill() {
        launch(sampleData: true, balanceScreenshots: ["balance-chase-overview.png"])
        openAccounts()
        app.navigationBars["Accounts"].buttons["Add Account"].tap()
        wait(app.navigationBars["New Account"])
        readScreenshot("account")
        let chip = wait(id("account.screenshotChip.0"))
        XCTAssertTrue(id("account.screenshotChip.1").exists, "two available balances: chips, nothing filled")
        XCTAssertFalse(id("account.screenshotBanner").exists)
        snap("11-new-account-chips")
        chip.tap()
        waitLabel(id("account.screenshotBanner"), contains: "Filled 1 balance from the screenshot.")
        XCTAssertEqual(value(of: app.textFields["Opening balance"]), "$4,512.20")
        XCTAssertTrue(id("account.sparkle").exists)
        snap("12-new-account-filled")
    }
}
