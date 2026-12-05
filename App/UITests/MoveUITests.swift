import XCTest

/// MOVE1 "Move from another app": the checklist from Import / Export (Monarch: transactions + balances
/// together, then a Fidelity positions file; the progress lines come from the data), "Check my move", the
/// onboarding entry (step by step → "Your data is in") and the empty Dashboard's line with "Hide from the
/// Dashboard" — with screenshots, also at Accessibility XL. Fixtures are dated 2025.
final class MoveUITests: FinanceUITestCase {
    private let axXL = "UICTContentSizeCategoryAccessibilityXL"

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<15 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    private func scrollUpTo(_ element: XCUIElement) {
        for _ in 0..<15 where !(element.exists && element.isHittable) { app.swipeDown() }
    }

    private func openChecklistFromImportExport() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(id("importExport.move")).tap()
        wait(app.navigationBars["Move from another app"])
    }

    private func tapImport(_ title: String) {
        let button = id("importPreview.import")
        XCTAssertTrue(wait(button, timeout: 15).isEnabled)
        button.tap()
        waitGone(app.navigationBars[title], timeout: 30)
    }

    /// Monarch, in order: the transactions and balances files picked together → the preview → Import; the
    /// step shows "Transactions: 7 from Monarch, Sep 2025" and is done; then Fidelity positions → the step
    /// shows "Positions: Fidelity …5678 as of Oct 12"; then Check my move (read-only).
    func testMonarchMoveFromImportExport() {
        launch(importFiles: ["import-monarch.csv+import-monarch-balances.csv", "positions-fidelity.csv"])
        openChecklistFromImportExport()
        XCTAssertTrue(id("move.step.transactions").exists)
        XCTAssertTrue(app.staticTexts[MonarchHint.transactions].exists || app.staticTexts.containing(
            NSPredicate(format: "label BEGINSWITH %@", "Monarch: Settings → Data")).firstMatch.exists,
                      "the existing how-to-get-the-file text")
        XCTAssertFalse(id("move.progress.transactions").exists, "nothing imported yet")
        snap("01-checklist-monarch-empty")

        id("move.import.transactions").tap()
        wait(app.navigationBars["Import from Monarch"], timeout: 20)
        XCTAssertTrue(id("importPreview.balancesFile").exists, "both files in one preview")
        snap("02-monarch-preview")
        tapImport("Import from Monarch")
        let line = wait(id("move.progress.transactions"), timeout: 10)
        XCTAssertTrue(line.label.hasPrefix("Transactions: 7 from Monarch"), line.label)
        let balancesLine = id("move.progress.balances")   // the next step: below the fold in the lazy list
        scrollTo(balancesLine)
        XCTAssertTrue(wait(balancesLine).label.hasPrefix("Balances"), balancesLine.label)
        snap("03-checklist-after-transactions")

        let positions = id("move.import.positions")
        scrollTo(positions)
        positions.tap()
        let target = wait(id("positions.target.0"), timeout: 15)
        target.tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "New investment account")).firstMatch).tap()
        id("positions.import").tap()
        waitGone(id("positions.import"), timeout: 20)
        let positionsLine = id("move.progress.positions")
        scrollTo(positionsLine)
        XCTAssertTrue(wait(positionsLine).label.hasPrefix("Positions: Fidelity …5678 as of Oct 12"), positionsLine.label)
        snap("04-checklist-after-positions")

        let check = id("move.checkLink")
        scrollTo(check)
        check.tap()
        wait(app.navigationBars["Check my move"])
        XCTAssertTrue(id("move.check.compare").exists)
        snap("05-check-my-move")
    }

    /// The source picker changes the steps: My bank's files lists the bank downloads (no budgets step); a
    /// spreadsheet offers paste and a Budgets step that opens the budget import (BUDIMP1).
    func testSourcePickerChangesTheSteps() {
        launch()
        openChecklistFromImportExport()
        id("move.source").tap()
        wait(app.buttons["My bank's files"]).tap()
        XCTAssertTrue(wait(app.staticTexts["Each account's download"]).exists)
        XCTAssertFalse(id("move.step.budgets").exists)
        snap("06-checklist-bank-files")
        id("move.source").tap()
        wait(app.buttons["A spreadsheet"]).tap()
        XCTAssertTrue(wait(id("move.paste.transactions")).exists)
        // BUDIMP1 landed: the Budgets step opens the budget import (it was "coming soon" before).
        let budgets = id("move.import.budgets")
        scrollTo(budgets)
        XCTAssertTrue(wait(budgets).exists)
        XCTAssertEqual(budgets.label, "Import budgets…")
        snap("07-checklist-spreadsheet")
    }

    /// Onboarding → Bring my data → Step by step → import Monarch in the checklist → Done → "Your data is in".
    func testOnboardingStepByStep() {
        launch(onboarding: true, importFile: "import-monarch.csv")
        wait(app.buttons["Get Started"]).tap()
        wait(app.navigationBars["Currency"])
        let next = app.buttons["Continue"]
        for _ in 0..<30 where !next.isHittable { app.swipeUp(velocity: .fast) }
        next.tap()
        wait(id("onboarding.bringData")).tap()
        wait(id("onboarding.moveChecklist")).tap()
        wait(app.navigationBars["Move from another app"])
        snap("08-onboarding-checklist")
        id("move.import.transactions").tap()
        wait(app.navigationBars["Import from Monarch"], timeout: 20)
        tapImport("Import from Monarch")
        XCTAssertTrue(wait(id("move.progress.transactions"), timeout: 10).label.hasPrefix("Transactions: 7 from Monarch"))
        id("move.done").tap()
        let result = wait(id("onboarding.importResult"), timeout: 10)
        XCTAssertTrue(result.label.hasPrefix("Added 7 transactions"), result.label)
        snap("09-onboarding-your-data-is-in")
    }

    /// The empty Dashboard offers the checklist; "Hide from the Dashboard" hides the line (Import / Export keeps it).
    func testEmptyDashboardLineAndHide() {
        launch()
        let line = wait(id("dashboard.moveLine"))
        snap("10-dashboard-move-line")
        line.tap()
        wait(app.navigationBars["Move from another app"])
        let hide = id("move.hide")
        scrollTo(hide)
        hide.tap()
        XCTAssertFalse(id("move.hide").exists)
        app.navigationBars.buttons.firstMatch.tap()
        waitGone(app.navigationBars["Move from another app"])
        XCTAssertFalse(id("dashboard.moveLine").exists, "hidden")
        snap("11-dashboard-line-hidden")
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        XCTAssertTrue(wait(id("importExport.move")).exists, "still in Import / Export")
    }

    /// Accessibility XL: the steps and hints wrap; nothing is cut.
    func testChecklistAtAccessibilityXL() {
        launch(contentSize: axXL)
        openChecklistFromImportExport()
        snap("12-checklist-axxl-top")
        scrollTo(id("move.checkLink"))
        snap("13-checklist-axxl-bottom")
    }
}

private enum MonarchHint {
    static let transactions = "Monarch: Settings → Data → Download Transactions (one account: the account → Edit → Download transactions)."
}
