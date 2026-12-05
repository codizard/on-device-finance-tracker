import XCTest

/// Screenshot walkthroughs of the main screens. These are review aids (look at the snaps), with a few
/// assertions so a broken screen fails loudly.
final class WalkthroughTests: FinanceUITestCase {
    func testEntryForm() {
        launch(receipt: "receipt-grocery.png")
        wait(tab("Dashboard"))
        snap("01-dashboard-empty")

        tab("Add").tap()
        wait(app.navigationBars["New Transaction"])
        snap("02-entry-new-keyboard")

        app.swipeUp()
        snap("03-entry-new-scrolled")

        app.buttons["Cancel"].tap()
    }

    func testMainScreensWithSampleData() {
        launch(sampleData: true)
        wait(tab("Dashboard"))
        snap("10-dashboard")
        app.swipeUp()
        snap("11-dashboard-scrolled")
        tab("Transactions").tap()
        snap("12-transactions")
        tab("Budgets").tap()
        snap("13-budgets")
        tab("More").tap()
        snap("14-more")
    }

    func testOnboarding() {
        launch(onboarding: true)
        wait(app.buttons["Get Started"])
        snap("20-onboarding")
        app.buttons["Get Started"].tap()
        wait(app.navigationBars["Currency"])
        // Continue sits under the long inline currency list.
        let next = app.buttons["Continue"]
        for _ in 0..<30 where !next.isHittable { app.swipeUp(velocity: .fast) }
        next.tap()
        // IMP-32: "How do you want to start?" first; Start empty keeps the first-account step.
        wait(app.staticTexts["How do you want to start?"])
        snap("21-onboarding-choices")
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Start empty")).firstMatch.tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Type")).firstMatch).tap()
        wait(app.buttons["Savings"])
        // F1 (lead PM): the first account mirrors Add Account — the same types, Investment included
        // (was portfolio P1 R17: no Investment here).
        XCTAssertTrue(app.buttons["Investment"].exists, "the same types as Add Account")
    }
}
