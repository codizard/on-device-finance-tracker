import XCTest

/// Portfolio P1 — investment accounts and their values (docs/requirements/PORTFOLIO.md §10).
final class PortfolioTests: FinanceUITestCase {
    /// Scoped to the top list (the sheet's form while one is up), not the whole app: whole-app
    /// `containing` queries got the app quarantined for log volume in this class (SESSION_HANDOFF §5).
    private func label(beginsWith text: String) -> XCUIElement { listButton(beginsWith: text) }

    /// A combined (`.accessibilityElement(children: .combine)`) element by identifier: static text
    /// or other, whichever SwiftUI made it.
    private func combined(_ identifier: String) -> XCUIElement {
        let text = app.staticTexts[identifier]
        return text.exists ? text : app.otherElements[identifier]
    }

    /// Scrolls until the element is hittable AND clear of the tab bar (on a tall screen a row can be
    /// "hittable" while it sits under the tab bar, and a swipe on it then does nothing).
    /// Short drags on the list (never a whole-app swipe, SESSION_HANDOFF §5).
    private func scrollTo(_ element: XCUIElement) { scrollListTo(element) }

    /// A row of the top list after a sheet closed: the screen is back wherever its list was, and
    /// the Dashboard / Accounts lists grew (A1/A2 charts), so the row may be below the screen (a
    /// lazy list creates rows on screen only): short drags until it is there, clear of the tab bar.
    private func shownRow(beginsWith text: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let row = label(beginsWith: text)
        scrollTo(row)
        return wait(row, file: file, line: line)
    }

    private func openAccounts() {
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
    }

    /// PORT-1, PORT-3, PORT-14: a 401(k) with its current value lands under Investments, as of today.
    func testCreateInvestmentAccountWithValue() {
        launch()
        openAccounts()
        app.navigationBars["Accounts"].buttons["Add Account"].tap()
        wait(app.navigationBars["New Account"])
        let name = app.textFields["Name (e.g. Chase Checking)"]
        name.tap()
        name.typeText("Fidelity 401(k)")
        XCTAssertFalse(id("account.kind").exists, "no kind for a checking account")
        wait(label(beginsWith: "Type")).tap()
        wait(app.buttons["Investment"]).tap()
        wait(id("account.kind")).tap()
        wait(app.buttons["401(k) / 403(b)"]).tap()
        let value = wait(app.textFields["Current value"])
        XCTAssertFalse(app.textFields["Opening balance"].exists, "an investment has a value, not an opening balance")
        // The name's keyboard (and its hide bar) still covers the lower form: hide it first.
        if app.buttons["form.hideKeyboard"].exists { app.buttons["form.hideKeyboard"].tap() }
        sleep(1)
        // Every keystroke must arrive (at high load "98400" arrived as "984", merge gate).
        typeVerified("98400", into: value, expected: "$98,400.00")
        snap("01-new-401k")
        app.navigationBars["New Account"].buttons["Save"].tap()
        waitGone(app.navigationBars["New Account"])

        let row = wait(label(beginsWith: "Fidelity 401(k)"))
        XCTAssertTrue(row.label.contains("401(k)"), row.label)
        XCTAssertTrue(row.label.contains("$98,400.00"), row.label)
        XCTAssertTrue(row.label.contains("as of"), row.label)
        // The section header (the label may be upper-cased or not; A3 builds the sections in a ForEach).
        XCTAssertTrue(topList.staticTexts.containing(NSPredicate(format: "label BEGINSWITH[c] %@", "Investments")).firstMatch.exists)
        XCTAssertTrue(id("accounts.updateValues").exists)
        snap("02-accounts-investments")
    }

