import XCTest

/// Accounts & net worth A3 "Name it like the bank; debts and the house"
/// (docs/requirements/ACCOUNTS_NET_WORTH.md §5.1, §5.4, §7.1, §7.4; ACC-19…26): the account form in
/// the order Type → Bank / brokerage → Kind → Name (suggestions, the suggested name, a clash), loans
/// ("What you owe") and property ("Estimated value"), the Accounts page's Property and Loans sections,
/// a loan's detail ("Paid down …"), "What you owed at the start" for cards, AX XL and Dark.
/// Every query is scoped to the top list (the sheet's form while one is up), scrolling uses short
/// drags, typing waits for the field's focus, and no test depends on today's date (SESSION_HANDOFF §5).
final class BankAndDebtTests: FinanceUITestCase {
    // MARK: Scoped helpers

    /// An element of the top list by identifier (typed via `elementTypes`).
    private func listId(_ identifier: String) -> XCUIElement {
        topList.descendants(matching: Self.elementTypes[identifier] ?? .any)[identifier]
    }

    /// The grey suggested name (the name field's placeholder) once it has followed the last change.
    private func waitSuggestedName(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = listId("account.name")
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "placeholderValue == %@", text),
                                                           object: field)], timeout: 5)
        XCTAssertEqual(field.placeholderValue, text, file: file, line: line)
    }

    private func openAccounts() {
        tab("More").tap()
        wait(topList.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
    }

    private func addAccount() {
        app.navigationBars["Accounts"].buttons["Add Account"].tap()
        wait(app.navigationBars["New Account"])
    }

    /// Taps a field, waits until it has the keyboard focus, then types.
    private func type(_ text: String, into field: XCUIElement) {
        scrollListTo(field)
        wait(field).tap()
        let focused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        if XCTWaiter.wait(for: [focused], timeout: 5) != .completed {
            field.tap()
            _ = XCTWaiter.wait(for: [focused], timeout: 5)
        }
        field.typeText(text)
    }

    private func hideKeyboard() {
        let hide = app.buttons["form.hideKeyboard"]
        if hide.exists {
            hide.tap()
            waitGone(app.keyboards.firstMatch)
        }
    }

    /// The Type row (a picker at default sizes, a full-width menu at accessibility sizes).
    private func chooseType(_ label: String) {
        let row = listId("account.type")
        scrollListTo(row)
        wait(row).tap()
        let item = app.buttons[label]
        wait(item).tap()
        let chosen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", label), object: row)
        _ = XCTWaiter.wait(for: [chosen], timeout: 5)
    }

    private func chooseKind(_ label: String) {
        let row = listId("account.kind")
        scrollListTo(row)
        wait(row).tap()
        wait(app.buttons[label]).tap()
    }

    private func save() {
        let save = app.navigationBars.firstMatch.buttons["account.save"]
        XCTAssertTrue(wait(save).isEnabled, "Save enabled")
        save.tap()
        waitGone(app.navigationBars["New Account"])
    }

    private func chooseDark() {
        tab("More").tap()
        wait(topList.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
        wait(listId("settings.appearance")).tap()
        wait(app.buttons["Dark"]).tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        wait(topList.buttons["Accounts"])
    }

    // MARK: ACC-20, ACC-21, ACC-24 — Bank / brokerage, suggestions, the suggested name

    /// "Ch" suggests Chase and Charles Schwab and no name yet (half-typed); Chase → "Chase Checking"
    /// in grey, Save uses it; the row says "Chase · Checking". A second Chase checking: the
    /// suggestion is taken → the hint, Save disabled until a name is typed. Free text is allowed.
    func testBankSuggestionsAndTheSuggestedName() {
        launch()
        openAccounts()
        addAccount()
        let institution = listId("account.institution")
        XCTAssertTrue(listId("account.institutionFooter").exists, "the footer while the field is empty")
        type("Ch", into: institution)
        let first = listId("account.institutionSuggestion.0")
        XCTAssertEqual(wait(first).label, "Chase")
        XCTAssertEqual(listId("account.institutionSuggestion.1").label, "Charles Schwab")
        XCTAssertFalse(listId("account.nameSuggested").exists, "no name while the bank name is half-typed")
        snap("01-bank-suggestions")
        first.tap()
        waitValue(institution, equals: "Chase")
        let suggested = wait(listId("account.nameSuggested"))
        XCTAssertEqual(suggested.label, "Suggested name, Chase Checking. Save uses it.")
        waitSuggestedName("Chase Checking")
        hideKeyboard()
        snap("02-suggested-name")
        save()
        let row = wait(listButton(beginsWith: "Chase Checking"))
        XCTAssertTrue(row.label.contains("Chase · Checking"), row.label)

        // The same again: the suggestion is another account's name.
        addAccount()
        type("Chase", into: listId("account.institution"))
        hideKeyboard()
        let hint = wait(listId("account.nameHint"))
        XCTAssertEqual(hint.label, "You already have Chase Checking — add something, e.g. …1234.")
        XCTAssertFalse(listId("account.nameSuggested").exists)
        XCTAssertFalse(app.navigationBars.firstMatch.buttons["account.save"].isEnabled, "a clashing name is blocked")
        snap("03-name-clash")
        type("Chase Checking …1234", into: listId("account.name"))
        hideKeyboard()
        XCTAssertFalse(listId("account.nameHint").exists)
        save()
        XCTAssertTrue(wait(listButton(beginsWith: "Chase Checking …1234")).exists)

        // Free text (a credit union): saved as typed, the name follows it.
        addAccount()
        chooseType("Savings")
        type("Navy Federal", into: listId("account.institution"))
        hideKeyboard()
        waitSuggestedName("Navy Federal Savings")
        save()
        XCTAssertTrue(wait(listButton(beginsWith: "Navy Federal Savings")).label.contains("Navy Federal · Savings"))
    }

    /// ACC-19: Cash hides the Bank / brokerage row and keeps its text; back to Checking shows it again.
    /// ACC-22: Investment's Kind starts at "Taxable brokerage".
    func testCashHidesTheBankRowAndInvestmentKindIsTaxableBrokerage() {
        launch()
        openAccounts()
        addAccount()
        type("Wells Fargo", into: listId("account.institution"))
        hideKeyboard()
        chooseType("Cash")
        XCTAssertFalse(listId("account.institution").exists, "no bank row for Cash")
        // The suggested "Cash" is the seeded Cash account's name: never offered, the hint says so.
        XCTAssertEqual(wait(listId("account.nameHint")).label, "You already have Cash — add something, e.g. Wallet.")
        chooseType("Checking")
        waitValue(wait(listId("account.institution")), equals: "Wells Fargo")
        chooseType("Investment")
        XCTAssertTrue(wait(listId("account.kind")).label.contains("Taxable brokerage"), listId("account.kind").label)
        waitSuggestedName("Wells Fargo Brokerage")
        snap("04-investment-taxable-brokerage")
        chooseKind("401(k) / 403(b)")
        waitSuggestedName("Wells Fargo 401(k)")
    }

    // MARK: ACC-25, ACC-26 — a loan and a home

    /// A new mortgage asks "What you owe" (with the D-2 footer) and lands under Loans as owed; a home
    /// has no bank row, its name comes from the kind, "Estimated value" lands under Property; the net
    /// worth says "Assets … · Debts …".
    func testNewMortgageAndHome() {
        launch()
        openAccounts()
        addAccount()
        chooseType("Loan")
        XCTAssertTrue(wait(listId("account.kind")).label.contains("Mortgage"))
        type("Rocket Mortgage", into: listId("account.institution"))
        hideKeyboard()
        waitSuggestedName("Rocket Mortgage")
        let owe = topList.textFields["What you owe"]
        XCTAssertFalse(topList.textFields["Opening balance"].exists)
        type("312400", into: owe)
        hideKeyboard()
        scrollListTo(listId("account.loanFooter"))
        XCTAssertTrue(listId("account.loanFooter").label.hasPrefix("Log your monthly payment as you do today"))
        snap("05-new-mortgage")
        save()
        let loan = wait(listButton(beginsWith: "Rocket Mortgage"))
        XCTAssertTrue(loan.label.contains("Rocket Mortgage · Mortgage"), loan.label)
        XCTAssertTrue(loan.label.contains("312,400.00") && loan.label.contains("negative"), loan.label)

        addAccount()
        chooseType("Property")
        XCTAssertFalse(listId("account.institution").exists, "no bank row for a property")
        XCTAssertTrue(wait(listId("account.kind")).label.contains("Home"))
        waitSuggestedName("Home")
        type("485000", into: topList.textFields["Estimated value"])
        hideKeyboard()
        snap("06-new-home")
        save()
        let home = wait(listButton(beginsWith: "Home"))
        XCTAssertTrue(home.label.contains("$485,000.00"), home.label)
        let netWorth = topList.staticTexts["accounts.netWorth"].exists ? topList.staticTexts["accounts.netWorth"]
            : topList.otherElements["accounts.netWorth"]
        XCTAssertTrue(netWorth.label.contains("assets") && netWorth.label.contains("debts"), netWorth.label)
        XCTAssertTrue(listId("accounts.updateLoans").exists)
        XCTAssertTrue(listId("accounts.updateProperty").exists)
        snap("07-accounts-property-and-loans")
    }

    // MARK: A3 review — "What you owed at the start"

    /// A card's opening balance is "What you owed at the start", a POSITIVE number stored as owed;
    /// editing shows it as owed again (the stored value unchanged).
    func testCardOpeningBalanceIsWhatYouOwedAtTheStart() {
        launch()
        openAccounts()
        addAccount()
        chooseType("Credit Card")
        type("Amex", into: listId("account.institution"))
        hideKeyboard()
        let owed = topList.textFields["What you owed at the start"]
        XCTAssertFalse(topList.textFields["Opening balance"].exists)
        type("200", into: owed)
        hideKeyboard()
        snap("08-card-owed-at-the-start")
        save()
        let card = wait(listButton(beginsWith: "Amex Credit Card"))
        XCTAssertTrue(card.label.contains("200.00") && card.label.contains("negative"), card.label)
        card.tap()
        wait(app.navigationBars.firstMatch.buttons["accountDetail.edit"]).tap()
        wait(app.navigationBars["Edit Account"])
        let shown = value(of: wait(topList.textFields["What you owed at the start"]))
        XCTAssertTrue(shown.contains("200") && !shown.contains("-"), "shown as owed, positive: \(shown)")
    }

    /// Onboarding's first account is the same form: a card asks "What you owed at the start".
    func testOnboardingCardAsksWhatYouOwed() {
        launch(onboarding: true)
        wait(app.buttons["Get Started"]).tap()
        wait(app.navigationBars["Currency"])
        let next = topList.buttons["Continue"]
        scrollListTo(next, tries: 30)
        wait(next).tap()
        let empty = app.scrollViews.firstMatch.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Start empty")).firstMatch
        wait(empty).tap()
        wait(listId("account.type"))
        chooseType("Credit Card")
        XCTAssertTrue(wait(topList.textFields["What you owed at the start"]).exists)
        XCTAssertFalse(topList.textFields["Opening balance"].exists)
        snap("09-onboarding-card-owed")
    }

    // MARK: Sample data — Loans / Property sections, a loan's detail (A3 review: "Paid down")

    /// The sample mortgage under Loans and the home under Property, each with its Total and Update;
    /// the mortgage's detail says "Paid down $… since …" (never "Up"), its history "Not in your
    /// transactions", and the loan footer; Update opens "What you owe".
    func testSampleLoanAndHomeSectionsAndLoanDetail() {
        launch(sampleData: true)
        openAccounts()
        let loans = listId("accounts.updateLoans")
        scrollListTo(loans)
        XCTAssertTrue(wait(loans).exists)
        XCTAssertTrue(topList.staticTexts["accounts.loansTotal"].exists || topList.otherElements["accounts.loansTotal"].exists)
        snap("10-sample-loans-section")
        let mortgage = listButton(beginsWith: "Rocket Mortgage")
        scrollListTo(mortgage)
        wait(mortgage).tap()
        wait(app.navigationBars["Rocket Mortgage"])
        let change = listId("accountDetail.balanceChange")
        scrollListTo(change)
        XCTAssertTrue(wait(change).label.hasPrefix("Paid down $"), change.label)
        let entry = topList.buttons.matching(identifier: "accountDetail.balanceUpdate").firstMatch
        scrollListTo(entry)
        XCTAssertTrue(entry.label.contains("paid down"), entry.label)
        XCTAssertTrue(entry.label.contains("not in your transactions"), entry.label)
        XCTAssertFalse(entry.label.contains("interest and other"), entry.label)
        let footer = listId("accountDetail.historyFooter")
        scrollListTo(footer)
        XCTAssertTrue(footer.label.hasPrefix("Interest, escrow and fees"), footer.label)
        snap("11-loan-detail")
        // Update Balance on the loan asks "What you owe".
        let up = listId("accountDetail.updateBalance")
        for _ in 0..<10 where !up.isHittable { dragListDown() }
        wait(up).tap()
        wait(app.navigationBars["Update Balance"])
        XCTAssertEqual(topList.textFields["balances.field.Rocket Mortgage"].label, "Rocket Mortgage what you owe")
    }

    // MARK: Screenshots: Accessibility XL and Dark

    /// AX XL: the Type menu wraps on its own line (no "C…ing"), the form, a loan and the Accounts page.
    func testFormLoanAndPropertyAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        openAccounts()
        addAccount()
        let typeRow = wait(listId("account.type"))
        XCTAssertEqual(typeRow.label, "Type, Checking")
        // Full width: the menu spans most of the row (a Picker row truncated "Checking").
        XCTAssertGreaterThan(typeRow.frame.width, topList.frame.width * 0.7)
        snap("12-form-ax-xl")
        // The menu opens from the wrapped row (an item near its top: at this size the menu is taller
        // than the screen, and a drag would close it).
        chooseType("Savings")
        XCTAssertEqual(listId("account.type").label, "Type, Savings")
        snap("13-form-type-chosen-ax-xl")
        app.navigationBars["New Account"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["New Account"])
        let loans = listId("accounts.updateLoans")
        scrollListTo(loans)
        snap("14-accounts-loans-ax-xl")
        let mortgage = listButton(beginsWith: "Rocket Mortgage")
        scrollListTo(mortgage)
        wait(mortgage).tap()
        wait(app.navigationBars["Rocket Mortgage"])
        let change = listId("accountDetail.balanceChange")
        scrollListTo(change)
        snap("15-loan-detail-ax-xl")
    }

    /// Dark: the form, a property and the loan detail.
    func testFormAndLoanInDark() {
        launch(sampleData: true)
        chooseDark()
        wait(topList.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
        addAccount()
        chooseType("Property")
        snap("17-property-form-dark")
        app.navigationBars["New Account"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["New Account"])
        let home = listButton(beginsWith: "Home")
        scrollListTo(home)
        snap("18-accounts-property-dark")
        let mortgage = listButton(beginsWith: "Rocket Mortgage")
        scrollListTo(mortgage)
        wait(mortgage).tap()
        wait(app.navigationBars["Rocket Mortgage"])
        snap("19-loan-detail-dark")
    }
}
