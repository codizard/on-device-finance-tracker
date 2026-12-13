import XCTest

/// Iteration F1 "Quick fixes from real use" (PRODUCT.md 2026-10-23): the user's feedback after the
/// first days on the phone.
final class QuickFixesF1Tests: FinanceUITestCase {
    private func button(beginsWith text: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    /// The first signed money amount in an element's label ("Savings, Savings, $8,123.45, …" → 8123.45).
    private func amount(in label: String) -> Decimal? {
        // Rows speak a debt as "negative $1,618.87".
        guard let range = label.range(of: #"(negative )?-?\$[0-9,]+\.[0-9]{2}"#, options: .regularExpression) else { return nil }
        let match = String(label[range])
        let text = match.replacingOccurrences(of: "negative ", with: "-").replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        return Decimal(string: text)
    }

    /// Account rows (by name) in screen order, with their balances.
    private func rowBalances(_ names: [String]) -> [(String, Decimal)] {
        names.map { button(beginsWith: $0) }.filter(\.exists)
            .sorted { $0.frame.minY < $1.frame.minY }
            .map { ($0.label, amount(in: $0.label) ?? 0) }
    }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    /// Top of the Dashboard (tapping its tab again pops / scrolls up).
    private func scrollDashboardToTop() {
        for _ in 0..<12 where !id("dashboard.card.month").isHittable { app.swipeDown() }
    }

    // MARK: 1. Bug — a no-category recurring expense didn't show as spending

    /// The user's report, step by step: day care added as a recurring expense with no category. It is
    /// a reminder (the default), so the Dashboard says it is due and not counted; Mark paid records it
    /// and it shows as spending — in the month and in Top spending, as "Uncategorized".
    func testNoCategoryRecurringExpenseShowsAsSpendingAfterMarkPaid() {
        launch()
        tab("More").tap()
        wait(app.buttons["Recurring"]).tap()
        wait(app.navigationBars["Recurring"].buttons["Add Recurring"]).tap()
        wait(app.navigationBars["New Recurring"])
        let name = app.textFields["Name (e.g. Rent, Netflix)"]
        name.tap()
        name.typeText("Day care")
        let amount = app.textFields["Amount"]
        amount.tap()
        amount.typeText("1200")
        wait(app.buttons["form.hideKeyboard"]).tap()
        waitGone(app.keyboards.firstMatch)
        XCTAssertTrue(id("recurring.category").label.contains("None"), id("recurring.category").label)
        app.navigationBars["New Recurring"].buttons["Save"].tap()
        waitGone(app.navigationBars["New Recurring"])

        tab("Dashboard").tap()
        let markPaid = id("dashboard.markPaid")
        scrollTo(markPaid)
        XCTAssertTrue(wait(markPaid).exists, "the due reminder is on the Dashboard")
        let reminder = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "not counted until you mark it paid")).firstMatch
        XCTAssertTrue(reminder.exists, "it says why it isn't spending yet")
        snap("01-reminder-due-on-dashboard")
        markPaid.tap()
        waitGone(markPaid)

        scrollDashboardToTop()
        XCTAssertTrue(wait(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Spending, $1,200.00")).firstMatch).exists
                      || app.otherElements.containing(NSPredicate(format: "label CONTAINS %@", "Spending, $1,200.00")).firstMatch.exists,
                      "the month's spending counts it")
        let top = id("dashboard.card.topCategories")
        scrollTo(top)
        let uncategorized = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Uncategorized")).firstMatch
        scrollTo(uncategorized)
        XCTAssertTrue(wait(uncategorized).exists, "Top spending shows it as Uncategorized")
        XCTAssertTrue(uncategorized.label.contains("$1,200.00"), uncategorized.label)
        snap("02-uncategorized-in-top-spending")
    }

    /// Backlog: Mark paid says "Already saved" when the bill was typed by hand that day (like the
    /// entry form), and still records it.
    func testMarkPaidSaysAlreadySavedWhenTypedByHand() {
        launch()
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        focus(amount).typeText("1200")
        focus(id("entry.merchant")).typeText("Day care")
        id("entry.save").tap()
        waitGone(id("entry.amount"))

        tab("More").tap()
        wait(app.buttons["Recurring"]).tap()
        wait(app.navigationBars["Recurring"].buttons["Add Recurring"]).tap()
        wait(app.navigationBars["New Recurring"])
        let name = app.textFields["Name (e.g. Rent, Netflix)"]
        name.tap()
        name.typeText("Day care")
        let ruleAmount = app.textFields["Amount"]
        ruleAmount.tap()
        ruleAmount.typeText("1200")
        wait(app.buttons["form.hideKeyboard"]).tap()
        waitGone(app.keyboards.firstMatch)
        app.navigationBars["New Recurring"].buttons["Save"].tap()
        waitGone(app.navigationBars["New Recurring"])
        let listNote = wait(id("recurring.markPaidDuplicate"))
        XCTAssertTrue(listNote.label.hasPrefix("Already saved on"), listNote.label)
        XCTAssertTrue(listNote.label.hasSuffix("Mark paid adds another one; Skip if it's the same."), listNote.label)
        snap("03-recurring-already-saved")

        tab("Dashboard").tap()
        let markPaid = id("dashboard.markPaid")
        scrollTo(markPaid)
        let note = wait(id("dashboard.markPaidDuplicate"))
        XCTAssertTrue(note.label.hasPrefix("Already saved on"), note.label)
        XCTAssertTrue(note.label.contains(" in "), "says where: \(note.label)")
        XCTAssertTrue(note.label.hasSuffix("Mark paid adds another one."), note.label)
        snap("04-dashboard-already-saved")
        markPaid.tap()
        waitGone(markPaid)
        XCTAssertFalse(id("dashboard.markPaidDuplicate").exists)
    }

    // MARK: 2. Other > Childcare for new installs

    func testNewInstallHasOtherWithChildcare() {
        launch()
        tab("More").tap()
        wait(app.buttons["Categories"]).tap()
        let childcare = app.staticTexts["Childcare"]
        scrollTo(childcare)
        XCTAssertTrue(wait(childcare).exists)
        XCTAssertTrue(app.staticTexts["Other"].exists)
        snap("03-categories-other-childcare")
    }

    // MARK: 3. One compact quick-add row

    func testScanReceiptCardAndFloatingAddButton() {
        launch(sampleData: true)
        let scan = wait(id("dashboard.scanReceipt"))
        XCTAssertEqual(scan.label, "Scan Receipt")
        XCTAssertLessThan(scan.frame.height, 80, "the scan card is compact")
        // Adding by hand is the floating + button: always on screen, not a mid-list button.
        let add = wait(id("dashboard.addTransaction"))
        XCTAssertTrue(add.isHittable, "the floating + is visible without scrolling")
        snap("04-scan-card-and-floating-add")
        add.tap()
        wait(id("entry.amount"))
        app.buttons["Cancel"].tap()
        waitGone(id("entry.amount"))
    }

    func testScanCardAndFloatingAddAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        let add = wait(id("dashboard.addTransaction"))
        XCTAssertTrue(add.isHittable, "the floating + is hittable at AX XL")
        let scan = id("dashboard.scanReceipt")
        scrollTo(scan)
        XCTAssertTrue(wait(scan).isHittable)
        snap("05-scan-and-add-ax-xl")
    }

