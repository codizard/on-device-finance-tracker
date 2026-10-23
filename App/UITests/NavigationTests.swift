import XCTest

/// Pushed screens keep working after the Add tab's sheet. Pre-existing bug, found while testing
/// Themes: More → Settings → Add → Cancel → back left More's rows unable to open (the Add tab used
/// to become the selection and bounce back to the previous tab).
final class NavigationTests: FinanceUITestCase {
    private func addThenCancel() {
        tab("Add").tap()
        wait(id("entry.amount"))
        app.buttons["Cancel"].tap()
        waitGone(id("entry.amount"))
    }

    func testMoreRowsOpenAfterAddCancel() {
        launch()
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
        addThenCancel()
        wait(app.navigationBars["Settings"]).buttons.firstMatch.tap()
        wait(app.navigationBars["More"])
        sleep(1)  // a tap during the pop animation is lost (SESSION_HANDOFF §5)
        app.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"], timeout: 5)
        snap("01-settings-again")
        // And another row, after one more round trip.
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        wait(app.navigationBars["More"])
        addThenCancel()
        sleep(1)  // a tap during the pop animation is lost (SESSION_HANDOFF §5)
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"], timeout: 5)
    }

    /// Add from the More root itself (nothing pushed), then open a row.
    func testMoreRootAfterAddCancel() {
        launch()
        tab("More").tap()
        wait(app.navigationBars["More"])
        addThenCancel()
        sleep(1)  // a tap during the pop animation is lost (SESSION_HANDOFF §5)
        wait(app.buttons["Reports"]).tap()
        wait(app.navigationBars["Reports"], timeout: 5)
    }

    /// The tab the user was on stays selected through Add → Cancel; Add is never the selection.
    func testSelectedTabAfterAddCancelOnEveryTab() {
        launch()
        for name in ["Dashboard", "Transactions", "Budgets", "More"] {
            tab(name).tap()
            sleep(1)
            XCTAssertTrue(tab(name).isSelected, "\(name) selected before Add")
            addThenCancel()
            sleep(1)
            XCTAssertTrue(tab(name).isSelected, "\(name) still selected after Cancel")
            XCTAssertFalse(tab("Add").isSelected, "Add never selected (\(name))")
        }
    }

    /// … and through Add → Save.
    func testSelectedTabAfterSave() {
        launch()
        tab("Budgets").tap()
        sleep(1)
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        XCTAssertFalse(tab("Add").isSelected, "Add not selected while the sheet is up")
        amount.tap()
        amount.typeText("5")
        id("entry.save").tap()
        waitGone(id("entry.amount"), timeout: 8)
        sleep(1)
        XCTAssertTrue(tab("Budgets").isSelected, "Budgets still selected after Save")
        XCTAssertFalse(tab("Add").isSelected)
    }
}
