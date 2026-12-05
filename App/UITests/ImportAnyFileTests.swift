import XCTest
import UIKit

/// Import I2 "Any file" (docs/requirements/IMPORT.md §11 UI 5, 11, 12 and IMP-46): an unknown bank
/// layout → "Which column is which?" (prefilled guesses marked, the sign chosen with the file's own
/// rows) → "Which account?" → the preview (pending row, review note) → Import; the second time the
/// mapping is skipped and the account preselected; the day-first question; a wide portfolio sheet
/// → the values preview; paste from a spreadsheet. Screenshots also at Accessibility XL. Fixtures are
/// dated 2025: no test depends on today's date.
final class ImportAnyFileTests: FinanceUITestCase {
    private let axXL = "UICTContentSizeCategoryAccessibilityXL"

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    /// Slow swipes (a fast one skips past a tall AX XL row; a press-drag lands on a menu row and opens
    /// it): first further down the list, then back up.
    private func reveal(_ element: XCUIElement) {
        // A Menu with a custom label reports isHittable false: check that it is on screen instead.
        func onScreen() -> Bool {
            guard element.exists else { return false }
            let window = app.windows.firstMatch.frame, f = element.frame
            return f.minY > window.minY + 120 && f.maxY < window.maxY - 40
        }
        for _ in 0..<20 where !onScreen() { app.swipeUp(velocity: .slow) }
        for _ in 0..<20 where !onScreen() { app.swipeDown(velocity: .slow) }
    }

