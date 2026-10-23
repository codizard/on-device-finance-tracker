import XCTest

/// First-time merchants get a category guess instead of "Uncategorized" (iteration 2).
final class CategorySuggestionTests: FinanceUITestCase {
    /// Typing a merchant with no history suggests a category, marked as a suggestion, and it saves.
    func testTypedNewMerchantGetsSuggestedCategory() {
        launch()
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("12.50")
        // Keyboard bar "Next" moves on to the merchant (works on small phones where the field is
        // under the keyboard).
        wait(id("entry.nextField")).tap()
        let merchant = id("entry.merchant")
        app.typeText("Trader Joe's")
        let category = id("entry.category")
        XCTAssertTrue(category.label.contains("Groceries"), category.label)
        XCTAssertTrue(category.label.contains("Suggested"), category.label)
        // Visible with the keyboard up, right under the merchant.
        XCTAssertTrue(wait(id("entry.suggestedCategory")).isHittable)
        snap("01-typed-suggestion")

        // Clearing the merchant clears the suggestion.
        merchant.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12))
        XCTAssertTrue(category.label.contains("Uncategorized"), category.label)
        merchant.typeText("Shell")
        XCTAssertTrue(category.label.contains("Gas"), category.label)

        id("entry.save").tap()
        waitGone(id("entry.amount"))
        tab("Transactions").tap()
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Gas")).firstMatch)
        snap("02-saved-with-guess")
    }

    /// A category the user picked is never replaced by a suggestion.
    func testPickedCategoryIsKept() {
        launch()
        tab("Add").tap()
        let merchant = wait(id("entry.merchant"))
        merchant.tap()
        merchant.typeText("Corner Shop")
        id("entry.category").tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Restaurants")).firstMatch).tap()
        XCTAssertTrue(wait(id("entry.category")).label.contains("Restaurants"))
        merchant.tap()
        merchant.typeText(" Coffee")
        XCTAssertTrue(id("entry.category").label.contains("Restaurants"), id("entry.category").label)
        XCTAssertFalse(id("entry.category").label.contains("Suggested"))
    }

    /// A receipt from a new merchant fills a guessed category, says so, and marks it as a guess.
    func testReceiptFromNewMerchantGetsCategory() {
        launch(receipt: "receipt-cafe.png")
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        let row = wait(id("entry.receipt"))
        snap("03-receipt-guess")
        XCTAssertTrue(id("entry.category").label.contains("Coffee"), id("entry.category").label)
        XCTAssertTrue(id("entry.category").label.contains("Suggested"), id("entry.category").label)
        XCTAssertTrue(row.label.contains("category"), row.label)
    }

    /// Income gets no keyword guess: switching an "Amazon" expense to income replaces the Shopping
    /// guess with the income default (Salary), still marked as a suggestion.
    func testIncomeReplacesAKeywordGuess() {
        launch()
        tab("Add").tap()
        let merchant = wait(id("entry.merchant"))
        merchant.tap()
        merchant.typeText("Amazon")
        XCTAssertTrue(id("entry.category").label.contains("Shopping"), id("entry.category").label)
        // Merchant focus scrolled the type picker away: bring it back.
        showTopOfEntryForm()
        wait(app.buttons["Income"]).tap()
        let category = id("entry.category")
        XCTAssertFalse(category.label.contains("Shopping"), category.label)
        XCTAssertTrue(category.label.contains("Salary"), category.label)
        XCTAssertTrue(category.label.contains("Suggested"), category.label)
    }

    /// Typed suggestion → receipt's category replaces it → Remove: the typed suggestion is back, still a
    /// suggestion.
    func testRemoveReceiptRestoresTypedSuggestion() {
        launch(receipt: "receipt-cafe.png")
        tab("Add").tap()
        let merchant = wait(id("entry.merchant"))
        merchant.tap()
        merchant.typeText("Shell")
        XCTAssertTrue(id("entry.category").label.contains("Gas"))
        id("entry.scanReceipt").tap()
        takeFixturePhoto()
        // A suggestion is not the user's pick: the receipt's category replaces it.
        XCTAssertTrue(wait(id("entry.category")).label.contains("Coffee"), id("entry.category").label)
        wait(id("entry.receiptOptions")).tap()
        wait(app.buttons["Remove Receipt"]).tap()
        wait(id("entry.scanReceipt"))
        XCTAssertTrue(id("entry.category").label.contains("Gas"))
        XCTAssertTrue(id("entry.category").label.contains("Suggested"), id("entry.category").label)
    }

    /// A receipt's category (even a keyword guess) is never replaced by retyping the merchant.
    func testRetypingMerchantKeepsReceiptCategory() {
        launch(receipt: "receipt-cafe.png")
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        let merchant = wait(id("entry.merchant"))
        merchant.tap()
        merchant.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 30))
        merchant.typeText("Corner Spot")
        let category = id("entry.category")
        XCTAssertTrue(category.label.contains("Coffee"), category.label)
        XCTAssertTrue(category.label.contains("Suggested"), category.label)
        XCTAssertTrue(id("entry.receipt").label.contains("category"), id("entry.receipt").label)
    }

    /// Expense → Transfer → Expense brings the typed suggestion back.
    func testTypeRoundTripSuggestsAgain() {
        launch()
        tab("Add").tap()
        let merchant = wait(id("entry.merchant"))
        merchant.tap()
        merchant.typeText("Shell")
        showTopOfEntryForm()
        wait(app.buttons["Transfer"]).tap()
        app.buttons["Expense"].tap()
        XCTAssertTrue(wait(id("entry.category")).label.contains("Gas"), id("entry.category").label)
    }

    /// Backlog 1: Income fills Salary as a suggestion even before a merchant is typed; a new payer
    /// keeps it; back to Expense removes it; it saves as Salary.
    func testIncomeStartsAsSalary() {
        launch()
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("3150")
        wait(id("entry.hideKeyboard")).tap()
        app.buttons["Income"].tap()
        let category = id("entry.category")
        XCTAssertTrue(category.label.contains("Salary"), category.label)
        XCTAssertTrue(category.label.contains("Suggested"), category.label)
        app.buttons["Expense"].tap()
        XCTAssertTrue(category.label.contains("Uncategorized"), category.label)
        app.buttons["Income"].tap()
        let merchant = id("entry.merchant")
        merchant.tap()
        merchant.typeText("Acme Payroll")
        XCTAssertTrue(category.label.contains("Salary"), category.label)
        // Tapped with the keyboard down: the merchant section still scrolls up, so the whole
        // suggestion line is above the keyboard bar.
        let line = wait(id("entry.suggestedCategory"))
        XCTAssertTrue(line.isHittable)
        XCTAssertLessThanOrEqual(line.frame.maxY, wait(id("entry.hideKeyboard")).frame.minY, "suggestion line not covered")
        snap("11-income-salary")
        id("entry.save").tap()
        waitGone(id("entry.amount"))
        tab("Transactions").tap()
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Salary")).firstMatch)
    }

    /// Sign-off finding: editing a saved, uncategorized income and fixing the payer's name must not
    /// turn it into Salary (editing never changes the category silently).
    func testEditingUncategorizedIncomeKeepsItUncategorized() {
        launch()
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("75")
        wait(id("entry.hideKeyboard")).tap()
        app.buttons["Income"].tap()
        let merchant = id("entry.merchant")
        merchant.tap()
        merchant.typeText("Acme Refnd")
        wait(id("entry.hideKeyboard")).tap()
        id("entry.category").tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Uncategorized")).firstMatch).tap()
        XCTAssertTrue(wait(id("entry.category")).label.contains("Uncategorized"), id("entry.category").label)
        id("entry.save").tap()
        waitGone(id("entry.amount"))

        tab("Transactions").tap()
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Acme Refnd")).firstMatch).tap()
        wait(app.buttons["Edit"]).tap()
        let editMerchant = wait(id("entry.merchant"))
        editMerchant.tap()
        editMerchant.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "nd")
        XCTAssertTrue(id("entry.category").label.contains("Uncategorized"), id("entry.category").label)
        XCTAssertFalse(id("entry.category").label.contains("Suggested"), id("entry.category").label)
    }

    /// User feedback 2026-10-09: the Income picker listed Groceries and every expense category.
    /// Income shows the Income group; everything else is folded under "Other categories".
    func testCategoryPickerFitsTheType() {
        launch()
        tab("Add").tap()
        wait(id("entry.amount"))
        app.buttons["Income"].tap()
        id("entry.category").tap()
        wait(app.navigationBars["Category"])
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Salary")).firstMatch.exists)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Groceries")).firstMatch.exists)
        snap("10-income-categories")
        wait(app.buttons["categoryPicker.showOther"]).tap()
        XCTAssertTrue(wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Groceries")).firstMatch).exists)
        app.navigationBars["Category"].buttons.firstMatch.tap()

        // Expense: no Income group up front.
        wait(app.buttons["Expense"]).tap()
        id("entry.category").tap()
        wait(app.navigationBars["Category"])
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Groceries")).firstMatch.exists)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Salary")).firstMatch.exists)
    }
}
