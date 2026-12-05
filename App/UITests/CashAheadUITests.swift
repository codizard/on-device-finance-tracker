import XCTest

/// FORECAST1 "Cash ahead" (PRODUCT.md, FORECAST1 as built): screenshots of the screen from Recurring
/// (30 / 90 days, typical spending switched on, a floor), and of the optional Dashboard card, which is
/// off until turned on in Edit Dashboard. Sample data: Checking / Savings / Cash, biweekly Salary,
/// monthly Mortgage (a reminder), the monthly Invest transfer.
final class CashAheadUITests: FinanceUITestCase {
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<14 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testCashAheadScreenAndCard() {
        launch(sampleData: true)
        tab("More").tap()
        wait(app.buttons["Recurring"]).tap()
        wait(app.navigationBars["Recurring"])
        let row = id("recurring.cashAhead")
        scrollTo(row)
        wait(row).tap()
        wait(app.navigationBars["Cash ahead"])

        let lowest = wait(id("cashAhead.lowest"))
        XCTAssertTrue(lowest.label.hasPrefix("Lowest: "), lowest.label)
        snap("01-cash-ahead-30-days")

        app.buttons["90 days"].tap()
        snap("02-cash-ahead-90-days")

        let toggle = id("cashAhead.typicalToggle")
        scrollTo(toggle)
        let control = toggle.switches.firstMatch
        control.exists ? control.tap() : toggle.tap()
        app.swipeDown()
        let withTypical = id("cashAhead.lowestWithTypical")
        XCTAssertTrue(wait(withTypical).label.hasPrefix("With typical spending: lowest"), withTypical.label)
        snap("03-cash-ahead-typical-spending")

        let floor = id("cashAhead.floor")
        scrollTo(floor)
        XCTAssertTrue(floor.label.contains("(not set)"), "every test run starts without a floor: \(floor.label)")
        floor.tap()
        wait(app.navigationBars["Warn Me Below"])
        let amount = app.textFields.firstMatch
        focus(wait(amount))
        amount.typeText("250000")
        snap("04-floor-sheet")
        id("cashAhead.floorSave").tap()
        waitGone(app.navigationBars["Warn Me Below"])
        // The amount as typed, saved once (a floor above the sample balance, so the warning shows).
        XCTAssertTrue(floor.label.contains("$250,000.00") && !floor.label.contains("250,000,"), floor.label)
        app.swipeDown()
        let warnings = app.descendants(matching: .any).matching(identifier: "cashAhead.warning")
        wait(warnings.firstMatch)
        XCTAssertTrue(warnings.allElementsBoundByIndex.contains { $0.label.contains("floor") },
                      warnings.allElementsBoundByIndex.map { "\($0.elementType.rawValue):\($0.label)" }.joined(separator: " | "))
        snap("05-cash-ahead-floor-warning")

        let event = id("cashAhead.event").firstMatch
        scrollTo(event)
        snap("06-cash-ahead-coming-up")

        // Dashboard: no Cash ahead card until it is turned on.
        tab("Dashboard").tap()
        let edit = id("dashboard.edit")
        scrollTo(edit)
        XCTAssertFalse(id("dashboard.card.cashAhead").exists, "off by default")
        edit.tap()
        wait(app.navigationBars["Edit Dashboard"])
        let cardToggle = id("dashboardEdit.toggle.cashAhead")
        scrollTo(cardToggle)
        XCTAssertEqual(cardToggle.value as? String, "0")
        let cardControl = cardToggle.switches.firstMatch
        cardControl.exists ? cardControl.tap() : cardToggle.tap()
        id("dashboardEdit.done").tap()
        waitGone(app.navigationBars["Edit Dashboard"])
        let card = id("dashboard.card.cashAhead")
        for _ in 0..<12 where !card.exists { app.swipeUp() }
        XCTAssertTrue(wait(card).exists)
        XCTAssertTrue(id("dashboard.cashAheadLowest").label.hasPrefix("Lowest: "))
        snap("07-dashboard-cash-ahead-card")
    }
}
