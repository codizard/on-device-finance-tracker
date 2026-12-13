import XCTest

/// Iteration B — configurable Dashboard (docs/requirements/THEMES_AND_DASHBOARD.md §5, DASH-1…12).
final class DashboardEditTests: FinanceUITestCase {
    /// Movable cards in the default order (DASH-10) that are shown by default.
    private let defaultOrder = ["scanReceipt", "month", "comparison", "upcoming", "topCategories", "accounts",
                                "investments"]
    /// Cards after them, off until the user turns them on (`DashboardCard.isShownByDefault`).
    private let hiddenByDefault = ["performance", "cashAhead", "subscriptions", "whatChanged", "household"]

    /// A typed query scoped to the editor's list: an `.any` / whole-app query repeated per scroll step
    /// floods XCTest's log until the app is quarantined ("lost connection", SESSION_HANDOFF §5).
    private func toggle(_ card: String) -> XCUIElement { topList.switches["dashboardEdit.toggle.\(card)"] }

    private func isOn(_ toggle: XCUIElement) -> Bool { (toggle.value as? String) == "1" }

    /// Taps the switch itself (a tap on the row's centre lands on the label).
    private func flip(_ toggle: XCUIElement) {
        let control = toggle.switches.firstMatch
        control.exists ? control.tap() : toggle.tap()
    }

    /// Dashboard → bottom → Edit Dashboard → the editor's sheet.
    private func openEditor(file: StaticString = #filePath, line: UInt = #line) {
        let edit = id("dashboard.edit")
        for _ in 0..<12 where !edit.isHittable { app.swipeUp() }
        wait(edit, file: file, line: line).tap()
        wait(app.navigationBars["Edit Dashboard"], file: file, line: line)
    }

    private func closeEditor() {
        id("dashboardEdit.done").tap()
        waitGone(app.navigationBars["Edit Dashboard"])
        scrollDashboardToTop()
    }

    private func scrollDashboardToTop() {
        let title = app.navigationBars["Dashboard"]
        wait(title)
        for _ in 0..<6 { app.swipeDown() }
    }

