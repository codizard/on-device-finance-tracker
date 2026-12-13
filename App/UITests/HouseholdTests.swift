import XCTest

/// Partner's spending tracked on one phone: accounts have owners, views filter by person.
final class HouseholdTests: FinanceUITestCase {
    /// A single user sees no household filter, and no duplicate "+" buttons on tab screens.
    func testSingleUserSeesNoFilterAndOneAddButton() {
        launch(sampleData: true)
        wait(tab("Dashboard"))
        XCTAssertFalse(id("household.filter").exists)
        XCTAssertFalse(app.navigationBars["Dashboard"].buttons["Add Transaction"].exists)
        tab("Transactions").tap()
        wait(app.navigationBars["Transactions"])
        XCTAssertFalse(app.navigationBars["Transactions"].buttons["Add Transaction"].exists)
        XCTAssertFalse(id("household.filter").exists)
    }

    /// Credit Card → partner "Sam": the filter appears, "Sam" shows only that card's transactions.
    func testPartnerAccountAndFilter() {
        launch(sampleData: true)
        // Name the partner.
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        let partnerName = wait(app.textFields["settings.partnerName"])
        scrollListTo(partnerName)
        partnerName.tap()
        partnerName.typeText("Sam")
        app.navigationBars.buttons["More"].tap()

        // Give the credit card to Sam.
        wait(app.buttons["Accounts"]).tap()
        // A row opens the account's detail; Edit is in its toolbar (portfolio P1).
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Credit Card")).firstMatch).tap()
        wait(id("accountDetail.edit")).tap()
        wait(app.navigationBars["Edit Account"])
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Belongs to")).firstMatch).tap()
        wait(app.buttons["Sam"]).tap()
        snap("01-account-belongs-to")
        app.navigationBars["Edit Account"].buttons["Save"].tap()
        wait(app.navigationBars["Credit Card"]).buttons.firstMatch.tap()
        let row = wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Credit Card")).firstMatch)
        XCTAssertTrue(row.label.contains("Sam"), row.label)

        // Filter the Dashboard to Sam.
        tab("Dashboard").tap()
        let filter = wait(id("household.filter"))
        XCTAssertEqual(filter.label, "Showing Everyone")
        filter.tap()
        wait(app.buttons["Sam"]).tap()
        snap("02-dashboard-sam")
        // Whose data is on screen is visible as text in the bar.
        XCTAssertEqual(id("household.filter").label, "Showing Sam", "filter names whose data is shown")

        // The accounts card lists only Sam's accounts (and says so).
        // F1: the header counts the accounts in view.
        let header = app.staticTexts["ACCOUNTS · SAM (1)"]
        for _ in 0..<4 where !header.exists { app.swipeUp() }
        XCTAssertTrue(header.exists, "accounts header names the person")
        // Rows of that section are loaded (Sam's card is there), and mine are not among them.
        XCTAssertTrue(app.staticTexts["Credit Card"].exists, "Sam's account row is shown")
        XCTAssertFalse(app.staticTexts["Checking"].exists, "my Checking must not show under Sam")
        XCTAssertFalse(app.staticTexts["Cash"].exists, "my Cash must not show under Sam")
        snap("02b-dashboard-sam-accounts")
        // Sam has no investment account: no Investments card under Sam (PORT-20).
        XCTAssertFalse(id("dashboard.updateValues").exists)
        tab("Budgets").tap()
        XCTAssertTrue(wait(id("household.wideNote")).exists, "Budgets says it is household-wide")

        // Transactions follow the same filter: every row is on the credit card.
        tab("Transactions").tap()
        let rows = app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", "$"))
        wait(rows.firstMatch)
        for i in 0..<min(rows.count, 6) {
            XCTAssertTrue(rows.element(boundBy: i).label.contains("Credit Card"), rows.element(boundBy: i).label)
        }
        snap("03-transactions-sam")
    }
}
