import XCTest

/// SUBS1 "Subscriptions" (PRODUCT.md, SUBS1 as built): screenshots of the list from Recurring (totals,
/// a set-up rule, detected charges), "Set up as recurring" opening the editor prefilled (cancelled, so
/// nothing is saved), "Not a subscription" moving a row to the hidden list and back, and the optional
/// Dashboard card, off until turned on. Sample data: Netflix, Spotify, Planet Fitness, Comcast,
/// Verizon on the card; the Mortgage rule.
final class SubscriptionsUITests: FinanceUITestCase {
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<14 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testSubscriptionsScreenAndCard() {
        launch(sampleData: true)
        tab("More").tap()
        wait(app.buttons["Recurring"]).tap()
        wait(app.navigationBars["Recurring"])
        let row = id("recurring.subscriptions")
        scrollTo(row)
        wait(row).tap()
        wait(app.navigationBars["Subscriptions"])

        let total = wait(id("subscriptions.total"))
        XCTAssertTrue(total.label.contains("a month"), total.label)
        snap("01-subscriptions-list")

        let netflix = app.staticTexts["Netflix"]
        scrollTo(netflix)
        snap("02-subscriptions-detected-rows")

        // Set up as recurring: the existing editor, prefilled; Cancel saves nothing.
        let setUp = id("subscriptions.setUp").firstMatch
        scrollTo(setUp)
        setUp.tap()
        wait(app.navigationBars["New Recurring"])
        snap("03-set-up-prefilled-editor")
        app.navigationBars["New Recurring"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["New Recurring"])

        // Not a subscription → the hidden list → Show again.
        let hide = id("subscriptions.notASubscription").firstMatch
        scrollTo(hide)
        hide.tap()
        let toggleHidden = id("subscriptions.toggleHidden")
        scrollTo(toggleHidden)
        wait(toggleHidden).tap()
        snap("04-not-a-subscription-hidden-list")
        let again = app.buttons["Show again"].firstMatch
        wait(again).tap()
        XCTAssertFalse(toggleHidden.exists, "nothing hidden any more")

        // Dashboard: no Subscriptions card until it is turned on.
        tab("Dashboard").tap()
        let edit = id("dashboard.edit")
        scrollTo(edit)
        XCTAssertFalse(id("dashboard.card.subscriptions").exists, "off by default")
        edit.tap()
        wait(app.navigationBars["Edit Dashboard"])
        let cardToggle = id("dashboardEdit.toggle.subscriptions")
        scrollTo(cardToggle)
        XCTAssertEqual(cardToggle.value as? String, "0")
        let control = cardToggle.switches.firstMatch
        control.exists ? control.tap() : cardToggle.tap()
        id("dashboardEdit.done").tap()
        waitGone(app.navigationBars["Edit Dashboard"])
        let card = id("dashboard.card.subscriptions")
        for _ in 0..<12 where !card.exists { app.swipeUp() }
        XCTAssertTrue(wait(card).exists)
        XCTAssertTrue(id("dashboard.subscriptionsTotal").label.contains("a month"))
        snap("05-dashboard-subscriptions-card")
    }
}
