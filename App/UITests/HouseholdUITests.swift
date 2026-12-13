import XCTest

/// HOUSE1 "Me & partner" (PRODUCT.md "as built"): screenshots of Reports' "Me & Sam" link (only once a
/// partner is named), the view's columns (Me / Sam / Joint), top categories side by side, the shared
/// costs section with its how-to-tag footnote, the 3 months / year periods, and the optional Household
/// Dashboard card, off until turned on in Edit Dashboard. The sample set's Credit Card is given to Sam
/// first, so both people have spending. Written, not yet run.
final class HouseholdUITests: FinanceUITestCase {
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<14 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testMeAndPartnerViewAndCard() {
        launch(sampleData: true)

        // No partner name yet: no link in Reports.
        tab("More").tap()
        wait(app.buttons["Reports"]).tap()
        wait(app.navigationBars["Reports"])
        wait(id("reports.year"))
        XCTAssertFalse(id("reports.household").exists, "only once the partner has a name")
        app.navigationBars.buttons.firstMatch.tap()

        // Name the partner and give the Credit Card to Sam (as HouseholdTests).
        wait(app.buttons["Settings"]).tap()
        let partnerName = wait(app.textFields["settings.partnerName"])
        scrollListTo(partnerName)
        partnerName.tap()
        partnerName.typeText("Sam")
        app.navigationBars.buttons["More"].tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Credit Card")).firstMatch).tap()
        wait(id("accountDetail.edit")).tap()
        wait(app.navigationBars["Edit Account"])
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Belongs to")).firstMatch).tap()
        wait(app.buttons["Sam"]).tap()
        app.navigationBars["Edit Account"].buttons["Save"].tap()
        wait(app.navigationBars["Credit Card"]).buttons.firstMatch.tap()
        app.navigationBars.buttons["More"].tap()

        // Reports → Me & Sam.
        wait(app.buttons["Reports"]).tap()
        wait(id("reports.household")).tap()
        wait(app.navigationBars["Me & Sam"])
        wait(id("household.totals"))
        XCTAssertTrue(id("household.together").exists)
        snap("01-household-month-columns")
        scrollTo(id("household.topCategories.partner"))
        snap("02-household-top-categories-side-by-side")
        let sharedFooter = id("household.sharedFooter")
        scrollTo(sharedFooter)
        XCTAssertTrue(sharedFooter.exists, "the footnote says how to tag a shared cost")
        snap("03-household-shared-footnote")

        // The other periods.
        for _ in 0..<14 where !id("household.range").isHittable { app.swipeDown() }
        id("household.range").buttons["3 Months"].tap()
        wait(id("household.totals"))
        snap("04-household-three-months")
        id("household.range").buttons["Year"].tap()
        wait(id("household.totals"))
        snap("05-household-year")
        app.navigationBars["Me & Sam"].buttons.firstMatch.tap()

        // Dashboard: no Household card until it is turned on.
        tab("Dashboard").tap()
        let edit = id("dashboard.edit")
        scrollTo(edit)
        XCTAssertFalse(app.staticTexts["dashboard.card.household"].exists, "off by default")
        edit.tap()
        wait(app.navigationBars["Edit Dashboard"])
        let toggle = id("dashboardEdit.toggle.household")
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        let control = toggle.switches.firstMatch
        control.exists ? control.tap() : toggle.tap()
        snap("06-editor-household-on")
        id("dashboardEdit.done").tap()
        waitGone(app.navigationBars["Edit Dashboard"])
        let card = app.staticTexts["dashboard.card.household"]
        for _ in 0..<14 where !card.exists { app.swipeUp() }
        XCTAssertTrue(card.exists)
        snap("07-dashboard-household-card")
        id("dashboard.householdSpending").tap()
        wait(app.navigationBars["Me & Sam"])
        snap("08-household-from-card")
    }
}
