import XCTest

/// Accounts & net worth A1 "See the trend" (docs/requirements/ACCOUNTS_NET_WORTH.md ACC-1…8, 8a):
/// the net worth chart on the Accounts page, the Dashboard's sparkline and change text, the account
/// detail's "Balance over time", and Reports → Net worth's one-time caption. Assertions compare
/// numbers the app shows with each other — never with today's date.
final class NetWorthTrendTests: FinanceUITestCase {
    private func predicate(_ format: String, _ text: String) -> NSPredicate { NSPredicate(format: format, text) }

    /// The first element of one type whose label contains `text` (typed queries only: an untyped or
    /// repeated multi-type query over a screen with charts floods XCTest's log, AGENT_GUIDE).
    private func element(containing text: String, _ type: XCUIElement.ElementType = .staticText) -> XCUIElement {
        app.descendants(matching: type).containing(predicate("label CONTAINS %@", text)).firstMatch
    }

    /// A combined element by identifier: button, static text or other, whichever SwiftUI made it.
    private func combined(_ identifier: String) -> XCUIElement {
        for query in [app.staticTexts, app.otherElements, app.buttons] where query[identifier].exists {
            return query[identifier]
        }
        return app.otherElements[identifier]
    }

    private func button(beginsWith text: String) -> XCUIElement {
        app.buttons.containing(predicate("label BEGINSWITH %@", text)).firstMatch
    }

