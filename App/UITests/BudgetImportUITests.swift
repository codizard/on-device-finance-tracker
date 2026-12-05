import XCTest

/// BUDIMP1 "Bring your budgets": a YNAB Plan.csv from Import / Export → "Import a file…" goes to the
/// budget preview (latest full month, hidden / credit card rows left out with the reason, Keep yours
/// vs Use file's) → Import → Undo; a sheet from Budgets → "Import budgets…" asks which column is the
/// category / the monthly amount. Fixtures are dated 2025: the latest full month is always Dec 2025.
final class BudgetImportUITests: FinanceUITestCase {
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testYNABPlanFromImportAFileKeepsYoursAndUndoes() {
        launch(sampleData: true, importFile: "budgets-ynab-plan.csv")
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        let row = id("importExport.importFile")
        scrollTo(row)
        wait(row).tap()
        wait(app.navigationBars["Import Budgets"], timeout: 15)
        XCTAssertTrue(wait(id("budgetImport.month")).label.hasPrefix("Amounts from December 2025"))
        XCTAssertTrue(id("budgetImport.bestKnown").exists)
        snap("01-ynab-plan-preview")
        let leftOut = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Hidden in YNAB.")).firstMatch
        scrollTo(leftOut)
        XCTAssertTrue(leftOut.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "A credit card payment, not spending.")).firstMatch.exists)
        snap("02-ynab-plan-left-out")
        id("budgetImport.import").tap()
        waitGone(app.navigationBars["Import Budgets"], timeout: 15)
        let result = wait(id("importExport.budgetResult"))
        XCTAssertTrue(result.label.contains("Undo is available until you close the app."), result.label)
        snap("03-ynab-plan-imported")
        let undo = id("importExport.undoBudgets")
        scrollTo(undo)
        wait(undo).tap()
        wait(app.buttons["importExport.confirmUndoBudgets"]).tap()
        XCTAssertTrue(wait(id("importExport.budgetUndoResult")).label.hasPrefix("Undid the budget import"))
        snap("04-ynab-plan-undone")
    }

    func testSheetFromBudgetsAsksForTheColumns() {
        launch(importFile: "budgets-sheet.csv")
        tab("Budgets").tap()
        let button = id("budgets.import")
        scrollTo(button)
        wait(button).tap()
        wait(app.navigationBars["Import Budgets"], timeout: 15)
        XCTAssertTrue(wait(id("budgetImport.categoryColumn")).exists)
        XCTAssertTrue(id("budgetImport.amountColumn").exists)
        snap("05-sheet-columns")
        id("budgetImport.import").tap()
        waitGone(app.navigationBars["Import Budgets"], timeout: 15)
        let result = id("budgets.budgetResult")
        scrollTo(result)
        XCTAssertTrue(wait(result).label.hasPrefix("Added 2 budgets"), result.label)
        snap("06-sheet-imported")
    }
}
