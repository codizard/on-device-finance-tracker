import XCTest

/// The entry form and the receipt flow (scan → autofill → save).
final class EntryFormTests: FinanceUITestCase {
    /// One commit button: Save in the nav bar. The keyboard bar has only a hide icon.
    func testSingleSaveAndScanRowUnderAmount() {
        launch()
        tab("Add").tap()
        wait(id("entry.amount"))
        snap("01-new-entry")
        XCTAssertFalse(app.buttons["Done"].exists, "keyboard Done duplicates Save")
        XCTAssertTrue(id("entry.scanReceipt").isHittable, "scan row is visible without scrolling")
        XCTAssertFalse(app.buttons["Attach Receipt"].exists)
    }

    /// The decimal pad has no return key: the keyboard bar's hide button puts it away.
    func testHideKeyboardButton() throws {
        launch()
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        let keyboard = app.keyboards.firstMatch
        guard keyboard.waitForExistence(timeout: 3) else {
            throw XCTSkip("No software keyboard (hardware keyboard connected)")
        }
        wait(id("entry.hideKeyboard")).tap()
        waitGone(keyboard)
    }

    /// Scanning into an empty form fills amount, merchant and date, says so, and keeps the keyboard down.
    func testScanFillsEmptyForm() {
        launch(receipt: "receipt-grocery.png")
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        let receiptRow = wait(id("entry.receipt"))
        snap("02-after-scan")
        XCTAssertEqual(value(of: id("entry.amount")), "$23.47")
        XCTAssertTrue(value(of: id("entry.merchant")).localizedCaseInsensitiveContains("trader"),
                      "merchant was \(value(of: id("entry.merchant")))")
        XCTAssertTrue(receiptRow.label.contains("Filled amount, merchant, date and category"), receiptRow.label)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "keyboard must not cover the filled form")

