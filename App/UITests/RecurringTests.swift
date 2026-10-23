import XCTest

/// Recurring income: monthly salary and twice-a-month payroll.
final class RecurringTests: FinanceUITestCase {
    private func openNewRecurring() {
        tab("More").tap()
        wait(app.buttons["Recurring"]).tap()
        wait(app.navigationBars["Recurring"].buttons["Add Recurring"]).tap()
        wait(app.navigationBars["New Recurring"])
    }

    /// Spouse's payroll on the 15th and the last day: one rule, labelled clearly, paydays upcoming.
    func testTwiceAMonthPayroll() {
        launch()
        openNewRecurring()
        let name = app.textFields["Name (e.g. Rent, Netflix)"]
        name.tap()
        name.typeText("Partner payroll")
        app.buttons["Income"].tap()
        let amount = app.textFields["Amount"]
        amount.tap()
        amount.typeText("2500")
        // Keyboard down: it covers the schedule rows (and the snap shows the payday pickers).
        wait(app.buttons["form.hideKeyboard"]).tap()
        waitGone(app.keyboards.firstMatch)
        XCTAssertTrue(id("recurring.category").label.contains("Salary"), "income rule starts as Salary")
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Repeats")).firstMatch).tap()
        wait(app.buttons["Twice a month"]).tap()
        XCTAssertTrue(wait(id("recurring.semiMonthlyFirst")).label.contains("15th"))
        XCTAssertTrue(id("recurring.semiMonthlySecond").label.contains("Last day"))
        snap("01-twice-a-month-editor")
        app.navigationBars["New Recurring"].buttons["Save"].tap()

        snap("02-twice-a-month-list")
        // The rule's paydays are upcoming (any date: the test must not depend on today), and the
        // rule row states the schedule.
        let upcoming = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Partner payroll"))
        wait(upcoming.firstMatch)
        XCTAssertGreaterThanOrEqual(upcoming.count, 2, "two paydays within the next 30 days")
        let rule = app.descendants(matching: .any)
            .containing(NSPredicate(format: "label CONTAINS %@", "Twice a month (15th & last day)")).firstMatch
        XCTAssertTrue(rule.waitForExistence(timeout: 5), "rule row with its schedule label")
    }

    /// Backlog 1: a new income rule starts as Salary (marked as a suggestion); back to Expense removes
    /// it; a category the user picked stays.
    func testNewIncomeRuleSuggestsSalary() {
        launch()
        openNewRecurring()
        XCTAssertTrue(wait(id("recurring.category")).label.contains("None"), id("recurring.category").label)
        app.buttons["Income"].tap()
        XCTAssertTrue(id("recurring.category").label.contains("Salary"), id("recurring.category").label)
        XCTAssertTrue(wait(id("recurring.suggestedCategory")).exists)
        snap("03-income-rule-salary")
        app.buttons["Expense"].tap()
        XCTAssertTrue(id("recurring.category").label.contains("None"), id("recurring.category").label)
        XCTAssertFalse(id("recurring.suggestedCategory").exists)

        // The user's pick is kept across type changes.
        app.buttons["Income"].tap()
        id("recurring.category").tap()
        wait(app.buttons.containing(NSPredicate(format: "label ENDSWITH %@", "Other Income")).firstMatch).tap()
        XCTAssertTrue(id("recurring.category").label.contains("Other Income"), id("recurring.category").label)
        XCTAssertFalse(id("recurring.suggestedCategory").exists)
        app.buttons["Expense"].tap()
        app.buttons["Income"].tap()
        XCTAssertTrue(id("recurring.category").label.contains("Other Income"), id("recurring.category").label)

        // An explicit "None" is a pick too.
        id("recurring.category").tap()
        wait(app.buttons["None"]).tap()
        app.buttons["Expense"].tap()
        app.buttons["Income"].tap()
        XCTAssertTrue(id("recurring.category").label.contains("None"), id("recurring.category").label)
    }

    /// The payer's income history wins over the default; a payer the user only shops at (a refund)
    /// gets no default.
    func testIncomeRuleFollowsThePayer() {
        launch(sampleData: true)
        openNewRecurring()
        app.buttons["Income"].tap()
        XCTAssertTrue(wait(id("recurring.category")).label.contains("Salary"), id("recurring.category").label)
        XCTAssertTrue(wait(id("recurring.suggestedCategory")).label.hasPrefix("Suggested for income"))
        let merchant = app.textFields["Merchant (optional)"]
        // The sample payroll payer has Salary history: the footer says so.
        merchant.tap()
        merchant.typeText("Acme Corp Payroll")
        XCTAssertTrue(id("recurring.category").label.contains("Salary"), id("recurring.category").label)
        XCTAssertEqual(wait(id("recurring.suggestedCategory")).label, "Last used for this payer.")
        merchant.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 17))
        merchant.typeText("Costco")
        XCTAssertTrue(id("recurring.category").label.contains("None"), id("recurring.category").label)
        XCTAssertFalse(id("recurring.suggestedCategory").exists)
    }

    /// Two different days are required; the same day twice can't be saved.
    func testSameDayTwiceCannotBeSaved() {
        launch()
        openNewRecurring()
        let name = app.textFields["Name (e.g. Rent, Netflix)"]
        name.tap()
        name.typeText("Rent split")
        wait(app.buttons["form.hideKeyboard"]).tap()
        waitGone(app.keyboards.firstMatch)
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Repeats")).firstMatch).tap()
        wait(app.buttons["Twice a month"]).tap()
        wait(id("recurring.semiMonthlySecond")).tap()
        // The day menu opens scrolled to the current choice ("Last day"); scroll it up to the 15th.
        let fifteenth = app.buttons["15th"]
        for _ in 0..<4 where !fifteenth.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        }
        fifteenth.tap()
        XCTAssertTrue(app.staticTexts["Choose two different days."].waitForExistence(timeout: 3))
        XCTAssertFalse(app.navigationBars["New Recurring"].buttons["Save"].isEnabled)
        XCTAssertTrue(id("recurring.semiMonthlyFirst").label.hasPrefix("First day"), "expense wording")
    }
}