    /// PORT-7, PORT-8, PORT-9, PORT-18: Update Values from the Dashboard; an empty row is skipped;
    /// a same-day re-entry says what it replaces and keeps one value for the day.
    func testUpdateValuesFromDashboard() {
        launch(sampleData: true)
        let update = id("dashboard.updateValues")
        scrollTo(update)
        let k401Before = label(beginsWith: "401(k)").label
        snap("03-dashboard-investments")
        update.tap()
        wait(app.navigationBars["Update Values"])
        let brokerage = wait(app.textFields["values.field.Brokerage"])
        XCTAssertTrue(app.textFields["values.field.401(k)"].exists)
        XCTAssertFalse(id("values.save").isEnabled, "nothing typed: nothing to save")
        // The sheet lists the card's order (most money first, A2): Brokerage is below the 401(k).
        scrollListTo(brokerage)
        focus(brokerage)
        brokerage.typeText("50000")
        snap("04-update-values")
        id("values.save").tap()
        waitGone(app.navigationBars["Update Values"])

        // The card shows the new value as of today; the 401(k) row (left empty) is unchanged. The
        // Dashboard may be scrolled anywhere after the sheet (a lazy list creates on-screen rows only).
        let row = shownRow(beginsWith: "Brokerage")
        XCTAssertTrue(row.label.contains("$50,000.00"), row.label)
        XCTAssertEqual(shownRow(beginsWith: "401(k)").label, k401Before, "an empty row saves nothing")

        // Same day again: the row says what it replaces.
        scrollTo(update)
        update.tap()
        let again = wait(app.textFields["values.field.Brokerage"])
        scrollListTo(again)
        focus(again)
        again.typeText("51000")
        XCTAssertTrue(wait(app.staticTexts["values.replaces.Brokerage"]).label.contains("$50,000.00"))
        snap("05-replaces")
        id("values.save").tap()
        waitGone(app.navigationBars["Update Values"])
        XCTAssertTrue(shownRow(beginsWith: "Brokerage").label.contains("$51,000.00"))

        // Detail: one history entry for today, at the new value.
        shownRow(beginsWith: "Brokerage").tap()
        wait(app.navigationBars["Brokerage"])
        XCTAssertTrue(id("accountDetail.balance").firstMatch.label.contains("51,000"))
        let history = app.buttons.matching(identifier: "accountDetail.value")
        // P2: the sample Brokerage's holdings sit above the history (a lazy list creates rows on screen only).
        for _ in 0..<8 where !history.firstMatch.exists { dragListUp() }
        wait(history.firstMatch)
        XCTAssertEqual(history.matching(NSPredicate(format: "label CONTAINS %@", "51,000")).count, 1, "one value for the day")
        XCTAssertEqual(history.matching(NSPredicate(format: "label CONTAINS %@", "50,000")).count, 0, "replaced, not added")
        snap("06-detail-history")
    }

    /// PORT-13: deleting the newest value makes the account use the one before it.
    func testDeleteNewestValue() {
        launch(sampleData: true)
        openAccounts()
        // Investments sit below the net worth chart (A1): scroll to them.
        scrollTo(label(beginsWith: "Brokerage"))
        wait(label(beginsWith: "Brokerage")).tap()
        wait(app.navigationBars["Brokerage"])
        let before = id("accountDetail.balance").firstMatch.label
        let history = app.buttons.matching(identifier: "accountDetail.value")
        // P2: the sample Brokerage's holdings sit above the history (a lazy list creates rows on screen only).
        for _ in 0..<8 where !history.firstMatch.exists { dragListUp() }
        wait(history.firstMatch)
        let newest = history.element(boundBy: 0)
        scrollTo(newest)
        XCTAssertGreaterThan(history.count, 1)
        // A lazy list creates rows as they scroll in, so count by the deleted row's label, not by rows.
        let newestLabel = newest.label
        newest.swipeLeft()
        wait(app.buttons["Delete"]).tap()
        wait(app.buttons["Delete Value"]).tap()
        let gone = NSPredicate(format: "count == 0")
        expectation(for: gone, evaluatedWith: history.matching(NSPredicate(format: "label == %@", newestLabel)))
        waitForExpectations(timeout: 5)
        // Back to the top (the history is below the holdings on the sample Brokerage). A pushed
        // screen, not a sheet: a swipe down only scrolls.
        for _ in 0..<8 where !id("accountDetail.balance").firstMatch.exists { dragListDown() }
        XCTAssertNotEqual(id("accountDetail.balance").firstMatch.label, before, "uses the previous value now")
        snap("07-after-delete")
    }

    /// PORT-22: without investment accounts nothing new shows except the Accounts footer line.
    func testNoInvestmentsNoCard() {
        launch()
        wait(tab("Dashboard"))
        for _ in 0..<3 { dragListUp() }
        XCTAssertFalse(id("dashboard.updateValues").exists)
        openAccounts()
        XCTAssertFalse(id("accounts.updateValues").exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Add any account with +"))
            .firstMatch.exists)
    }

