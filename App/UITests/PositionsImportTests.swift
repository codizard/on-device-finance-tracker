import XCTest

/// Portfolio P2a — holdings from a positions file (docs/requirements/PORTFOLIO.md §14.7, §14.11).
/// The file picker is replaced by `-UITestImportFile` (DEBUG only): fixtures in `App/TestFixtures`
/// (hand-written in the shapes of the FinanceCore fixtures, "best known layout").
final class PositionsImportTests: FinanceUITestCase {
    private func label(beginsWith text: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func text(beginsWith text: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func text(contains text: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Holding rows (one combined VoiceOver element each): whichever element type SwiftUI made them.
    private var holdingRows: XCUIElementQuery {
        let other = app.otherElements.matching(identifier: "accountDetail.holding")
        return other.count > 0 ? other : app.staticTexts.matching(identifier: "accountDetail.holding")
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !element.isHittable { app.swipeUp() }
    }

    private func openImportExport() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
    }

    /// Import / Export → "Import a file…" → the preview. The file says which brokerage it is from
    /// (IMP-37); a file that doesn't asks "Which brokerage?" (or, if it isn't recognised at all,
    /// "Which app or bank…?" first) — then `preset` is chosen.
    private func startImport(_ preset: String) {
        let row = id("importExport.importFile")
        // A lazy list doesn't create off-screen rows (the AX XL screen is long): scroll until it exists.
        for _ in 0..<12 where !(row.exists && row.isHittable) { app.swipeUp() }
        wait(row).tap()
        let nav = app.navigationBars["Import Positions"]
        let positions = app.buttons["Positions file from a brokerage"]
        let brokerage = app.buttons[preset]
        for _ in 0..<40 where !nav.exists {
            if positions.exists && positions.isHittable { positions.tap() }
            else if brokerage.exists && brokerage.isHittable { brokerage.tap() }
            // I3 made "Which app or bank…?" long: the positions row is below the fold.
            else if app.navigationBars["Which app or bank is this file from?"].exists { app.swipeUp() }
            else { usleep(250_000) }
        }
        wait(nav)
    }

    /// Opens the target menu of file account `index` and picks the option starting with `option`.
    private func chooseTarget(_ index: Int, _ option: String) {
        let menu = wait(id("positions.target.\(index)"))
        scrollTo(menu)
        menu.tap()
        wait(label(beginsWith: option)).tap()
        sleep(1)
    }

    private func importAndWaitGone() {
        XCTAssertTrue(id("positions.import").isEnabled)
        id("positions.import").tap()
        waitGone(app.navigationBars["Import Positions"])
    }

    /// PORT-P2-11…14, -17…20: Fidelity two-account file → preview (nothing matches: Skip, Import
    /// off) → New for one → Import; the same file again the same day: that account is pre-selected
    /// by its import key and the preview says what it replaces → New for the other → Import. The
    /// detail lists the 5 holdings once, largest first, cash and pending in text, with the footer;
    /// the value is "From file" and deleting it names its holdings.
    func testFidelityImportThenSameDayReimport() {
        launch(importFile: "positions-fidelity.csv")
        openImportExport()
        startImport("Fidelity")
        XCTAssertEqual(wait(id("positions.dateSource")).label, "From the file.")
        XCTAssertTrue(text(beginsWith: "Fidelity …5678 · Individual").exists || app.staticTexts["FIDELITY …5678 · INDIVIDUAL"].exists
                      || text(contains: "…5678").exists, "masked id shown")
        XCTAssertFalse(text(contains: "Z12345678").exists, "never the full account number")
        XCTAssertTrue(id("positions.count.0").label.hasPrefix("5 holdings · $77,327.22"), id("positions.count.0").label)
        XCTAssertFalse(id("positions.import").isEnabled, "nothing has a target yet")
        chooseTarget(0, "New investment account")
        snap("01-preview-first-import")
        importAndWaitGone()
        XCTAssertEqual(wait(id("importExport.positionsResult")).label, "Imported 5 holdings into 1 account for Oct 12.")

        // Same file, same day.
        startImport("Fidelity")
        XCTAssertTrue(wait(id("positions.target.0")).label.contains("Individual · Me")
                      || (id("positions.target.0").value as? String ?? "").contains("Individual · Me"),
                      "pre-selected by the import key: \(id("positions.target.0").label)")
        XCTAssertTrue(wait(id("positions.fact.0")).label.hasPrefix("Replaces the Oct 12 import"), id("positions.fact.0").label)
        chooseTarget(1, "New investment account")
        snap("02-preview-reimport")
        importAndWaitGone()
        XCTAssertEqual(wait(id("importExport.positionsResult")).label, "Imported 7 holdings into 2 accounts for Oct 12.")

        // Detail of "Individual".
        app.navigationBars["Import / Export"].buttons.firstMatch.tap()
        wait(app.buttons["Accounts"]).tap()
        // Investments sit below the net worth chart (A1): scroll to them.
        wait(app.navigationBars["Accounts"])
        scrollTo(label(beginsWith: "Individual"))
        wait(label(beginsWith: "Individual")).tap()
        wait(app.navigationBars["Individual"])
        XCTAssertTrue(id("accountDetail.balance").firstMatch.label.contains("77,327.22"))
        wait(holdingRows.firstMatch)
        XCTAssertEqual(holdingRows.count, 5, "replaced, not duplicated")
        let order = (0..<holdingRows.count).map { holdingRows.element(boundBy: $0).label }
        XCTAssertEqual(order.map { String($0.prefix(while: { $0 != "," })) }, ["VTI", "VXUS", "Cash", "BRK.B", "Pending activity"])
        XCTAssertTrue(order[0].contains("212.5 shares at $245.20"), order[0])
        XCTAssertTrue(order[0].contains("value $52,105.00"), order[0])
        XCTAssertTrue(order[1].contains("331.12345678 shares"), order[1])
        XCTAssertTrue(order[2].contains("HELD IN MONEY MARKET (SPAXX)"), order[2])
        XCTAssertTrue(order[4].contains("negative $120.00"), order[4])
        XCTAssertTrue(text(beginsWith: "From a Fidelity positions file. Values are from the file, not live prices.").exists)
        snap("03-detail-holdings")

        let history = app.buttons.matching(identifier: "accountDetail.value")
        // The value history is below the holdings and "Balance over time" (A1): scroll to it first.
        scrollTo(history.firstMatch)
        let row = wait(history.firstMatch)
        scrollTo(row)
        XCTAssertTrue(row.label.contains("from a positions file"), row.label)
        snap("04-detail-history")
        row.swipeLeft()
        wait(app.buttons["Delete"]).tap()
        XCTAssertTrue(wait(text(contains: "and its 5 holdings")).exists, "the confirmation names the holdings")
        snap("05-delete-confirmation")
    }

    /// PORT-P2-8: a Vanguard file has no date — the preview says so and asks (today by default);
    /// Cancel writes nothing.
    func testVanguardAsksForTheDate() {
        launch(importFile: "positions-vanguard.csv")
        openImportExport()
        startImport("Vanguard")
        XCTAssertEqual(wait(id("positions.dateSource")).label, "The file has no date. Choose the day these positions are from.")
        XCTAssertTrue(text(contains: "Vanguard …5678").exists)
        XCTAssertTrue(text(contains: "Vanguard …4321").exists)
        snap("06-vanguard-date")
        id("positions.cancel").tap()
        waitGone(app.navigationBars["Import Positions"])
        XCTAssertFalse(id("importExport.positionsResult").exists, "nothing imported")
    }

    /// PORT-P2-9, -20, -25: from the Update Values sheet (first row), a Generic file shows its column
    /// mapping; targets say whose account it is (the partner's 401(k)); the result line shows there.
    func testGenericFromUpdateValuesShowsMappingAndOwner() {
        launch(sampleData: true, importFile: "positions-generic.csv")
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        let partner = wait(app.textFields["settings.partnerName"])
        scrollListTo(partner)
        partner.tap()
        partner.typeText("Sam")
        app.navigationBars.buttons["More"].tap()
        wait(app.buttons["Accounts"]).tap()
        // Investments sit below the net worth chart (A1): scroll to them.
        wait(app.navigationBars["Accounts"])
        scrollTo(label(beginsWith: "401(k)"))
        wait(label(beginsWith: "401(k)")).tap()
        wait(id("accountDetail.edit")).tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Belongs to")).firstMatch).tap()
        wait(app.buttons["Sam"]).tap()
        app.navigationBars["Edit Account"].buttons["Save"].tap()
        wait(app.navigationBars["401(k)"]).buttons.firstMatch.tap()
        wait(app.navigationBars["Accounts"])

        let update = id("accounts.updateValues")
        scrollTo(update)
        update.tap()
        wait(app.navigationBars["Update Values"])
        wait(id("values.importPositions")).tap()
        wait(app.buttons["Other"]).tap()
        wait(app.navigationBars["Import Positions"])
        XCTAssertTrue(wait(app.staticTexts["Value ← Ending Balance"]).exists)
        XCTAssertTrue(app.staticTexts["Quantity ← Units"].exists)
        XCTAssertTrue(app.staticTexts["Name ← Fund"].exists)
        XCTAssertEqual(id("positions.dateSource").label, "From the file.")
        let menu = wait(id("positions.target.0"))
        menu.tap()
        XCTAssertTrue(wait(app.buttons["401(k) · Sam"]).exists, "the owner is on every target")
        XCTAssertTrue(app.buttons["Brokerage · Me"].exists)
        snap("07-generic-targets")
        app.buttons["401(k) · Sam"].tap()
        sleep(1)
        let mapping = app.staticTexts["Value ← Ending Balance"]
        scrollTo(mapping)
        snap("08-generic-mapping")
        importAndWaitGone()
        XCTAssertEqual(wait(id("values.importResult")).label, "Imported 2 holdings into 1 account for Oct 10.")
        snap("09-update-values-result")
    }

    /// PORT-P2-28: a file with no positions → "Which app or bank…?" (IMP-4: not recognised) →
    /// Positions → Fidelity → the empty state with the reason; Import stays off.
    func testBadFileShowsEmptyState() {
        launch(importFile: "positions-bad.csv")
        openImportExport()
        startImport("Fidelity")
        XCTAssertEqual(wait(id("positions.failure")).label,
                       "No positions found in this file for the Fidelity format. Try Other.")
        XCTAssertTrue(text(beginsWith: "Line 1: No header row").exists)
        XCTAssertFalse(id("positions.import").isEnabled)
        snap("10-bad-file")
    }

    /// PORT-P2-26: the sample Brokerage's latest value has 5 holdings, fractional shares shown.
    func testSampleBrokerageHoldings() {
        launch(sampleData: true)
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        // Investments sit below the net worth chart (A1): scroll to them.
        wait(app.navigationBars["Accounts"])
        scrollTo(label(beginsWith: "Brokerage"))
        wait(label(beginsWith: "Brokerage")).tap()
        wait(app.navigationBars["Brokerage"])
        wait(holdingRows.firstMatch)
        XCTAssertEqual(holdingRows.count, 5)
        let labels = (0..<holdingRows.count).map { holdingRows.element(boundBy: $0).label }
        let apple = labels.first { $0.hasPrefix("AAPL") } ?? ""
        XCTAssertNotNil(apple.range(of: #"\d\.\d{5,8} shares at \$"#, options: .regularExpression), apple)
        XCTAssertTrue(labels.contains { $0.hasPrefix("Cash") }, "\(labels)")
        XCTAssertFalse(app.buttons.matching(identifier: "accountDetail.holding").firstMatch.exists, "holdings are read-only")
        snap("11-sample-holdings")
    }

    /// PORT-P2-27: at Accessibility XL the holdings wrap and stack, and the preview's Import is
    /// reachable.
    func testAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL", importFile: "positions-fidelity.csv")
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        let brokerage = label(beginsWith: "Brokerage")
        scrollTo(brokerage)
        brokerage.tap()
        wait(app.navigationBars["Brokerage"])
        let first = wait(holdingRows.firstMatch)
        scrollTo(first)
        snap("12-holdings-ax-xl")
        app.navigationBars["Brokerage"].buttons.firstMatch.tap()
        wait(app.navigationBars["Accounts"]).buttons.firstMatch.tap()
        wait(app.buttons["Import / Export"]).tap()
        startImport("Fidelity")
        XCTAssertTrue(id("positions.import").isHittable, "Import is in the bar")
        chooseTarget(0, "Brokerage · Me")
        XCTAssertTrue(id("positions.import").isEnabled)
        snap("13-preview-ax-xl")
    }

    /// PORT-P2-17 coverage (sign-off finding 3): a 26-row file → the detail shows 25 and "Show all
    /// 26" → the pushed list → Back, from the More stack AND the Dashboard stack (value-based
    /// `AccountRoute.holdings`); a value typed by hand on the imported day → the mismatch line; an
    /// older file onto that account → "Older than the … value".
    func testShowAllHoldingsMismatchAndOlderFile() {
        launch(importFiles: ["positions-vanguard-26.csv", "positions-fidelity.csv"])
        openImportExport()
        startImport("Vanguard")      // no date in the file: today
        XCTAssertTrue(id("positions.chooseHint").exists, "says why Import is off")
        chooseTarget(0, "New investment account")
        XCTAssertFalse(id("positions.chooseHint").exists)
        importAndWaitGone()
        XCTAssertTrue(wait(id("importExport.positionsResult")).label.hasPrefix("Imported 26 holdings into 1 account"))

        // More stack.
        app.navigationBars["Import / Export"].buttons.firstMatch.tap()
        wait(app.buttons["Accounts"]).tap()
        wait(label(beginsWith: "Vanguard …2222")).tap()
        wait(app.navigationBars["Vanguard …2222"])
        let showAll = id("accountDetail.showAllHoldings")
        for _ in 0..<15 where !(showAll.exists && showAll.isHittable) { app.swipeUp() }
        XCTAssertEqual(wait(showAll).label, "Show all 26")
        snap("14-show-all-26")
        showAll.tap()
        wait(app.navigationBars["Vanguard …2222 holdings"])
        wait(holdingRows.firstMatch)
        snap("15-holdings-list")
        app.navigationBars["Vanguard …2222 holdings"].buttons.firstMatch.tap()
        wait(app.navigationBars["Vanguard …2222"])

        // A value typed by hand for the same day: the holdings no longer add up to it.
        for _ in 0..<15 where !id("accountDetail.updateValue").exists { app.swipeDown() }
        wait(id("accountDetail.updateValue")).tap()
        let field = wait(app.textFields["values.field.Vanguard …2222"])
        focus(field)
        field.typeText("1000")
        id("values.save").tap()
        waitGone(app.navigationBars["Update Value"])
        let mismatch = id("accountDetail.holdingsMismatch")
        for _ in 0..<15 where !(mismatch.exists && mismatch.isHittable) { app.swipeUp() }
        XCTAssertTrue(wait(mismatch).label.hasPrefix("Holdings add up to $"), mismatch.label)
        XCTAssertTrue(mismatch.label.contains("is $1,000.00."), mismatch.label)
        snap("16-mismatch")

        // Dashboard stack: the same pushed list, then Back.
        tab("Dashboard").tap()
        let row = label(beginsWith: "Vanguard …2222")
        for _ in 0..<12 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        wait(app.navigationBars["Vanguard …2222"])
        for _ in 0..<15 where !(showAll.exists && showAll.isHittable) { app.swipeUp() }
        wait(showAll).tap()
        wait(app.navigationBars["Vanguard …2222 holdings"]).buttons.firstMatch.tap()
        wait(app.navigationBars["Vanguard …2222"]).buttons.firstMatch.tap()
        wait(app.navigationBars["Dashboard"])

        // An older file (Oct 12) onto this account: history only.
        tab("More").tap()
        sleep(1)
        tab("More").tap()            // the selected tab again: back to More's root
        wait(app.buttons["Import / Export"]).tap()
        startImport("Fidelity")
        chooseTarget(0, "Vanguard …2222 · Me")
        let fact = wait(id("positions.fact.0"))
        XCTAssertTrue(fact.label.hasPrefix("Older than the "), fact.label)
        XCTAssertTrue(fact.label.hasSuffix("value; the account balance won't change"), fact.label)
        snap("17-older-than")
    }
}
