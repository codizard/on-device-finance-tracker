import XCTest

/// Portfolio P3 — Performance (docs/requirements/PORTFOLIO.md §9, PRODUCT.md "P3 — as built"):
/// screenshots of the new screens. A Fidelity positions file (cost basis on VTI and VXUS, none on
/// BRK.B) → the account detail shows the gain for 2 of 3 holdings, "—" for BRK.B, the allocation,
/// and why the change over time needs a second value; the Accounts page has the Investments gain
/// line; Reports → Net worth has Investments over time; the Dashboard's Performance card is off
/// until turned on in Edit Dashboard.
final class PerformanceUITests: FinanceUITestCase {
    private func label(beginsWith text: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<14 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    /// Import / Export → "Import a file…" → Fidelity preview → a new account for the first file
    /// account → Import.
    private func importFidelity() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
        let row = id("importExport.importFile")
        for _ in 0..<12 where !(row.exists && row.isHittable) { app.swipeUp() }
        wait(row).tap()
        let nav = app.navigationBars["Import Positions"]
        let positions = app.buttons["Positions file from a brokerage"]
        let brokerage = app.buttons["Fidelity"]
        for _ in 0..<40 where !nav.exists {
            if positions.exists && positions.isHittable { positions.tap() }
            else if brokerage.exists && brokerage.isHittable { brokerage.tap() }
            else if app.navigationBars["Which app or bank is this file from?"].exists { app.swipeUp() }
            else { usleep(250_000) }
        }
        wait(nav)
        let menu = wait(id("positions.target.0"))
        scrollTo(menu)
        menu.tap()
        wait(label(beginsWith: "New investment account")).tap()
        sleep(1)
        id("positions.import").tap()
        waitGone(nav)
        app.navigationBars["Import / Export"].buttons.firstMatch.tap()
    }

    func testPerformanceScreens() {
        launch(importFile: "positions-fidelity.csv")
        importFidelity()

        // Accounts → Investments: the gain line.
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
        let gainLine = id("accounts.investmentsGain")
        scrollTo(gainLine)
        XCTAssertTrue(wait(gainLine).label.contains("Gain for 2 of 3 holdings"), gainLine.label)
        snap("01-accounts-investments-gain")

        // The account detail: holdings with their gain or "—", Performance, Allocation, Change.
        scrollTo(label(beginsWith: "Individual"))
        wait(label(beginsWith: "Individual")).tap()
        wait(app.navigationBars["Individual"])
        let brk = app.descendants(matching: .any).matching(identifier: "accountDetail.holding")
            .containing(NSPredicate(format: "label BEGINSWITH %@", "BRK.B")).firstMatch
        scrollTo(brk)
        XCTAssertTrue(brk.label.contains("no cost basis in the file"), brk.label)
        snap("02-detail-holdings-gains")
        let summary = id("accountDetail.gainSummary")
        scrollTo(summary)
        XCTAssertTrue(summary.label.contains("Gain for 2 of 3 holdings"), summary.label)
        snap("03-detail-performance")
        let allocation = id("accountDetail.allocationRow").firstMatch
        scrollTo(allocation)
        snap("04-detail-allocation")
        let missing = id("accountDetail.changeMissing")
        scrollTo(missing)
        XCTAssertTrue(missing.label.hasPrefix("Needs two recorded values"), missing.label)
        snap("05-detail-change-missing")

        // Reports → Net worth → Investments over time.
        app.navigationBars["Individual"].buttons.firstMatch.tap()
        app.navigationBars["Accounts"].buttons.firstMatch.tap()
        wait(app.buttons["Reports"]).tap()
        wait(app.buttons["Net Worth"]).tap()
        let total = id("reports.investmentsTotal")
        scrollTo(total)
        wait(total)
        snap("06-reports-investments-over-time")
        scrollTo(id("reports.allocationRow").firstMatch)
        snap("07-reports-allocation")

        // Dashboard: no Performance card until it is turned on.
        tab("Dashboard").tap()
        let edit = id("dashboard.edit")
        scrollTo(edit)
        XCTAssertFalse(id("dashboard.card.performance").exists, "off by default")
        edit.tap()
        wait(app.navigationBars["Edit Dashboard"])
        let toggle = id("dashboardEdit.toggle.performance")
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "0")
        let control = toggle.switches.firstMatch
        control.exists ? control.tap() : toggle.tap()
        snap("08-editor-performance-on")
        id("dashboardEdit.done").tap()
        waitGone(app.navigationBars["Edit Dashboard"])
        let card = id("dashboard.card.performance")
        for _ in 0..<12 where !card.exists { app.swipeUp() }
        XCTAssertTrue(wait(card).exists)
        snap("09-dashboard-performance-card")
    }
}