    // MARK: 4–6. Accounts by balance, top 3 + See all, Updated date, totals

    func testDashboardAccountsByBalanceTopThreeAndSeeAll() {
        launch(sampleData: true)
        let header = id("dashboard.card.accounts")
        scrollTo(header)
        // A3: the sample home (Property) and mortgage (Loans) are in the card too: 6 accounts.
        XCTAssertEqual(wait(header).label.uppercased(), "ACCOUNTS (6)", "the header counts the accounts")
        let seeAll = app.buttons["See all (6)"]
        scrollTo(seeAll)
        XCTAssertTrue(wait(seeAll).exists)
        // Three rows, most money first (the home's estimate first); the debts (card, mortgage) are
        // last, behind See all.
        let shown = rowBalances(["Home", "Savings", "Checking", "Cash", "Credit Card", "Rocket Mortgage"])
        XCTAssertEqual(shown.count, 3, "\(shown)")
        XCTAssertEqual(shown.map(\.1), shown.map(\.1).sorted(by: >), "by balance: \(shown)")
        XCTAssertFalse(button(beginsWith: "Credit Card").exists, "the debt is behind See all")
        XCTAssertFalse(button(beginsWith: "Rocket Mortgage").exists, "the mortgage is behind See all")
        XCTAssertTrue(shown.filter { !$0.0.hasPrefix("Home") }.allSatisfy { $0.0.contains("Last transaction") },
                      "every account with transactions says its last one: \(shown)")
        XCTAssertTrue(wait(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Total")).firstMatch).exists,
                      "cash & credit total (there are investments too)")
        let investments = id("dashboard.card.investments")
        scrollTo(investments)
        XCTAssertEqual(investments.label.uppercased(), "INVESTMENTS (2)")
        snap("06-dashboard-accounts-top-three")

        seeAll.tap()
        wait(app.navigationBars["Accounts"])
        XCTAssertTrue(wait(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Total")).firstMatch).exists)
        let card = button(beginsWith: "Credit Card")
        scrollTo(card)
        let listed = rowBalances(["Savings", "Checking", "Cash", "Credit Card"])
        XCTAssertEqual(listed.count, 4, "\(listed)")
        XCTAssertEqual(listed.map(\.1), listed.map(\.1).sorted(by: >), "by balance: \(listed)")
        XCTAssertTrue(listed.last?.0.hasPrefix("Credit Card") ?? false, "debt last: \(listed)")
        XCTAssertTrue(card.label.contains("Last transaction"), card.label)
        snap("07-accounts-list-by-balance")
    }

    func testDashboardAccountsAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        let header = id("dashboard.card.accounts")
        scrollTo(header)
        snap("08-dashboard-accounts-ax-xl")
        let seeAll = app.buttons["See all (6)"]
        scrollTo(seeAll)
        XCTAssertTrue(seeAll.isHittable)
        snap("09-dashboard-accounts-ax-xl-see-all")
        seeAll.tap()
        wait(app.navigationBars["Accounts"])
        snap("10-accounts-list-ax-xl")
    }

    // MARK: Accessibility XL: name and amount never share a line (sign-off review)

    /// Dark (text) pixels in the top-right part of an element: where a side-by-side amount sits and
    /// where a stacked layout leaves only background (light appearance).
    private func textPixelsTopRight(of element: XCUIElement, width: CGFloat = 0.35, height: CGFloat = 0.3) -> Int {
        let shot = XCUIScreen.main.screenshot().image
        guard let cg = shot.cgImage else { return -1 }
        let scale = CGFloat(cg.width) / app.windows.firstMatch.frame.width
        let f = element.frame
        // Leave out the trailing 40 pt (a NavigationLink's chevron).
        let rect = CGRect(x: (f.maxX - 40 - f.width * width) * scale, y: f.minY * scale,
                          width: f.width * width * scale, height: f.height * height * scale)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let crop = cg.cropping(to: rect), let data = crop.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return -1 }
        let bpp = crop.bitsPerPixel / 8, row = crop.bytesPerRow
        var dark = 0
        for y in 0..<crop.height { for x in 0..<crop.width {
            let o = y * row + x * bpp
            if Int(bytes[o]) + Int(bytes[o + 1]) + Int(bytes[o + 2]) < 3 * 110 { dark += 1 }
        } }
        return dark
    }

    private func openAccountsList() {
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
    }

    func testNameAndAmountStackAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL")
        let dashboardTotal = id("dashboard.accountsTotal")
        scrollTo(dashboardTotal)
        XCTAssertTrue(wait(dashboardTotal).exists)
        // The floating Add button's pixels would be sampled if the row stops under it.
        let fab = id("dashboard.addTransaction")
        for _ in 0..<3 where fab.exists && fab.frame.intersects(dashboardTotal.frame) {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.8)
        }
        XCTAssertLessThan(textPixelsTopRight(of: dashboardTotal), 20, "Dashboard Total: the amount is on its own line")
        snap("14-dashboard-total-ax-xl")