    /// PORT-10 + the P0 bug class: Dashboard → investment row → detail → Add → Cancel → back, and
    /// More → Accounts → detail → Add → Cancel → back: rows still open.
    func testDetailNavigationSurvivesAdd() {
        launch(sampleData: true)
        let row = label(beginsWith: "401(k)")
        scrollTo(row)
        row.tap()
        wait(app.navigationBars["401(k)"])
        tab("Add").tap()
        wait(id("entry.amount"))
        app.buttons["Cancel"].tap()
        waitGone(id("entry.amount"))
        app.navigationBars["401(k)"].buttons.firstMatch.tap()
        wait(app.navigationBars["Dashboard"])
        sleep(1)
        scrollTo(row)
        row.tap()
        wait(app.navigationBars["401(k)"])

        openAccounts()
        wait(label(beginsWith: "Checking")).tap()
        wait(app.navigationBars["Checking"])
        XCTAssertFalse(id("accountDetail.updateValue").exists, "no values for a checking account")
        tab("Add").tap()
        wait(id("entry.amount"))
        app.buttons["Cancel"].tap()
        waitGone(id("entry.amount"))
        app.navigationBars["Checking"].buttons.firstMatch.tap()
        wait(app.navigationBars["Accounts"])
        sleep(1)
        scrollTo(label(beginsWith: "Brokerage"))
        label(beginsWith: "Brokerage").tap()
        wait(app.navigationBars["Brokerage"])
        wait(id("accountDetail.edit")).tap()
        wait(app.navigationBars["Edit Account"])
        snap("08-edit-investment")
    }