    /// Drags the editor's list (not a whole-screen swipe: that can dismiss the sheet) until `element`
    /// is hittable. The list is lazy: a row far off screen is not in the tree at all.
    private func scrollEditor(to element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let list = topList
        func drag(_ from: CGFloat, _ to: CGFloat) {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)))
        }
        for _ in 0..<8 where !(element.exists && element.isHittable) { drag(0.8, 0.3) }   // down the list
        for _ in 0..<12 where !(element.exists && element.isHittable) { drag(0.3, 0.8) }  // back up
        XCTAssertTrue(element.exists && element.isHittable, "reached \(element)", file: file, line: line)
    }

    /// Back to the top of the editor (the fixed review row).
    private func scrollEditorToTop() { scrollEditor(to: id("dashboardEdit.fixed.review")) }

    /// Ids of the editor's toggles, top to bottom.
    private func editorOrder() -> [String] {
        defaultOrder.filter { toggle($0).exists }.sorted { toggle($0).frame.minY < toggle($1).frame.minY }
    }

    /// Drags a card's reorder handle onto another card's row (List edit mode).
    private func drag(_ card: String, onto target: String) {
        let handle = app.cells.containing(.switch, identifier: "dashboardEdit.toggle.\(card)")
            .buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Reorder")).firstMatch
        wait(handle)
        let destination = toggle(target)
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.8, thenDragTo: destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// Swipes through the whole Dashboard; true if `element` existed at any point.
    private func appearsOnDashboard(_ element: XCUIElement) -> Bool {
        scrollDashboardToTop()
        let edit = id("dashboard.edit")
        for _ in 0..<12 {
            if element.exists { return true }
            if edit.isHittable { break }
            app.swipeUp()
        }
        return element.exists
    }

    // MARK: DASH-1

    func testEditDashboardIsTheLastRowAndTheOnlyEntry() {
        launch(sampleData: true)
        let edit = id("dashboard.edit")
        for _ in 0..<12 where !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.isHittable, "Edit Dashboard at the bottom")
        let investments = id("dashboard.card.investments")
        if investments.exists { XCTAssertLessThan(investments.frame.minY, edit.frame.minY, "after the last card") }
        let lastRows = app.collectionViews.firstMatch.cells
        XCTAssertEqual(lastRows.element(boundBy: lastRows.count - 1).buttons["dashboard.edit"].exists, true,
                       "the last row")
        snap("01-edit-button-last-row")

        // Not in Settings (or More): no row or button mentions the Dashboard there (the tab bar's
        // own "Dashboard" button and the Dashboard tab's rows, kept in the tree, aren't on screen).
        tab("More").tap()
        wait(app.navigationBars["More"])
        let dashboardRows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND label != %@",
                                                             "Dashboard", "Dashboard"))
        func onScreen() -> [String] { dashboardRows.allElementsBoundByIndex.filter(\.isHittable).map(\.label) }
        XCTAssertEqual(onScreen(), [], "More has no Dashboard row")
        wait(app.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
        for _ in 0..<8 {
            XCTAssertEqual(onScreen(), [], "Settings has no Dashboard row")
            app.swipeUp()
        }
    }

    // MARK: DASH-2

    func testEditorListsCardsInOrderAndHidingApplies() {
        launch(sampleData: true)
        openEditor()
        XCTAssertEqual(editorOrder(), defaultOrder, "every card, in the current order")
        for card in defaultOrder { XCTAssertTrue(isOn(toggle(card)), "\(card) shown by default") }
        XCTAssertTrue(app.staticTexts["Spending vs last month"].exists, "plain names")
        snap("02-editor-default")
        flip(toggle("comparison"))
        XCTAssertFalse(isOn(toggle("comparison")))
        closeEditor()
        XCTAssertTrue(id("dashboard.card.month").exists)
        XCTAssertFalse(appearsOnDashboard(id("dashboard.card.comparison")), "hidden card is gone")
        snap("03-comparison-hidden")
    }

    // MARK: DASH-3

    func testDragReorderMovesAccountsUpOnTheDashboard() {
        launch(sampleData: true, reviewItem: true)
        openEditor()
        drag("accounts", onto: "scanReceipt")
        XCTAssertEqual(editorOrder().first, "accounts", "dragged to the first movable place")
        snap("04-editor-after-drag")
        closeEditor()
        let review = wait(id("dashboard.card.review"))
        let accounts = wait(id("dashboard.card.accounts"))
        let scan = wait(id("dashboard.scanReceipt"))
        XCTAssertLessThan(review.frame.minY, accounts.frame.minY, "review stays first")
        XCTAssertLessThan(accounts.frame.minY, scan.frame.minY, "accounts right after the review card")
        snap("05-dashboard-accounts-first")
    }

    // MARK: DASH-4

    func testResetToDefaultAfterOneConfirmation() {
        launch(sampleData: true)
        openEditor()
        drag("accounts", onto: "scanReceipt")
        flip(toggle("upcoming"))
        XCTAssertNotEqual(editorOrder(), defaultOrder)
        // A card that is off by default, turned on: Reset turns it off again.
        let cashAhead = toggle("cashAhead")
        scrollEditor(to: cashAhead)
        XCTAssertFalse(isOn(cashAhead), "off by default")
        flip(cashAhead)
        XCTAssertTrue(isOn(cashAhead))

        // Cancel keeps the changes.
        let reset = id("dashboardEdit.reset")
        scrollEditor(to: reset)
        reset.tap()
        wait(app.sheets.buttons["Cancel"]).tap()
        XCTAssertTrue(isOn(toggle("cashAhead")))
        scrollEditorToTop()
        XCTAssertFalse(isOn(toggle("upcoming")))

        scrollEditor(to: reset)
        reset.tap()
        snap("06-reset-confirmation")
        wait(app.sheets.buttons["Reset to Default"]).tap()
        waitGone(app.sheets.firstMatch)
        // Still at the bottom: the cards that are off by default are the last rows, above Reset.
        scrollEditor(to: toggle(hiddenByDefault[0]))
        for card in hiddenByDefault {
            XCTAssertTrue(toggle(card).exists, card)
            XCTAssertFalse(isOn(toggle(card)), "\(card) off again (off by default)")
        }
        scrollEditorToTop()
        XCTAssertEqual(editorOrder(), defaultOrder, "default order")
        for card in defaultOrder { XCTAssertTrue(isOn(toggle(card)), "\(card) shown again") }
        closeEditor()
        XCTAssertTrue(appearsOnDashboard(id("dashboard.card.upcoming")))
        XCTAssertFalse(appearsOnDashboard(id("dashboard.card.cashAhead")), "Cash ahead hidden again")
    }

    // MARK: DASH-5

    func testReviewCardIsFixedAndFirst() {
        launch(sampleData: true, reviewItem: true)
        XCTAssertTrue(wait(id("dashboard.card.review")).exists, "sample data with a transaction to review")
        openEditor()
        XCTAssertFalse(toggle("review").exists, "no toggle for the review card")
        let fixed = wait(id("dashboardEdit.fixed.review"))
        XCTAssertTrue(fixed.label.contains("always shown when something needs a check"), fixed.label)
        XCTAssertEqual(app.cells.containing(.staticText, identifier: "dashboardEdit.fixed.review")
            .buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Reorder")).count, 0, "no handle")
        XCTAssertLessThan(fixed.frame.minY, toggle("scanReceipt").frame.minY)
        drag("topCategories", onto: "scanReceipt")
        closeEditor()
        let review = wait(id("dashboard.card.review"))
        XCTAssertLessThan(review.frame.minY, wait(id("dashboard.card.topCategories")).frame.minY)
        snap("07-review-first")
    }

    func testScanReceiptCardCanBeHiddenAndTheFormKeepsScan() {
        launch(sampleData: true)
        XCTAssertTrue(wait(id("dashboard.scanReceipt")).exists)
        openEditor()
        flip(toggle("scanReceipt"))
        closeEditor()
        XCTAssertFalse(appearsOnDashboard(id("dashboard.scanReceipt")), "scan card gone")
        tab("Add").tap()
        XCTAssertTrue(wait(id("entry.scanReceipt")).exists, "the entry form keeps Scan Receipt")
        snap("08-entry-form-scan-row")
    }

    // MARK: DASH-6 / DASH-7

    func testConditionalCardsKeepTheirConditionsOnAnEmptyStore() {
        launch()
        let welcome = wait(id("dashboard.welcome"))
        // Checked before the card searches below scroll the Dashboard (a lazy list drops the top card).
        XCTAssertTrue(welcome.exists, "the welcome card is on an empty store")
        XCTAssertFalse(appearsOnDashboard(id("dashboard.card.comparison")), "no transactions → no comparison")
        XCTAssertFalse(appearsOnDashboard(id("dashboard.card.investments")), "no investment account → no card")
        XCTAssertFalse(appearsOnDashboard(id("dashboard.card.review")))
        openEditor()
        scrollEditor(to: toggle("comparison"))   // a lazy list: on a smaller screen the row may not exist yet
        XCTAssertTrue(isOn(toggle("comparison")), "shown in the editor although not on the Dashboard")
        XCTAssertTrue(toggle("comparison").label.contains("Shows once you have transactions"), toggle("comparison").label)
        snap("09-editor-empty-store")
        scrollEditor(to: toggle("investments"))
        XCTAssertTrue(isOn(toggle("investments")), "investments is on by default")
        XCTAssertTrue(toggle("investments").label.contains("Shows once you have an investment account"),
                      toggle("investments").label)
        // The cards that are off by default say their condition too.
        let captions = ["performance": "Shows once you have holdings from a positions file",
                        "cashAhead": "Shows once you have a checking, savings or cash account",
                        "subscriptions": "Shows once a recurring charge is found",
                        "whatChanged": "Shows after three months of history",
                        "household": "Shows once your partner's name is set"]
        for card in hiddenByDefault {
            let row = toggle(card)
            scrollEditor(to: row)
            XCTAssertFalse(isOn(row), "\(card) off by default")
            XCTAssertTrue(row.label.contains(captions[card]!), row.label)
        }
        snap("09b-editor-empty-store-bottom")
    }

    func testWelcomeIsFirstOnAnEmptyStoreWhateverTheLayout() {
        launch()
        openEditor()
        drag("accounts", onto: "scanReceipt")
        XCTAssertEqual(editorOrder().first, "accounts")
        closeEditor()
        let welcome = wait(id("dashboard.welcome"))
        let accounts = wait(id("dashboard.card.accounts"))
        XCTAssertLessThan(welcome.frame.minY, accounts.frame.minY, "welcome first")
        snap("10-empty-store-welcome-first")
    }

    // MARK: DASH-8

    func testAllCardsHidden() {
        launch(sampleData: true)
        openEditor()
        for card in defaultOrder { flip(toggle(card)) }
        for card in defaultOrder { XCTAssertFalse(isOn(toggle(card)), card) }
        closeEditor()
        XCTAssertTrue(wait(id("dashboard.allHidden")).exists)
        XCTAssertEqual(id("dashboard.allHidden").label, "All cards are hidden.")
        XCTAssertTrue(id("dashboard.edit").isHittable, "the way back is right there")
        XCTAssertFalse(id("dashboard.card.month").exists)
        XCTAssertFalse(id("dashboard.scanReceipt").exists)
        snap("11-all-hidden")
    }

    /// DASH-8 with the review card showing (it can't be hidden): the line says what is left out.
    func testAllOtherCardsHiddenWhenTheReviewCardShows() {
        launch(sampleData: true, reviewItem: true)
        openEditor()
        for card in defaultOrder { flip(toggle(card)) }
        closeEditor()
        let review = wait(id("dashboard.card.review"))
        let line = wait(id("dashboard.allHidden"))
        XCTAssertEqual(line.label, "All other cards are hidden.")
        XCTAssertLessThan(review.frame.minY, line.frame.minY)
        XCTAssertTrue(id("dashboard.edit").isHittable)
        snap("11b-all-other-hidden")
    }

    // MARK: DASH-9

    func testOneLayoutForTheHousehold() {
        launch(sampleData: true)
        openEditor()
        flip(toggle("upcoming"))
        closeEditor()

        // Partner "Sam" owns the credit card (as HouseholdTests).
        tab("More").tap()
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
        // A tab tap while the edit sheet is still dismissing is lost: wait until it is gone and the
        // account detail is back, then switch tabs and wait for the Dashboard.
        waitGone(app.navigationBars["Edit Account"])
        wait(app.navigationBars["Credit Card"])

        tab("Dashboard").tap()
        wait(app.navigationBars["Dashboard"])
        wait(id("household.filter")).tap()
        wait(app.buttons["Sam"]).tap()
        XCTAssertEqual(wait(id("household.filter")).label, "Showing Sam")
        XCTAssertFalse(appearsOnDashboard(id("dashboard.card.upcoming")), "still hidden under Sam")
        let accounts = id("dashboard.card.accounts")
        XCTAssertTrue(appearsOnDashboard(accounts))
        XCTAssertEqual(accounts.label.uppercased(), "ACCOUNTS · SAM (1)", "content follows the person (F1: with the count)")
        snap("12-sam-same-layout")
    }

    // MARK: DASH-10

    func testDefaultLayoutIsTodaysOrder() {
        launch(sampleData: true)
        let order = ["dashboard.scanReceipt", "dashboard.card.month", "dashboard.card.comparison",
                     "dashboard.card.upcoming", "dashboard.card.topCategories", "dashboard.card.accounts",
                     "dashboard.card.investments", "dashboard.edit"]
        snap("13-default-top")
        // Walk down: each card appears below the previous one (positions compared on the same screen).
        var seen: [String] = []
        for _ in 0..<12 {
            let visible = order.filter { id($0).exists && id($0).isHittable }
            for v in visible where !seen.contains(v) { seen.append(v) }
            if id("dashboard.edit").isHittable { break }
            app.swipeUp()
        }
        XCTAssertEqual(seen, order, "default order, every card shown")
        snap("14-default-bottom")
    }

    // MARK: Storage (§6)

    func testLayoutSurvivesRelaunchAndTestsResetIt() {
        launch(sampleData: true)
        openEditor()
        flip(toggle("comparison"))
        closeEditor()
        app.terminate()
        launch(sampleData: true, keepPreferences: true)
        openEditor()
        XCTAssertFalse(isOn(toggle("comparison")), "kept across a relaunch")
        app.terminate()
        launch(sampleData: true)
        openEditor()
        XCTAssertTrue(isOn(toggle("comparison")), "a fresh test launch starts from the default layout")
    }

    // MARK: DASH-12

    func testEditorAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        openEditor()
        let fixed = wait(id("dashboardEdit.fixed.review"))
        XCTAssertTrue(fixed.label.hasPrefix("To review"), fixed.label)
        let scan = wait(toggle("scanReceipt"))
        XCTAssertTrue(scan.label.contains("Scan Receipt"), scan.label)
        XCTAssertEqual(scan.value as? String, "1", "state is read (On)")
        snap("15-editor-ax-xl-top")
        let reset = id("dashboardEdit.reset")
        let list = app.collectionViews.firstMatch
        for _ in 0..<10 where !reset.isHittable {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        }
        XCTAssertTrue(reset.isHittable, "Reset reachable at Accessibility XL")
        snap("16-editor-ax-xl-bottom")
        let investments = toggle("investments")
        scrollEditor(to: investments)
        XCTAssertEqual(investments.value as? String, "1", "state is read (On)")
        flip(investments)
        XCTAssertEqual(investments.value as? String, "0", "state is read (Off)")
        let household = toggle("household")
        scrollEditor(to: household)
        XCTAssertTrue(household.label.contains("Shows once your partner's name is set"), household.label)
        XCTAssertEqual(household.value as? String, "0", "off by default, read as Off")
    }
}
