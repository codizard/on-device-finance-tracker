import XCTest

/// CHART1 "Interactive reports" (PRODUCT.md "as built"): a touch on a chart picks a month or a
/// category; the readout under the chart shows it, Spending links to its transactions, and Clear
/// removes the pick. Typed queries only (charts flood an untyped query).
final class InteractiveReportsUITests: FinanceUITestCase {
    private var selectionTitle: XCUIElement { app.staticTexts["reports.selectionTitle"] }
    private var clearButton: XCUIElement { app.buttons["reports.clearSelection"] }

    private func openReports(_ report: String? = nil) {
        tab("More").tap()
        wait(app.buttons["Reports"]).tap()
        wait(app.navigationBars["Reports"])
        if let report { wait(app.buttons[report]).tap() }
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<20 where !(element.exists && element.isHittable) { dragScroll(fromY: 0.9, toY: 0.72) }
    }

    private func scrollToTop(_ element: XCUIElement) {
        for _ in 0..<20 where !(element.exists && element.isHittable) { dragScroll(fromY: 0.72, toY: 0.9) }
    }

    /// A deliberate press-and-drag, not a flick: a chart sits in the scrolling list and its tap-only
    /// gesture swallows `swipeUp`, so the list never scrolls. A real drag scrolls it either way.
    private func dragScroll(fromY: CGFloat, toY: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fromY))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: toY))
        start.press(forDuration: 0.1, thenDragTo: end)
    }

    /// A tap on the chart's right side (the latest months) or the donut's top (its first slice).
    private func touch(_ chart: XCUIElement, dx: CGFloat, dy: CGFloat) {
        scrollTo(chart)
        chart.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy)).tap()
    }

    func testTouchingTheTrendChartShowsTheMonthAndItsCategories() {
        launch(sampleData: true)
        openReports("Trend")
        let chart = wait(app.otherElements["reports.trendChart"])
        XCTAssertFalse(selectionTitle.exists, "nothing is picked at first")
        snap("01-trend-stacked")

        touch(chart, dx: 0.85, dy: 0.5)
        wait(selectionTitle)
        XCTAssertTrue(selectionTitle.label.contains(" · $"), "month and its total: \(selectionTitle.label)")
        let category = app.buttons.matching(identifier: "reports.selectionCategory").firstMatch
        scrollTo(category)
        XCTAssertTrue(category.exists, "the month's categories are listed")
        snap("02-trend-month-picked")

        category.tap()
        let header = wait(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", " · ")).firstMatch)
        XCTAssertTrue(header.label.contains("transaction"), header.label)
        snap("03-trend-month-category-transactions")
        app.navigationBars.buttons.firstMatch.tap()

        scrollToTop(clearButton)
        clearButton.tap()
        waitGone(selectionTitle)
    }

    func testTouchingTheDonutOpensThatCategory() {
        launch(sampleData: true)
        openReports()
        let chart = wait(app.otherElements["reports.categoryChart"])
        touch(chart, dx: 0.55, dy: 0.06)
        wait(selectionTitle)
        let name = selectionTitle.label
        snap("05-donut-slice-picked")
        let link = app.buttons["reports.selectionTransactions"]
        scrollTo(link)
        link.tap()
        wait(app.navigationBars[name])
        snap("06-donut-slice-transactions")
    }

    func testTouchingTheNetWorthChartShowsThatMonth() {
        launch(sampleData: true)
        openReports("Net Worth")
        // Net worth opens on a twelve-month range (a trend by default); switch to Last 6 months so
        // the picked month is unambiguous.
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Period")).firstMatch.tap()
        wait(app.buttons["Last 6 months"]).tap()
        let chart = app.otherElements["reports.netWorthChart"]
        scrollTo(chart)
        touch(chart, dx: 0.5, dy: 0.5)
        wait(selectionTitle)
        XCTAssertTrue(selectionTitle.label.contains(" · "), selectionTitle.label)
        snap("07-net-worth-month-picked")
        scrollTo(clearButton)
        clearButton.tap()
        waitGone(selectionTitle)
    }
}