    /// The first signed money amount in a label ("Net worth, negative $1,618.87" → −1618.87).
    private func amount(in label: String, after marker: String = "") -> Decimal? {
        var text = Substring(label)
        if !marker.isEmpty, let r = label.range(of: marker) { text = label[r.upperBound...] }
        guard let range = text.range(of: #"(negative )?-?\$[0-9,]+\.[0-9]{2}"#, options: .regularExpression) else { return nil }
        let match = String(text[range]).replacingOccurrences(of: "negative ", with: "-")
            .replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
        return Decimal(string: match)
    }

    /// "Up $1,234.56 since May 2026" / "Down …" / "No change since …" → (signed change, "May 2026").
    private func change(in label: String) -> (Decimal, String)? {
        guard let range = label.range(of: #"(Up|Down) \$[0-9,]+\.[0-9]{2} since [A-Z][a-z]{2} [0-9]{4}|No change since [A-Z][a-z]{2} [0-9]{4}"#,
                                      options: .regularExpression) else { return nil }
        let text = String(label[range])
        let since = String(text[text.range(of: "since ")!.upperBound...])
        if text.hasPrefix("No change") { return (0, since) }
        let value = amount(in: text) ?? 0
        return (text.hasPrefix("Down") ? -value : value, since)
    }

    /// Swipes until the element is hittable and above the tab bar. Few queries per step: every
    /// `exists` / `frame` is a full accessibility snapshot of a screen with charts.
    private func scrollTo(_ element: XCUIElement) {
        let tabBarTop = app.tabBars.firstMatch.frame.minY
        for _ in 0..<10 {
            if element.exists && element.isHittable && (tabBarTop <= 0 || element.frame.maxY < tabBarTop) { return }
            app.swipeUp()
        }
    }

    private func openAccounts() {
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
    }

    private func openSettings() {
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
    }

    private func chooseDark() {
        openSettings()
        wait(id("settings.appearance")).tap()
        wait(app.buttons["Dark"]).tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        wait(app.buttons["Accounts"])
    }

    // MARK: ACC-1, ACC-2, ACC-6

    /// Sample data: under the Net worth headline a chart with the change in words; a tap opens
    /// Reports → Net worth, whose headline and "Now" row (the series' last point) equal the
    /// Accounts headline.
    func testAccountsPageShowsTheNetWorthChartAndOpensReports() {
        launch(sampleData: true)
        openAccounts()
        let headline = wait(combined("accounts.netWorth")).label
        let net = amount(in: headline)
        XCTAssertNotNil(net, headline)
        let row = wait(element(containing: " since ", .button))
        XCTAssertNotNil(change(in: row.label), "the change is in words: \(row.label)")
        XCTAssertTrue(app.staticTexts.containing(predicate("label MATCHES %@", #"(Up|Down|No change).* since [A-Z][a-z]{2} [0-9]{4}"#))
            .firstMatch.exists || row.label.contains(" since "), "the change line is shown as text")
        snap("01-accounts-net-worth-chart")

        row.tap()
        wait(app.navigationBars["Reports"])
        XCTAssertTrue(app.buttons["Net Worth"].isSelected, "opens the Net worth report")
        let reportHeadline = wait(element(containing: "Net worth, ")).label
        XCTAssertEqual(amount(in: reportHeadline, after: "Net worth, "), net, "Reports' last point = the headline")
        // CHART1: the "By month" rows are buttons that pick their month on the chart.
        let nowRow = element(containing: "Now, ", .button)
        scrollTo(nowRow)
        XCTAssertEqual(amount(in: nowRow.label), net, "the Now row = the headline: \(nowRow.label)")
        snap("02-reports-net-worth-from-accounts")
    }

    // MARK: ACC-3

    /// A fresh store (one account, started this month): no chart; the line says when it starts.
    func testFreshStoreSaysWhenTheChartStarts() {
        launch()
        openAccounts()
        let line = wait(app.staticTexts.containing(predicate("label BEGINSWITH %@", "Your net worth chart starts in ")).firstMatch)
        XCTAssertTrue(line.label.hasSuffix(". Each month and each balance update adds to it."), line.label)
        XCTAssertFalse(element(containing: " since ", .button).exists, "no change line without a chart")
        snap("03-accounts-chart-starts")
    }

    // MARK: ACC-7

    /// The Dashboard's Net worth row: sparkline + change text for the accounts in view. With the
    /// partner's filter it is the partner's series: here only Savings is Sam's, so the text equals
    /// Savings' own "Balance over time" text and the amount equals its balance.
    func testDashboardTrendFollowsThePersonFilter() {
        launch(sampleData: true)
        let everyone = element(containing: "Net worth, ", .button)
        scrollTo(everyone)
        XCTAssertNotNil(change(in: everyone.label), "Everyone: change in words: \(everyone.label)")
        snap("04-dashboard-net-worth-trend")

        openSettings()
        let partner = wait(app.textFields["settings.partnerName"])
        scrollListTo(partner)
        partner.tap()
        partner.typeText("Sam")
        app.navigationBars.buttons["More"].tap()
        wait(app.buttons["Accounts"]).tap()
        wait(button(beginsWith: "Savings")).tap()
        wait(app.navigationBars["Savings"])
        wait(id("accountDetail.edit")).tap()
        wait(app.buttons.containing(predicate("label BEGINSWITH %@", "Belongs to")).firstMatch).tap()
        wait(app.buttons["Sam"]).tap()
        app.navigationBars["Edit Account"].buttons["Save"].tap()
        waitGone(app.navigationBars["Edit Account"])
        let savingsBalance = amount(in: wait(id("accountDetail.balance").firstMatch).label)
        let savingsChange = wait(app.staticTexts["accountDetail.balanceChange"]).label
        XCTAssertNotNil(change(in: savingsChange), savingsChange)

        tab("Dashboard").tap()
        wait(id("household.filter")).tap()
        wait(app.buttons["Sam"]).tap()
        let sam = element(containing: "Net worth, ", .button)
        wait(sam)
        scrollTo(sam)
        XCTAssertEqual(amount(in: sam.label, after: "Net worth, "), savingsBalance, sam.label)
        XCTAssertEqual(change(in: sam.label)?.0, change(in: savingsChange)?.0, "Sam's series is Savings' series")
        XCTAssertEqual(change(in: sam.label)?.1, change(in: savingsChange)?.1)
        snap("05-dashboard-net-worth-trend-sam")
    }

    // MARK: ACC-8

    /// "Balance over time" on an investment account (values filled, derived points hollow) and on a
    /// checking account.
    func testAccountDetailShowsBalanceOverTime() {
        launch(sampleData: true)
        openAccounts()
        let brokerage = button(beginsWith: "Brokerage")
        scrollTo(brokerage)
        brokerage.tap()
        wait(app.navigationBars["Brokerage"])
        // Under the holdings, above the value history (a lazy list: scroll to it).
        let brokerageChange = app.staticTexts["accountDetail.balanceChange"]
        scrollTo(brokerageChange)
        // The grouped header draws in capitals; match its text without case.
        XCTAssertTrue(wait(app.staticTexts.containing(predicate("label ==[c] %@", "Balance over time")).firstMatch).exists)
        XCTAssertNotNil(change(in: wait(brokerageChange).label))
        XCTAssertTrue(element(containing: "Filled points: a value you entered").exists, "the legend for filled / hollow")
        snap("06-detail-investment-balance-over-time")
        app.navigationBars["Brokerage"].buttons.firstMatch.tap()
        wait(app.navigationBars["Accounts"])
        let checking = button(beginsWith: "Checking")
        for _ in 0..<6 where !checking.isHittable { app.swipeDown() }
        checking.tap()
        wait(app.navigationBars["Checking"])
        let caption = wait(app.staticTexts["accountDetail.balanceChange"]).label
        XCTAssertNotNil(change(in: caption), caption)
        XCTAssertFalse(element(containing: "Filled points").exists, "no recorded points on a checking account in A1")
        snap("07-detail-checking-balance-over-time")
    }

    // MARK: ACC-8a / CHART2 item 7

    /// Reports → Net worth: one short line is always visible; the dense explanation (how each
    /// account counts, the archived-accounts rule) is behind the info button, not on the screen.
    func testNetWorthExplanationBehindInfoButton() {
        launch(sampleData: true)
        tab("More").tap()
        wait(app.buttons["Reports"]).tap()
        wait(app.navigationBars["Reports"])
        wait(app.buttons["Net Worth"]).tap()

        let summary = app.staticTexts["reports.netWorthSummary"]
        XCTAssertEqual(wait(summary).label, "Assets minus debts at the end of each month.")
        XCTAssertFalse(element(containing: "Each account counts from the month it started").exists,
                       "the dense explanation is not on the main screen")
        snap("08-reports-net-worth-short-line")

        wait(app.buttons["reports.netWorthInfo"]).tap()
        XCTAssertTrue(wait(element(containing: "Each account counts from the month it started")).exists,
                      "the full explanation opens from the info button")
        XCTAssertTrue(element(containing: "Archived accounts count until their last transaction").exists,
                      "the archived-accounts rule moved into the About sheet")
        snap("09-reports-net-worth-about")
        app.buttons["Done"].tap()
        waitGone(element(containing: "Archived accounts count until their last transaction"))
    }

    // MARK: Screenshots: Accessibility XL and Dark

    /// Every new chart at Accessibility XL: the Accounts chart and text wrap, the Dashboard line sits
    /// under the change text, the detail chart.
    func testTrendChartsAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        let dashboard = element(containing: "Net worth, ", .button)
        scrollTo(dashboard)
        XCTAssertNotNil(change(in: dashboard.label))
        snap("10-dashboard-trend-ax-xl")
        openAccounts()
        let row = element(containing: " since ", .button)
        scrollTo(row)
        XCTAssertTrue(row.exists)
        snap("11-accounts-chart-ax-xl")
        // A3 made the page taller (Property, Loans): bring the row on screen with short drags, clear
        // of the navigation bar and the tab bar, before tapping (a whole-app swipe overshot it).
        let checking = listButton(beginsWith: "Checking")
        let navBar = app.navigationBars["Accounts"]
        for _ in 0..<20 {
            if checking.exists && checking.isHittable && checking.frame.minY > navBar.frame.maxY { break }
            if checking.exists && checking.frame.minY <= navBar.frame.maxY { dragListDown() } else { dragListUp() }
        }
        scrollListTo(checking)
        wait(checking).tap()
        wait(app.navigationBars["Checking"], timeout: 15)
        let caption = app.staticTexts["accountDetail.balanceChange"]
        scrollListTo(caption)
        XCTAssertTrue(caption.exists)
        snap("12-detail-chart-ax-xl")
    }

    /// Every new chart in Dark (colours from Theme: the accent line, hollow points on the row colour).
    func testTrendChartsInDark() {
        launch(sampleData: true)
        chooseDark()
        app.buttons["Accounts"].tap()
        wait(app.navigationBars["Accounts"])
        XCTAssertTrue(wait(element(containing: " since ", .button)).exists)
        snap("13-accounts-chart-dark")
        let brokerage = button(beginsWith: "Brokerage")
        scrollTo(brokerage)
        brokerage.tap()
        wait(app.navigationBars["Brokerage"])
        let change = app.staticTexts["accountDetail.balanceChange"]
        scrollTo(change)
        wait(change)
        snap("14-detail-chart-dark")
        tab("Dashboard").tap()
        let dashboard = element(containing: "Net worth, ", .button)
        scrollTo(dashboard)
        snap("15-dashboard-trend-dark")
    }
}