        id("entry.save").tap()
        waitGone(id("entry.amount"))
        tab("Transactions").tap()
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "23.47")).firstMatch)
        snap("03-saved-in-list")
    }

    /// What the user typed wins over the receipt.
    func testTypedAmountIsKept() {
        launch(receipt: "receipt-grocery.png")
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("20")
        id("entry.scanReceipt").tap()
        takeFixturePhoto()
        let receiptRow = wait(id("entry.receipt"))
        snap("04-typed-then-scan")
        XCTAssertEqual(value(of: id("entry.amount")), "$20.00")
        XCTAssertFalse(receiptRow.label.contains("amount"), receiptRow.label)
        XCTAssertTrue(receiptRow.label.contains("merchant"), receiptRow.label)
    }

    /// Changing a filled field makes it the user's: the caption stops claiming it.
    func testEditingAFilledFieldUpdatesTheCaption() {
        launch(receipt: "receipt-grocery.png")
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        let merchant = wait(id("entry.merchant"))
        merchant.tap()
        merchant.typeText(" Downtown")
        XCTAssertTrue(id("entry.receipt").label.contains("Filled amount, date and category"), id("entry.receipt").label)
    }

    /// Replace: the second receipt's merchant has no history, so the first one's category must go.
    func testReplaceDropsTheOldReceiptsCategory() {
        launch(sampleData: true, receipts: ["receipt-grocery.png", "receipt-cafe.png"])
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        XCTAssertTrue(id("entry.category").label.contains("Groceries"), "history category: \(id("entry.category").label)")
        snap("05-first-receipt")

        wait(id("entry.receiptOptions")).tap()
        wait(app.buttons["Replace Receipt"]).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        snap("06-replaced")
        XCTAssertEqual(value(of: id("entry.amount")), "$13.03")
        XCTAssertTrue(value(of: id("entry.merchant")).localizedCaseInsensitiveContains("blue bottle"))
        XCTAssertFalse(id("entry.category").label.contains("Groceries"), "stale category: \(id("entry.category").label)")
    }

    /// Remove: the photo and the values it filled go; the scan row comes back.
    func testRemoveUndoesTheFill() {
        launch(receipt: "receipt-grocery.png")
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receiptOptions")).tap()
        wait(app.buttons["Remove Receipt"]).tap()
        wait(id("entry.scanReceipt"))
        snap("07-removed")
        XCTAssertEqual(value(of: id("entry.amount")), "Empty")
        XCTAssertEqual(value(of: id("entry.merchant")), "")
        XCTAssertFalse(app.navigationBars["New Transaction"].buttons["Save"].isEnabled)
    }

    /// Dashboard "Scan Receipt" goes straight to capture; cancelling it closes everything.
    func testDashboardScanCancelClosesForm() {
        launch(receipt: "receipt-cafe.png")
        wait(id("dashboard.scanReceipt")).tap()
        wait(app.buttons["Take Photo"])
        // One window (user feedback): the capture is the sheet, no form under it.
        XCTAssertFalse(app.navigationBars["New Transaction"].exists, "no second window under the capture")
        snap("08-dashboard-scan-capture")
        app.navigationBars["Scan Receipt"].buttons["Cancel"].tap()
        waitGone(id("entry.amount"))
        waitGone(app.navigationBars["Scan Receipt"])
    }

    /// The form's own Scan Receipt row: the capture takes over the same sheet, and Cancel brings the
    /// form back with what was typed.
    func testScanFromFormKeepsTypedValues() {
        launch(receipt: "receipt-cafe.png")
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("7.5")
        id("entry.scanReceipt").tap()
        wait(app.buttons["Take Photo"])
        XCTAssertFalse(app.navigationBars["New Transaction"].exists, "the capture replaces the form in the sheet")
        app.navigationBars["Scan Receipt"].buttons["Cancel"].tap()
        XCTAssertEqual(value(of: wait(id("entry.amount"))), "$7.50")
    }

    /// While the capture shows, a swipe-down doesn't close the sheet (a photo being read and saved
    /// would be orphaned; what was typed would be lost). Cancel is the way out.
    func testSwipeDuringCaptureKeepsTheSheet() {
        launch(receipt: "receipt-cafe.png")
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("7.5")
        id("entry.scanReceipt").tap()
        wait(app.navigationBars["Scan Receipt"])
        dragSheetDown("Scan Receipt")
        sleep(1)
        XCTAssertTrue(app.navigationBars["Scan Receipt"].exists, "the sheet stays open")
        app.navigationBars["Scan Receipt"].buttons["Cancel"].tap()
        XCTAssertEqual(value(of: wait(id("entry.amount"))), "$7.50")
        // Also an empty Dashboard capture (nothing typed yet): the swipe is blocked, Cancel closes it.
        app.navigationBars["New Transaction"].buttons["Cancel"].tap()
        waitGone(id("entry.amount"))
        wait(id("dashboard.scanReceipt")).tap()
        wait(app.navigationBars["Scan Receipt"])
        dragSheetDown("Scan Receipt")
        sleep(1)
        XCTAssertTrue(app.navigationBars["Scan Receipt"].exists, "an empty capture isn't swiped away either")
        app.navigationBars["Scan Receipt"].buttons["Cancel"].tap()
        waitGone(app.navigationBars["Scan Receipt"])
        XCTAssertFalse(app.navigationBars["New Transaction"].exists, "first Cancel closes the whole sheet")
    }

    /// Only the first capture closes the form; a later cancelled scan keeps what was filled.
    func testDashboardScanLaterCancelKeepsForm() {
        launch(receipt: "receipt-cafe.png")
        wait(id("dashboard.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receiptOptions")).tap()
        wait(app.buttons["Replace Receipt"]).tap()
        wait(app.navigationBars["Scan Receipt"]).buttons["Cancel"].tap()
        waitGone(app.navigationBars["Scan Receipt"])
        XCTAssertTrue(id("entry.amount").exists, "form must stay open")
        XCTAssertEqual(value(of: id("entry.amount")), "$13.03")
    }

    /// Dashboard "Scan Receipt" → photo → filled form → Save → in the list.
    func testDashboardScanToSave() {
        launch(receipt: "receipt-cafe.png")
        wait(id("dashboard.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        snap("09-dashboard-scan-filled")
        XCTAssertEqual(value(of: id("entry.amount")), "$13.03")
        id("entry.save").tap()
        waitGone(id("entry.amount"))
        tab("Transactions").tap()
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "13.03")).firstMatch)
    }

    /// Editing a saved transaction: a receipt never overwrites silently; "Use Receipt Values" does.
    func testEditAttachOffersReceiptValues() {
        launch(sampleData: true, receipt: "receipt-grocery.png")
        tab("Transactions").tap()
        let firstRow = app.collectionViews.buttons.element(boundBy: 0)
        wait(firstRow).tap()
        wait(app.buttons["Edit"]).tap()
        let amountBefore = value(of: wait(id("entry.amount")))
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        snap("10-edit-receipt-attached")
        XCTAssertEqual(value(of: id("entry.amount")), amountBefore, "edit must not be overwritten silently")
        let use = wait(id("entry.useReceiptValues"))
        XCTAssertTrue(use.label.contains("amount"), use.label)
        use.tap()
        snap("11-edit-receipt-used")
        XCTAssertEqual(value(of: id("entry.amount")), "$23.47")
        XCTAssertFalse(id("entry.useReceiptValues").exists)
    }

    /// Edit → Use receipt A → Replace with B: A's values are undone, B is offered, caption is gone.
    func testEditUseThenReplace() {
        launch(sampleData: true, receipts: ["receipt-grocery.png", "receipt-cafe.png"])
        tab("Transactions").tap()
        wait(app.collectionViews.buttons.element(boundBy: 0)).tap()
        wait(app.buttons["Edit"]).tap()
        let amountBefore = value(of: wait(id("entry.amount")))
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.useReceiptValues")).tap()
        XCTAssertEqual(value(of: id("entry.amount")), "$23.47")
        wait(id("entry.receiptOptions")).tap()
        wait(app.buttons["Replace Receipt"]).tap()
        takeFixturePhoto()
        wait(id("entry.useReceiptValues"))
        snap("12-edit-use-then-replace")
        XCTAssertEqual(value(of: id("entry.amount")), amountBefore, "receipt A's amount must be undone")
        XCTAssertFalse(id("entry.receipt").label.contains("Filled"), id("entry.receipt").label)
    }

    /// Typed values are never lost to a stray swipe: once something is entered, only Cancel closes.
    func testSwipeDownDoesNotDiscardTypedValues() {
        launch()
        // Negative control: the same drag DOES close an untouched form (so the gesture is real).
        tab("Add").tap()
        wait(id("entry.amount"))
        dragSheetDown()
        waitGone(id("entry.amount"))

        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("9.99")
        id("entry.hideKeyboard").tap()
        dragSheetDown()
        XCTAssertTrue(id("entry.amount").waitForExistence(timeout: 2), "sheet must stay open")
        XCTAssertEqual(value(of: id("entry.amount")), "$9.99")
    }

    /// A press-and-drag from the bar to the bottom: this gesture DOES close an unlocked sheet
    /// (`swipeDown()` doesn't, and is unreliable on sheets — SESSION_HANDOFF §5).
    private func dragSheetDown(_ bar: String = "New Transaction") {
        let nav = app.navigationBars[bar]
        nav.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    }

    /// Backlog: the same receipt scanned twice says "Already saved", and Save still saves.
    func testSameReceiptTwiceSaysAlreadySaved() {
        launch(receipts: ["receipt-grocery.png", "receipt-grocery.png"])
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        XCTAssertFalse(id("entry.duplicateWarning").exists, "nothing saved yet")
        id("entry.save").tap()
        waitGone(id("entry.amount"))

        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        let warning = wait(id("entry.duplicateWarning"))
        XCTAssertTrue(warning.label.hasPrefix("Already saved on"), warning.label)
        XCTAssertTrue(warning.label.contains("in Cash"), "says where to find it: \(warning.label)")
        XCTAssertTrue(warning.label.hasSuffix("Save only if this is another one."), warning.label)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(warning.frame), "fully on screen after a scan")
        snap("12-already-saved")

        // A different amount is a different purchase.
        let amount = id("entry.amount")
        amount.tap()
        amount.typeText(XCUIKeyboardKey.delete.rawValue + "8")
        waitGone(id("entry.duplicateWarning"))
        XCTAssertFalse(id("entry.duplicateBarNote").exists)
        amount.typeText(XCUIKeyboardKey.delete.rawValue + "7")
        wait(id("entry.duplicateWarning"))
        // Keyboard up on the amount: the full line may be under the keyboard, the bar note is not.
        let note = wait(id("entry.duplicateBarNote"))
        XCTAssertTrue(note.label.hasPrefix("Already saved on"), note.label)
        XCTAssertLessThanOrEqual(note.frame.maxY, app.keyboards.firstMatch.frame.minY, "bar note above the keyboard")
        XCTAssertGreaterThan(note.frame.minY, id("entry.hideKeyboard").frame.minY - 1, "in the keyboard bar")
        snap("13-already-saved-keyboard-up")

        // It only informs: Save saves the second one.
        id("entry.save").tap()
        waitGone(id("entry.amount"))
        tab("Transactions").tap()
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "23.47"))
        wait(rows.firstMatch)
        XCTAssertEqual(rows.count, 2)

        // Editing never warns (the saved transaction is in its own history, and so is its twin).
        rows.firstMatch.tap()
        wait(app.buttons["Edit"]).tap()
        wait(id("entry.amount"))
        XCTAssertFalse(id("entry.duplicateWarning").exists)
        id("entry.amount").tap()
        XCTAssertFalse(id("entry.duplicateBarNote").exists)
    }

    /// Accessibility text sizes: the keyboard-bar "Already saved" note gets its own line above the
    /// buttons instead of being cut off next to them.
    func testAlreadySavedNoteAtAccessibilitySizes() {
        launch(receipts: ["receipt-grocery.png", "receipt-grocery.png"], contentSize: "UICTContentSizeCategoryAccessibilityXL")
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        id("entry.save").tap()
        waitGone(id("entry.amount"))
        tab("Add").tap()
        wait(id("entry.scanReceipt")).tap()
        takeFixturePhoto()
        wait(id("entry.receipt"))
        let amount = id("entry.amount")
        amount.tap()
        let note = wait(id("entry.duplicateBarNote"))
        let hide = wait(id("entry.hideKeyboard"))
        XCTAssertLessThanOrEqual(note.frame.maxY, hide.frame.minY + 1, "own line, above the buttons")
        // Above Next too, so VoiceOver reads the note first.
        XCTAssertLessThanOrEqual(note.frame.maxY, wait(id("entry.nextField")).frame.minY + 1, "before Next")
        XCTAssertLessThanOrEqual(note.frame.maxY, app.keyboards.firstMatch.frame.minY, "above the keyboard")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(note.frame), "not cut off at the edges")
        snap("14-already-saved-ax-size")
    }
}