        openAccountsList()
        let total = id("accounts.cashTotal")
        scrollTo(total)
        XCTAssertLessThan(textPixelsTopRight(of: wait(total)), 20, "Accounts Total: the amount is on its own line")
        let savings = button(beginsWith: "Savings")
        scrollTo(savings)
        // Since A1 the net worth chart is above the rows: the row can be "hittable" under the tab bar,
        // whose icons would be sampled. Scroll it clear of the tab bar first.
        let tabBarTop = app.tabBars.firstMatch.frame.minY
        for _ in 0..<4 where savings.frame.maxY > tabBarTop { app.swipeUp() }
        // Let the swipe's momentum end: the pixels are sampled at the row's frame.
        var last = CGRect.zero
        for _ in 0..<10 where savings.frame != last {
            last = savings.frame
            Thread.sleep(forTimeInterval: 0.4)
        }
        // The trailing quarter: at AX XL a long name ("Savings") reaches into 35 % of the row's width.
        XCTAssertLessThan(textPixelsTopRight(of: savings, width: 0.25, height: 0.2), 20, "account row: the balance is under the name")
        snap("15-accounts-list-rows-ax-xl")
    }

    /// Negative control for the pixel check: at the default size the amount IS on the name's line.
    func testNameAndAmountSideBySideAtDefaultSize() {
        launch(sampleData: true)
        openAccountsList()
        let total = id("accounts.cashTotal")
        scrollTo(total)
        XCTAssertGreaterThan(textPixelsTopRight(of: wait(total), height: 0.6), 20, "default size: one line")
    }

    // MARK: 7–8. Opening balance empty; onboarding mirrors Add Account

    func testAddAccountOpeningBalanceStartsEmpty() {
        launch()
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"].buttons["Add Account"]).tap()
        let balance = wait(app.textFields["Opening balance"])
        // AmountField reads "Empty" for no value (it read "$0.00" when the field held a 0).
        XCTAssertEqual(balance.value as? String, "Empty", "no 0 to delete")
        XCTAssertEqual(balance.placeholderValue, "0")
        balance.tap()
        balance.typeText("250")
        XCTAssertEqual(balance.value as? String, "$250.00")
        snap("11-add-account-opening-balance")
        app.buttons["Cancel"].tap()
    }

    func testOnboardingFirstAccountMirrorsAddAccount() {
        launch(onboarding: true)
        wait(app.buttons["Get Started"]).tap()
        wait(app.navigationBars["Currency"])
        let next = app.buttons["Continue"]
        for _ in 0..<30 where !next.isHittable { app.swipeUp(velocity: .fast) }
        next.tap()
        wait(app.staticTexts["How do you want to start?"])
        button(beginsWith: "Start empty").tap()
        let balance = wait(app.textFields["Opening balance"])
        XCTAssertEqual(balance.value as? String, "Empty", "empty, placeholder 0")
        let owner = wait(button(beginsWith: "Belongs to"))
        owner.tap()
        XCTAssertTrue(wait(app.buttons["Partner"]).exists)
        XCTAssertTrue(app.buttons["Joint"].exists)
        app.buttons["Joint"].tap()
        XCTAssertTrue(wait(button(beginsWith: "Belongs to")).label.contains("Joint"))
        button(beginsWith: "Type").tap()
        XCTAssertTrue(wait(app.buttons["Investment"]).exists, "the same types as Add Account")
        app.buttons["Checking"].tap()
        snap("12-onboarding-first-account")

        let field = app.textFields["Name (e.g. Chase Checking)"]
        field.tap()
        field.typeText("Joint Checking")
        balance.tap()
        balance.typeText("900")
        wait(app.buttons["form.hideKeyboard"]).tap()
        let addAccount = app.buttons["Add Account"]
        scrollTo(addAccount)
        addAccount.tap()
        wait(tab("Dashboard"))
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        let row = wait(button(beginsWith: "Joint Checking"))
        XCTAssertTrue(row.label.contains("$900.00"), row.label)
        XCTAssertTrue(row.label.contains("Joint"), "owner saved: \(row.label)")
    }

    // MARK: 9. Dollar signs

    /// Update Values: the value field shows the currency symbol in front, like every amount field.
    func testUpdateValuesFieldShowsTheCurrency() {
        launch(sampleData: true)
        let update = id("dashboard.updateValues")
        scrollTo(update)
        wait(update).tap()
        wait(app.navigationBars["Update Values"])
        XCTAssertTrue(app.staticTexts["$"].firstMatch.exists, "currency symbol next to the value field")
        snap("13-update-values-currency")
        app.buttons["Cancel"].tap()
    }
}
