import XCTest

/// INSIGHT1 / REVIEW1 / YEAR1 (PRODUCT.md "as built"): screenshots of Reports' What changed section
/// and its two links, Month in review (no share button), Year at a glance with its tax-time export
/// buttons, and the optional What changed Dashboard card, off until turned on in Edit Dashboard.
/// The sample set has 5 full months + this month, so the insights have their three months.
/// Written, not yet run (the host's UI gate was busy).
final class InsightsUITests: FinanceUITestCase {
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<14 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testReportsSummariesAndWhatChangedCard() {
        launch(sampleData: true)

        // Reports: the two links at the top, What changed under this month's categories.
        tab("More").tap()
        wait(app.buttons["Reports"]).tap()
        wait(app.navigationBars["Reports"])
        wait(id("reports.monthReview"))
        wait(id("reports.year"))
        snap("01-reports-summaries-links")
        let whatChanged = app.staticTexts["reports.whatChanged"]
        scrollTo(whatChanged)
        // The sample set has three full months before this one: What changed has its lines.
        XCTAssertTrue(whatChanged.exists, "Reports shows What changed")
        let lines = app.descendants(matching: .any).matching(identifier: "insight.line").count
        XCTAssertTrue((1...3).contains(lines), "\(lines) insight lines")
        snap("02-reports-what-changed")

        // Month in review: income, spending, saved; no share button anywhere.
        for _ in 0..<14 where !id("reports.monthReview").isHittable { app.swipeDown() }
        id("reports.monthReview").tap()
        wait(id("review.income"))
        wait(id("review.spending"))
        XCTAssertFalse(app.buttons["Share"].exists, "no share button (privacy)")
        snap("03-month-in-review-top")
        scrollTo(id("review.expense").firstMatch)
        snap("04-month-in-review-expenses")
        scrollTo(id("review.netWorthEnd"))
        snap("05-month-in-review-net-worth")
        app.navigationBars.buttons.firstMatch.tap()

        // Year at a glance: months, categories, the tax-time buttons.
        wait(id("reports.year")).tap()
        wait(app.navigationBars["Year at a Glance"])
        // This month first (newest first); the year's Total row ends "By month", below the fold.
        let months = app.descendants(matching: .any).matching(identifier: "year.month")
        XCTAssertTrue(wait(months.firstMatch).label.hasPrefix(Date().formatted(.dateTime.month(.wide))), months.firstMatch.label)
        snap("06-year-months")
        let total = id("year.total")
        scrollTo(total)
        XCTAssertTrue(total.label.hasPrefix("Total"), total.label)
        let exportTotals = id("year.exportTotals")
        scrollTo(exportTotals)
        XCTAssertTrue(exportTotals.exists)
        snap("07-year-tax-time")
        exportTotals.tap()
        sleep(2)
        snap("08-year-export-dialog")
        // Dismiss the system file dialog without saving. It may open in a folder ("On My iPhone": Browse,
        // Move, no Cancel); Cancel is on its Browse level.
        let yearBar = app.navigationBars["Year at a Glance"]
        for _ in 0..<3 where !yearBar.isHittable {
            let cancel = app.buttons["Cancel"]
            if cancel.waitForExistence(timeout: 2) { cancel.tap(); break }
            let browse = app.navigationBars.buttons["Browse"]
            if browse.exists { browse.tap() }
        }
        wait(yearBar)
        XCTAssertTrue(yearBar.isHittable, "the file dialog was dismissed")
        yearBar.buttons.firstMatch.tap()

        // Dashboard: no What changed card until it is turned on.
        tab("Dashboard").tap()
        let edit = id("dashboard.edit")
        scrollTo(edit)
        XCTAssertFalse(app.staticTexts["dashboard.card.whatChanged"].exists, "off by default")
        edit.tap()
        wait(app.navigationBars["Edit Dashboard"])
        let toggle = id("dashboardEdit.toggle.whatChanged")
        // Short drags on the editor's list: a row half under the home indicator counts as hittable.
        scrollListTo(toggle)
        for _ in 0..<2 { dragListUp() }
        XCTAssertEqual(toggle.value as? String, "0")
        let control = toggle.switches.firstMatch
        control.exists ? control.tap() : toggle.tap()
        waitValue(toggle, equals: "1")
        snap("09-editor-what-changed-on")
        id("dashboardEdit.done").tap()
        waitGone(app.navigationBars["Edit Dashboard"])
        let card = app.staticTexts["dashboard.card.whatChanged"]
        for _ in 0..<12 where !card.exists { app.swipeUp() }
        XCTAssertTrue(card.exists, "the What changed card shows once turned on")
        snap("10-dashboard-what-changed-card")
    }
}