    /// PORT-25: Update Values at Accessibility XL — Save reachable, fields labelled.
    func testUpdateValuesAtAccessibilitySize() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        openAccounts()
        let update = id("accounts.updateValues")
        scrollTo(update)
        update.tap()
        wait(app.navigationBars["Update Values"])
        XCTAssertTrue(id("values.save").isHittable, "Save is in the bar")
        // A lazy Form creates rows on screen only: at AX XL with the keyboard up (the sheet focuses the
        // first field), Brokerage is below it. Put the keyboard away, then a few short drags at most
        // (long drag loops here flooded XCTest's logging and crashed the app).
        if id("form.hideKeyboard").exists {
            id("form.hideKeyboard").tap()
            waitGone(app.keyboards.firstMatch)
        }
        let brokerageField = app.textFields["values.field.Brokerage"]
        if !brokerageField.exists { scrollListTo(brokerageField, tries: 4) }
        XCTAssertEqual(app.textFields["values.field.Brokerage"].label, "Brokerage value")
        snap("09-update-values-ax-xl")
        app.navigationBars["Update Values"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["Update Values"])
        let row = label(beginsWith: "Brokerage")
        // The list may be scrolled either way after the sheet: look below, then above.
        scrollTo(row)
        for _ in 0..<24 where !(row.exists && row.isHittable) { dragListDown() }
        row.tap()
        wait(app.navigationBars["Brokerage"])
        dragListUp()
        snap("09b-detail-ax-xl")
    }

    private func setDate(_ picker: XCUIElement, to date: Date) {
        picker.tap()
        let calendar = Calendar.current
        if !calendar.isDate(date, equalTo: Date(), toGranularity: .month) {
            wait(app.buttons["Previous Month"]).tap()
            sleep(1)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "MMMM d"
        wait(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", f.string(from: date))).firstMatch).tap()
        // Close the calendar: tap outside it (the top edge of the sheet).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        sleep(1)
    }

    private func newInvestment(_ name: String, value: String, asOf: Date? = nil) {
        app.navigationBars["Accounts"].buttons["Add Account"].tap()
        wait(app.navigationBars["New Account"])
        let field = app.textFields["Name (e.g. Chase Checking)"]
        field.tap()
        field.typeText(name)
        if app.buttons["form.hideKeyboard"].exists { app.buttons["form.hideKeyboard"].tap() }
        wait(label(beginsWith: "Type")).tap()
        wait(app.buttons["Investment"]).tap()
        sleep(1)
        if let asOf { setDate(app.datePickers.firstMatch, to: asOf) }
        let amount = wait(app.textFields["Current value"])
        amount.tap()
        amount.typeText(value)
        app.navigationBars["New Account"].buttons["Save"].tap()
        waitGone(app.navigationBars["New Account"])
    }

    /// PORT-24: value on day D (yesterday), transfer $500 Cash → Brokerage today: Brokerage +$500,
    /// Cash −$500, net worth unchanged, the month's spending unchanged.
    func testValueThenTransferEndToEnd() {
        launch()
        openAccounts()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
        newInvestment("Brokerage", value: "50000", asOf: yesterday)
        XCTAssertTrue(wait(label(beginsWith: "Brokerage")).label.contains("$50,000.00"))
        let netBefore = combined("accounts.netWorth").label
        XCTAssertTrue(netBefore.contains("$50,000.00"), netBefore)

        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("500")
        showTopOfEntryForm()
        wait(app.buttons["Transfer"]).tap()
        wait(label(beginsWith: "To")).tap()
        wait(app.buttons["Brokerage"]).tap()
        id("entry.save").tap()
        waitGone(id("entry.amount"), timeout: 8)

        XCTAssertTrue(wait(label(beginsWith: "Brokerage")).label.contains("$50,500.00"), label(beginsWith: "Brokerage").label)
        let cash = label(beginsWith: "Cash").label
        XCTAssertTrue(cash.contains("negative $500.00") || cash.contains("-$500.00"), "Cash is −$500: \(cash)")
        // The total is unchanged; since A3 the caption also says "assets … debts …" (Cash is now a debt).
        func total(_ label: String) -> String { label.components(separatedBy: ", ").prefix(2).joined(separator: ", ") }
        XCTAssertEqual(total(combined("accounts.netWorth").label), total(netBefore), "net worth unchanged")
        snap("10-after-transfer")
        tab("Dashboard").tap()
        let spending = NSPredicate(format: "label BEGINSWITH %@", "Spending, $0.00")
        XCTAssertTrue(wait(app.staticTexts.containing(spending).firstMatch.exists ? app.staticTexts.containing(spending).firstMatch
                           : app.otherElements.containing(spending).firstMatch).exists, "the month's spending is unchanged")
        snap("11-dashboard-after-transfer")
    }

    /// PORT-20: under the partner's filter the card shows only their investment account (a Joint one
    /// is hidden), and Update Values rows say whose they are.
    func testPartnerInvestments() {
        launch(sampleData: true)
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        let partner = wait(app.textFields["settings.partnerName"])
        scrollListTo(partner)
        partner.tap()
        partner.typeText("Sam")
        app.navigationBars.buttons["More"].tap()
        wait(app.buttons["Accounts"]).tap()
        for (name, owner) in [("401(k)", "Sam"), ("Brokerage", "Joint")] {
            scrollTo(label(beginsWith: name))
            wait(label(beginsWith: name)).tap()
            wait(id("accountDetail.edit")).tap()
            wait(listButton(beginsWith: "Belongs to")).tap()
            wait(app.buttons[owner]).tap()
            app.navigationBars["Edit Account"].buttons["Save"].tap()
            wait(app.navigationBars[name]).buttons.firstMatch.tap()
            wait(app.navigationBars["Accounts"])
        }
        tab("Dashboard").tap()
        wait(id("household.filter")).tap()
        wait(app.buttons["Sam"]).tap()
        let update = id("dashboard.updateValues")
        scrollTo(update)
        XCTAssertTrue(label(beginsWith: "401(k)").exists, "Sam's 401(k) is in the card")
        XCTAssertFalse(label(beginsWith: "Brokerage").exists, "a Joint account shows under Everyone only")
        snap("12-investments-sam")
        update.tap()
        XCTAssertTrue(wait(app.staticTexts["401(k) · Sam"]).exists, "rows say whose account it is")
        XCTAssertFalse(app.textFields["values.field.Brokerage"].exists)
        snap("13-update-values-sam")
    }

    /// Settings → Accounts → a row opens its detail (value-based links in Settings too).
    func testSettingsAccountsOpensDetail() {
        launch(sampleData: true)
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        let accounts = app.buttons["Accounts"]
        scrollTo(accounts)
        accounts.tap()
        wait(app.navigationBars["Accounts"])
        wait(label(beginsWith: "Checking")).tap()
        wait(app.navigationBars["Checking"], timeout: 5)
        app.navigationBars["Checking"].buttons.firstMatch.tap()
        wait(app.navigationBars["Accounts"])
    }

    /// PORT-13 edit: tapping a history row edits that value.
    func testEditValueFromHistory() {
        launch(sampleData: true)
        openAccounts()
        // Investments sit below the net worth chart (A1): scroll to them.
        scrollTo(label(beginsWith: "401(k)"))
        wait(label(beginsWith: "401(k)")).tap()
        wait(app.navigationBars["401(k)"])
        // The value history sits below the P3 performance sections (gain, allocation, change over
        // time) in a lazy List: its rows exist only once scrolled to.
        let newest = app.buttons.matching(identifier: "accountDetail.value").firstMatch
        scrollTo(newest)
        wait(newest).tap()
        wait(app.navigationBars["Edit Value"])
        let field = app.textFields["Value"]
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "123456")
        app.navigationBars["Edit Value"].buttons["Save"].tap()
        waitGone(app.navigationBars["Edit Value"])
        // Back to the top (the header row left the lazy list while the history was in view).
        let balance = id("accountDetail.balance").firstMatch
        for _ in 0..<12 where !balance.exists { dragListDown() }
        XCTAssertTrue(wait(balance).label.contains("123,456"), balance.label)
        snap("14-after-edit")
    }
}
