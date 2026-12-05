import XCTest

/// BUDSUG1 "Suggest from my spending": with sample data, Budgets → "Suggest from my spending…" shows one row per
/// top-level category ("usually … · suggest …", a tick, a stepper, Keep yours / Use) → Save → Undo; an empty
/// store shows the empty-state button and "Not enough history yet". Written, not yet run (PRODUCT.md backlog).
final class BudgetSuggestUITests: FinanceUITestCase {
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testSuggestFromSampleSpendingSavesAndUndoes() {
        launch(sampleData: true)
        tab("Budgets").tap()
        let button = id("budgets.suggest")
        scrollTo(button)
        wait(button).tap()
        wait(app.navigationBars["Suggested Budgets"], timeout: 15)
        XCTAssertTrue(wait(id("budgetSuggest.months")).label.contains("full months"))
        XCTAssertTrue(id("budgetSuggest.sample").exists, "the sample set is the only history")
        let firstRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "budgetSuggest.row.")).firstMatch
        XCTAssertTrue(wait(firstRow).label.contains("usually"), firstRow.label)
        XCTAssertTrue(firstRow.label.contains("suggest"), firstRow.label)
        snap("01-suggestions")

        let save = id("budgetSuggest.save")
        if !save.isEnabled {
            // Every suggested category has a sample budget: choose "Use …" on the first one.
            let choice = app.segmentedControls.matching(NSPredicate(format: "identifier BEGINSWITH %@", "budgetSuggest.choice.")).firstMatch
            scrollTo(choice)
            wait(choice).buttons.element(boundBy: 1).tap()
            snap("02-use-suggestion")
        }
        XCTAssertTrue(save.isEnabled)
        save.tap()
        waitGone(app.navigationBars["Suggested Budgets"], timeout: 15)
        let result = id("budgets.suggestResult")
        scrollTo(result)
        XCTAssertTrue(wait(result).label.contains("Undo is available until you close the app."), result.label)
        snap("03-saved")

        let undo = id("budgets.undoSuggest")
        scrollTo(undo)
        wait(undo).tap()
        wait(app.buttons["budgets.confirmUndoSuggest"]).tap()
        XCTAssertTrue(wait(id("budgets.suggestUndoResult")).label.hasPrefix("Undid the suggested budgets"))
        snap("04-undone")
    }

    func testEmptyBudgetsOffersSuggestionsAndSaysWhenHistoryIsShort() {
        launch()
        tab("Budgets").tap()
        let button = wait(id("budgets.suggestEmpty"))
        snap("05-empty-budgets")
        button.tap()
        wait(app.navigationBars["Suggested Budgets"], timeout: 15)
        XCTAssertTrue(wait(id("budgetSuggest.notEnough")).exists)
        XCTAssertFalse(id("budgetSuggest.save").isEnabled, "nothing to save")
        snap("06-not-enough-history")
        app.buttons["Cancel"].tap()
        waitGone(app.navigationBars["Suggested Budgets"])
    }
}
