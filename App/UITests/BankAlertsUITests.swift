import XCTest

/// ALERT1 "Bank alerts → To review": the Settings screen (opt-in + setup guide) and the paste flow
/// (preview before adding, the review card's source and Discard, a re-paste adds nothing).
final class BankAlertsUITests: FinanceUITestCase {
    private let chase = "Chase: You made a $12.50 transaction with BLUE BOTTLE on card ending in 1234."

    private func openBankAlerts() {
        // With sample data the first tab tap can come while the launch is still busy: retry it.
        for _ in 0..<3 where !app.buttons["Settings"].waitForExistence(timeout: 0.5) {
            tab("More").tap()
            _ = app.buttons["Settings"].waitForExistence(timeout: 4)
        }
        wait(app.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
        let link = app.buttons["settings.bankAlerts"]
        scrollListTo(link)
        wait(link).tap()
        wait(app.navigationBars["Bank Alerts"])
    }

    func testBankAlertsScreenOptInAndGuide() {
        launch()
        openBankAlerts()
        let toggle = wait(app.switches["bankAlerts.toggle"])
        XCTAssertEqual(value(of: toggle), "0", "off until the user turns it on")
        waitLabel(app.staticTexts["bankAlerts.state"], contains: "Off")
        XCTAssertTrue(app.staticTexts["bankAlerts.why"].label.contains("doesn't let any app read other apps' notifications"))
        snap("bank-alerts-off")
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        waitValue(toggle, equals: "1")
        waitLabel(app.staticTexts["bankAlerts.state"], contains: "On")
        XCTAssertTrue(app.staticTexts["Texts from your bank"].exists || app.staticTexts["TEXTS FROM YOUR BANK"].exists)
        snap("bank-alerts-on")
        scrollListTo(app.buttons["bankAlerts.paste"])
        snap("bank-alerts-guide-bottom")
    }

    func testPasteShowsWhatWillBeAddedThenReviewShowsSourceAndDiscard() {
        launch(sampleData: true, bankAlertText: chase)
        openBankAlerts()
        let paste = app.buttons["bankAlerts.paste"]
        scrollListTo(paste)
        paste.tap()
        wait(app.navigationBars["Paste a Bank Alert"])
        waitLabel(wait(app.staticTexts["bankAlertPaste.merchant"].firstMatch), contains: "Blue Bottle")
        snap("paste-preview")
        let add = app.buttons["bankAlertPaste.add"]
        scrollListTo(add)
        add.tap()
        waitGone(app.navigationBars["Paste a Bank Alert"])

        // The same alert again: nothing to add.
        paste.tap()
        wait(app.navigationBars["Paste a Bank Alert"])
        waitLabel(wait(app.staticTexts["bankAlertPaste.nothing"]), contains: "already added")
        XCTAssertFalse(app.buttons["bankAlertPaste.add"].exists)
        app.buttons["Cancel"].tap()
        waitGone(app.navigationBars["Paste a Bank Alert"])

        // To review: the card says where it came from and offers Discard.
        tab("Dashboard").tap()
        wait(id("dashboard.card.review")).tap()
        // The card is one combined accessibility element: its label holds the source line.
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "From a pasted alert")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), "the review card names its source")
        snap("review-from-alert")
        let discard = wait(app.buttons["Discard"])
        discard.tap()
        wait(app.buttons["review.confirmDelete"]).tap()
        wait(app.staticTexts["All caught up"])
        snap("review-after-discard")
    }

    func testPastedNonTransactionAddsNothing() {
        launch(bankAlertText: "BofA: Your Online Banking verification code is 123456. Never share it.")
        openBankAlerts()
        let paste = app.buttons["bankAlerts.paste"]
        scrollListTo(paste)
        paste.tap()
        waitLabel(wait(app.staticTexts["bankAlertPaste.nothing"]), contains: "Not a transaction")
        XCTAssertFalse(app.buttons["bankAlertPaste.add"].exists)
        snap("paste-not-a-transaction")
    }
}