    private func openImportExport() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
    }

    private func importAFile() {
        let row = id("importExport.importFile")
        scrollTo(row)
        wait(row).tap()
    }

    private func menuChoice(_ menu: XCUIElement, _ option: String) {
        // Lazy lists: the control may be above (after an earlier scroll) or below.
        reveal(menu)
        wait(menu).tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", option)).firstMatch).tap()
        sleep(1)
    }

    /// The system paste control is drawn at its own size at the leading edge of its row: tap it there.
    private func tapPaste(_ paste: XCUIElement) {
        let button = wait(paste)
        let inner = button.buttons.firstMatch
        if inner.exists { inner.tap() } else {
            button.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 40, dy: 0)).tap()
        }
    }

    private func text(beginsWith text: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    /// The format list → "None of these — tell the app which column is which".
    private func chooseMapping() {
        wait(id("importFormats.message"), timeout: 15)
        let map = id("importFormats.map")
        scrollTo(map)
        wait(map).tap()
        wait(app.navigationBars["Which column is which?"], timeout: 10)
    }

    /// The mapping screen's sign control: "Purchases are negative".
    private func chooseNegativePurchases() {
        menuChoice(id("importMapping.sign"), "Negative")
    }

    private func continueMapping() {
        let next = id("importMapping.continue")
        XCTAssertTrue(wait(next).isEnabled, "Continue enabled")
        next.tap()
        waitGone(app.navigationBars["Which column is which?"], timeout: 10)
    }

    /// "Which account?" → New account… → Continue.
    private func answerNewAccount() {
        wait(app.navigationBars["Which account?"], timeout: 10)
        XCTAssertFalse(id("importAccount.continue").isEnabled, "nothing preselected by guess")
        menuChoice(id("importAccount.target.0"), "New account")
        wait(id("importAccount.name.0"))
    }

    // MARK: IMP-33 / IMP-9 / IMP-34 / IMP-14 — an unknown bank file, end to end

    func testUnknownLayoutIsMappedImportedAndRemembered() {
        launch(importFile: "import-credit-union.csv")
        openImportExport()
        importAFile()
        chooseMapping()
        // Prefilled from the header, each marked as a guess; the sign is never prefilled.
        XCTAssertTrue(wait(id("importMapping.guess.date")).exists)
        XCTAssertTrue(id("importMapping.guess.amount").exists)
        XCTAssertFalse(id("importMapping.continue").isEnabled, "the sign must be chosen")
        snap("01-mapping-prefilled-guesses")
        let negative = id("importMapping.signExample.negative")
        scrollTo(negative)
        XCTAssertEqual(negative.label, "In this file: Row 3: SHELL OIL 5544 · -41.10")
        chooseNegativePurchases()
        let sample = id("importMapping.sample")
        scrollTo(sample)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "PAYROLL ACME CORP · $2,500.00 → income"))
            .firstMatch.exists)
        snap("02-mapping-sign-and-sample")
        continueMapping()
        answerNewAccount()
        snap("03-which-account-new")
        id("importAccount.continue").tap()
        wait(app.navigationBars["Import your file"], timeout: 15)
        XCTAssertEqual(id("importPreview.count").label, "5 transactions to add, September 2025")
        XCTAssertTrue(id("importPreview.layoutDetail").label.hasPrefix("Purchases are negative (−4.50)"), id("importPreview.layoutDetail").label)
        XCTAssertTrue(id("importPreview.reviewNote").label.contains("still the app's guesses"), id("importPreview.reviewNote").label)
        let pending = id("importPreview.pending")
        scrollTo(pending)
        XCTAssertEqual(pending.label, "1 pending — it'll be added when you import after it posts.")
        snap("04-preview-pending-review-note")
        let importButton = id("importPreview.import")
        XCTAssertTrue(importButton.isEnabled)
        importButton.tap()
        waitGone(app.navigationBars["Import your file"], timeout: 30)
        XCTAssertTrue(wait(id("importExport.importResult"), timeout: 10).label.hasPrefix("Added 5 transactions to 1 account"))

        // The same layout again: no mapping, the account preselected and said why.
        importAFile()
        wait(app.navigationBars["Which account?"], timeout: 15)
        XCTAssertFalse(app.navigationBars["Which column is which?"].exists)
        XCTAssertEqual(wait(id("importAccount.reason.0")).label, "Last time this file went into this account.")
        XCTAssertTrue(id("importAccount.continue").isEnabled)
        snap("05-second-time-account-preselected")
        id("importAccount.continue").tap()
        wait(app.navigationBars["Import your file"], timeout: 15)
        XCTAssertTrue(id("importPreview.layoutDetail").exists, "the remembered sign is still shown")
        XCTAssertEqual(wait(id("importPreview.nothingToImport")).label, "Everything in this file is already in the app. Nothing to import.")
        XCTAssertFalse(id("importPreview.import").isEnabled)
        snap("06-second-time-nothing-twice")
        id("importPreview.cancel").tap()
    }

    /// The same screens at Accessibility XL: everything wraps, Continue / Import stay in the nav bar.
    func testMappingAndWhichAccountAtAccessibilityXL() {
        launch(contentSize: axXL, importFile: "import-credit-union.csv")
        openImportExport()
        importAFile()
        chooseMapping()
        snap("07-mapping-AX-XL")
        chooseNegativePurchases()
        let sample = id("importMapping.sample")
        scrollTo(sample)
        snap("08-mapping-sample-AX-XL")
        continueMapping()
        answerNewAccount()
        snap("09-which-account-AX-XL")
        id("importAccount.continue").tap()
        wait(app.navigationBars["Import your file"], timeout: 15)
        snap("10-preview-AX-XL")
        XCTAssertTrue(id("importPreview.import").isHittable)
        id("importPreview.cancel").tap()
    }

    // MARK: IMP-13 day-first

    func testDayFirstQuestionIsAskedOnce() {
        launch(importFile: "import-day-first.csv")
        openImportExport()
        importAFile()
        chooseMapping()
        let question = id("importMapping.dateQuestion")
        scrollTo(question)
        XCTAssertEqual(question.label, "Is 03/04/2025 March 4, 2025 or 3 April 2025?")
        chooseNegativePurchases()
        XCTAssertFalse(id("importMapping.continue").isEnabled, "the date order must be answered")
        menuChoice(id("importMapping.dateOrder"), "Day first")
        snap("11-day-first-question")
        continueMapping()
        answerNewAccount()
        id("importAccount.continue").tap()
        wait(app.navigationBars["Import your file"], timeout: 15)
        XCTAssertEqual(id("importPreview.count").label, "3 transactions to add, April 2025 to July 2025")
        XCTAssertTrue(id("importPreview.layoutDetail").label.contains("dates are day first"))
        snap("12-day-first-preview")
        id("importPreview.cancel").tap()
    }

    func testDayFirstQuestionAtAccessibilityXL() {
        launch(contentSize: axXL, importFile: "import-day-first.csv")
        openImportExport()
        importAFile()
        chooseMapping()
        let question = id("importMapping.dateQuestion")
        scrollTo(question)
        snap("13-day-first-question-AX-XL")
        XCTAssertTrue(question.exists)
    }

    // MARK: IMP-46 wide portfolio sheet

    func testWideSheetGoesToTheValuesPreviewAndIsRemembered() {
        launch(importFile: "values-wide.csv")
        openImportExport()
        importAFile()
        // A wide sheet goes straight to the mapping screen, its shape prefilled (and marked a guess).
        wait(app.navigationBars["Which column is which?"], timeout: 15)
        XCTAssertTrue(wait(id("importMapping.kindGuess")).exists)
        snap("14-wide-sheet-mapping")
        let total = id("importMapping.series.3")
        scrollTo(total)
        XCTAssertEqual(total.value as? String, "0", "a total is off by default")
        XCTAssertEqual(id("importMapping.series.0").value as? String, "1")
        let sample = id("importMapping.valuesSample")
        scrollTo(sample)
        XCTAssertEqual(sample.label, "7 values found")
        snap("15-wide-sheet-accounts-total-off")
        continueMapping()
        wait(app.navigationBars["Import Values"], timeout: 15)
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "7 to add · 0 already there · 0 differ from yours")
        XCTAssertTrue(id("valuesImport.layout").label.contains("each column is an account"))
        snap("16-wide-sheet-values-preview")
        id("valuesImport.import").tap()
        waitGone(app.navigationBars["Import Values"], timeout: 15)
        XCTAssertEqual(wait(id("importExport.valuesResult")).label, "Added 7 values (3 new accounts).")

        // Next month's file: straight to the values preview, read the same way.
        importAFile()
        wait(app.navigationBars["Import Values"], timeout: 15)
        XCTAssertTrue(id("valuesImport.layout").label.hasPrefix("Your layout from"), id("valuesImport.layout").label)
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "0 to add · 7 already there · 0 differ from yours")
        snap("17-wide-sheet-remembered")
        id("valuesImport.cancel").tap()
    }

    func testWideSheetByDateAtAccessibilityXL() {
        launch(contentSize: axXL, importFile: "values-wide-by-date.csv")
        openImportExport()
        importAFile()
        wait(app.navigationBars["Which column is which?"], timeout: 15)
        snap("18-wide-by-date-mapping-AX-XL")
        let netWorth = id("importMapping.series.3")
        scrollTo(netWorth)
        XCTAssertEqual(netWorth.value as? String, "0", "Net worth is off by default")
        snap("19-wide-by-date-net-worth-off-AX-XL")
        continueMapping()
        wait(app.navigationBars["Import Values"], timeout: 15)
        snap("20-wide-by-date-values-preview-AX-XL")
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "7 to add · 0 already there · 0 differ from yours")
        id("valuesImport.cancel").tap()
    }

    // MARK: IMP-35 paste

    func testPasteFromASpreadsheet() {
        launch()
        UIPasteboard.general.string = "Posted Date\tPayee\tAmount\n09/22/2025\tPAYROLL ACME CORP\t2500.00\n09/18/2025\tSTARBUCKS #12\t-4.50\n"
        openImportExport()
        let paste = id("importExport.paste")
        scrollTo(paste)
        snap("21-paste-button")
        tapPaste(paste)
        chooseMapping()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "Pasted rows")).firstMatch.exists)
        snap("22-pasted-rows-mapping")
        chooseNegativePurchases()
        continueMapping()
        answerNewAccount()
        XCTAssertEqual(value(of: id("importAccount.name.0")), "Pasted rows")
        id("importAccount.continue").tap()
        wait(app.navigationBars["Import your file"], timeout: 15)
        XCTAssertEqual(id("importPreview.file").label, "Pasted rows")
        XCTAssertEqual(id("importPreview.count").label, "2 transactions to add, September 2025")
        snap("23-pasted-rows-preview")
        id("importPreview.cancel").tap()
    }

    func testPasteAtAccessibilityXL() {
        launch(contentSize: axXL)
        UIPasteboard.general.string = "Date\tFidelity 401k\tTotal\n2025-01-31\t100\t100\n2025-02-28\t110\t110\n"
        openImportExport()
        let paste = id("importExport.paste")
        scrollTo(paste)
        snap("24-paste-button-AX-XL")
        tapPaste(paste)
        wait(app.navigationBars["Which column is which?"], timeout: 15)
        snap("25-pasted-sheet-mapping-AX-XL")
    }

    // MARK: I2 review — bank-looking columns off, months ask for the day

    /// A sheet with checking, savings, card and mortgage columns: only the investment account is on by
    /// default; the others are listed off with the reason.
    func testBankAndLoanColumnsStartOff() {
        launch(importFile: "values-wide-mixed.csv")
        openImportExport()
        importAFile()
        wait(app.navigationBars["Which column is which?"], timeout: 15)
        continueMapping()
        wait(app.navigationBars["Import Values"], timeout: 15)
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "2 to add · 0 already there · 0 differ from yours")
        let checking = id("valuesImport.newAccount.0")
        scrollTo(checking)
        XCTAssertEqual(checking.value as? String, "0", "Chase Checking starts off")
        XCTAssertTrue(app.staticTexts["Looks like a bank or loan account: values here are for investments"].firstMatch.exists)
        // I2 NIT: off, it claims no investment kind; switched on, it says what it will be created as.
        XCTAssertFalse(checking.label.contains("(Brokerage)"), checking.label)
        checking.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: checking)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(checking.label.contains("“Chase Checking” ("), checking.label)
        checking.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == '0'"), evaluatedWith: checking)
        waitForExpectations(timeout: 5)
        let fidelity = id("valuesImport.newAccount.2")
        scrollTo(fidelity)
        XCTAssertEqual(fidelity.value as? String, "1", "Fidelity 401k stays on")
        snap("26-bank-and-loan-columns-off")
        id("valuesImport.cancel").tap()
    }

    func testBankAndLoanColumnsAtAccessibilityXL() {
        launch(contentSize: axXL, importFile: "values-wide-mixed.csv")
        openImportExport()
        importAFile()
        wait(app.navigationBars["Which column is which?"], timeout: 15)
        continueMapping()
        wait(app.navigationBars["Import Values"], timeout: 15)
        let checking = id("valuesImport.newAccount.0")
        scrollTo(checking)
        snap("27-bank-and-loan-columns-off-AX-XL")
        XCTAssertEqual(checking.value as? String, "0")
    }

    /// Month-only dates ("Jan 2025"): asked once, no default; Continue waits for the answer.
    func testMonthOnlyDatesAskForTheDay() {
        launch(importFile: "values-wide-months.csv")
        openImportExport()
        importAFile()
        wait(app.navigationBars["Which column is which?"], timeout: 15)
        let question = id("importMapping.monthQuestion")
        scrollTo(question)
        XCTAssertEqual(question.label, "These are months. Use each month's last day or first day?")
        XCTAssertFalse(id("importMapping.continue").isEnabled, "no default")
        snap("28-months-question")
        menuChoice(id("importMapping.monthDay"), "Last day")
        snap("29-months-answered")
        continueMapping()
        wait(app.navigationBars["Import Values"], timeout: 15)
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "5 to add · 0 already there · 0 differ from yours")
        id("valuesImport.cancel").tap()
    }

    func testMonthOnlyDatesAtAccessibilityXL() {
        launch(contentSize: axXL, importFile: "values-wide-months.csv")
        openImportExport()
        importAFile()
        wait(app.navigationBars["Which column is which?"], timeout: 15)
        let question = id("importMapping.monthQuestion")
        scrollTo(question)
        snap("30-months-question-AX-XL")
        XCTAssertTrue(question.exists)
    }
}
