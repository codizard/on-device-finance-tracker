import XCTest

/// Import I1a "Do no harm" (docs/requirements/IMPORT.md §11, UI): one "Import a file…" entry, the
/// preview, Import, Undo, never twice, transfers, look-alikes, Keep today's balance, errors, AX XL.
/// The picker is replaced by `-UITestImportFile` (fixtures `App/TestFixtures/import-*.csv`, dated
/// 2025, or files written at runtime relative to today) — no test depends on today's date.
final class ImportTests: FinanceUITestCase {
    private func text(beginsWith text: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func openImportExport() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
    }

    private func scrollTo(_ element: XCUIElement) {
        // Fully on screen, clear of the home indicator (a row half under it doesn't open its menu).
        let limit = app.windows.firstMatch.frame.maxY - 120
        for _ in 0..<12 where !(element.exists && element.isHittable && element.frame.maxY < limit) { app.swipeUp() }
    }

    /// Import / Export → "Import a file…" → the transactions preview.
    private func openPreview(title: String) {
        let row = id("importExport.importFile")
        scrollTo(row)
        wait(row).tap()
        wait(app.navigationBars[title], timeout: 10)
    }

    private func importAndWaitGone(_ title: String) {
        let button = id("importPreview.import")
        XCTAssertTrue(button.isEnabled)
        button.tap()
        waitGone(app.navigationBars[title], timeout: 30)
    }

    /// Writes a Monarch-layout file dated relative to today; returns its absolute path.
    private func monarchFile(_ rows: [(daysAgo: Int, merchant: String, account: String, amount: String)]) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = c
        f.timeZone = c.timeZone
        f.dateFormat = "yyyy-MM-dd"
        let lines = rows.map { r in
            "\(f.string(from: c.date(byAdding: .day, value: -r.daysAgo, to: Date())!)),\(r.merchant),,\(r.account),,,\(r.amount),"
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("monarch-recent.csv")
        let text = (["Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags"] + lines).joined(separator: "\n") + "\n"
        XCTAssertNoThrow(try text.write(to: url, atomically: true, encoding: .utf8))
        return url.path
    }

    /// IMP-1: one entry; the format picker and the separate positions / values import rows are gone;
    /// exports, Backup and Restore stay.
    func testOneImportEntry() {
        launch()
        openImportExport()
        XCTAssertTrue(wait(id("importExport.importFile")).exists)
        XCTAssertFalse(app.buttons["File format"].exists)
        XCTAssertFalse(app.buttons["Import CSV…"].exists)
        XCTAssertFalse(app.buttons["Import positions file…"].exists)
        XCTAssertFalse(app.buttons["Import values (CSV)…"].exists)
        XCTAssertTrue(app.buttons["Export transactions (CSV)"].exists)
        scrollTo(app.buttons["Restore from backup…"])
        XCTAssertTrue(app.buttons["Back up everything…"].exists)
        XCTAssertTrue(app.buttons["Restore from backup…"].exists)
        snap("01-import-export")
    }

    /// §11 UI 1 + 2: a Monarch file → the preview's counts → Import → the result line → the same
    /// file again: "Everything … already in the app", Import off → Cancel → Undo → back to before.
    func testMonarchImportThenSameFileThenUndo() {
        launch(importFile: "import-monarch.csv")
        openImportExport()
        openPreview(title: "Import from Monarch")
        XCTAssertEqual(wait(id("importPreview.file")).label, "import-monarch.csv")
        XCTAssertEqual(id("importPreview.count").label, "7 transactions to add, September 2025")
        XCTAssertTrue(id("importPreview.totals").label.contains("1 transfer"), id("importPreview.totals").label)
        XCTAssertTrue(id("importPreview.accounts").label.hasPrefix("2 new accounts"), id("importPreview.accounts").label)
        XCTAssertTrue(id("importPreview.nothingElse").exists)
        XCTAssertTrue(id("importPreview.reviewNote").exists, "best known layout: every row flagged")
        XCTAssertEqual(id("importPreview.import").label, "Import 7")
        snap("02-monarch-preview")
        let adjustments = id("importPreview.balanceAdjustments")
        scrollTo(adjustments)
        XCTAssertTrue(adjustments.label.hasPrefix("1 Monarch balance adjustment"), adjustments.label)
        importAndWaitGone("Import from Monarch")
        XCTAssertEqual(wait(id("importExport.importResult")).label, "Added 7 transactions to 2 accounts (Sep 2025) · 1 account in the file had nothing to add.")
        XCTAssertTrue(id("importExport.undo").exists)
        snap("03-result-line")

        // Same file again: nothing twice.
        openPreview(title: "Import from Monarch")
        XCTAssertEqual(wait(id("importPreview.nothingToImport")).label,
                       "Everything in this file is already in the app. Nothing to import.")
        XCTAssertFalse(id("importPreview.import").isEnabled)
        XCTAssertTrue(id("importPreview.alreadyThere").label.hasPrefix("7 already in the app"), id("importPreview.alreadyThere").label)
        snap("04-same-file-again")
        id("importPreview.cancel").tap()
        waitGone(app.navigationBars["Import from Monarch"])

        // Undo (after a confirmation naming the counts) → back to before.
        wait(id("importExport.undo")).tap()
        wait(app.buttons["Undo import"]).tap()
        XCTAssertEqual(wait(id("importExport.undoResult")).label, "Removed 7 imported transactions.")
        XCTAssertFalse(id("importExport.undo").exists, "offered once")
        XCTAssertFalse(id("importExport.undoLast").exists)
        snap("05-undone")
        app.navigationBars["Import / Export"].buttons.firstMatch.tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Chase Sapphire")).firstMatch.exists,
                       "the created accounts went with the undo")
    }

    /// §11 UI 3: Mint with a card payment and a transfer → counted as transfers, spending excludes
    /// them; the unpaired one is listed; unreadable rows say why.
    func testMintTransfersAndNotAdded() {
        launch(importFile: "import-mint.csv")
        openImportExport()
        openPreview(title: "Import from Mint")
        XCTAssertEqual(wait(id("importPreview.count")).label, "8 transactions to add, September 2025")
        XCTAssertEqual(id("importPreview.totals").label, "Spending $174.12 · income $3,200.00 · 2 transfers")
        let unpaired = id("importPreview.unpaired")
        scrollTo(unpaired)
        XCTAssertEqual(unpaired.label, "1 transfer with no other side in this file")
        XCTAssertEqual(id("importPreview.unreadable").label, "2 rows can't be read")
        snap("06-mint-preview")
        unpaired.tap()
        wait(app.navigationBars["No other side"])
        XCTAssertTrue(app.staticTexts["Venmo"].exists)
        snap("07-unpaired")
        app.navigationBars["No other side"].buttons.firstMatch.tap()
        wait(id("importPreview.unreadable")).tap()
        wait(app.navigationBars["Can't be read"])
        XCTAssertTrue(app.staticTexts["Row 13: the date '9/31/2025' isn't a date."].exists)
        snap("08-unreadable")
        app.navigationBars["Can't be read"].buttons.firstMatch.tap()
        let accounts = id("importPreview.accounts")
        for _ in 0..<12 where !(accounts.exists && accounts.isHittable) { app.swipeDown() }
        accounts.tap()
        wait(app.navigationBars["Accounts"])
        XCTAssertTrue(wait(id("importAccounts.balance.0")).exists, "Balance today (optional) for a new account")
        XCTAssertTrue(app.staticTexts["Balance not set — you can set it later in the account."].exists)
        snap("09-accounts")
    }

    /// §11 UI 4 (with this app's Cash account, I1a has no card presets): a coffee typed by hand → a
    /// file with the bank's text one day earlier → "1 looks like one you entered" → Add anyway adds
    /// exactly that row.
    func testLookAlikeAddAnyway() {
        let path = monarchFile([(1, "BLUE BOTTLE COFFEE #12", "Cash", "-4.50"), (2, "Whole Foods", "Cash", "-23.10")])
        launch(importFile: path)
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("4.50")
        let merchant = id("entry.merchant")
        merchant.tap()
        merchant.typeText("Blue Bottle")
        id("entry.save").tap()
        waitGone(id("entry.amount"))

        openImportExport()
        openPreview(title: "Import from Monarch")
        XCTAssertEqual(wait(id("importPreview.count")).label.hasPrefix("1 transaction to add"), true, id("importPreview.count").label)
        let lookAlikes = id("importPreview.lookAlikes")
        scrollTo(lookAlikes)
        XCTAssertEqual(lookAlikes.label, "1 looks like one you entered")
        snap("10-look-alike-preview")
        lookAlikes.tap()
        wait(app.navigationBars["Look like yours"])
        XCTAssertTrue(text(beginsWith: "You: Blue Bottle · $4.50").exists)
        XCTAssertTrue(text(beginsWith: "File: BLUE BOTTLE COFFEE #12 · $4.50").exists)
        let add = wait(id("importLookAlike.add.0"))
        // The switch sits at the row's trailing edge (a tap on the label doesn't toggle).
        add.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(add.value as? String, "1")
        snap("11-add-anyway")
        app.navigationBars["Look like yours"].buttons.firstMatch.tap()
        let importButton = id("importPreview.import")
        let enabled = NSPredicate(format: "label == %@", "Import 2")
        expectation(for: enabled, evaluatedWith: importButton)
        waitForExpectations(timeout: 5)
        importAndWaitGone("Import from Monarch")
        XCTAssertEqual(wait(id("importExport.importResult")).label.hasPrefix("Added 2 transactions to 1 account"), true)
    }

    /// IMP-15: history before the account's start (the seeded Cash was created at launch) → the
    /// Balances block offers Keep today's balance, on by default.
    func testKeepTodaysBalanceIsShownAndOn() {
        launch(importFile: "import-monarch-cash.csv")
        openImportExport()
        openPreview(title: "Import from Monarch")
        let toggle = id("importPreview.keepBalance.0")
        scrollTo(toggle)
        XCTAssertEqual(toggle.value as? String, "1", "on by default")
        XCTAssertTrue(app.staticTexts["$0.00 → stays $0.00"].exists)
        snap("12-keep-todays-balance")
        // The switch itself sits at the row's trailing edge (a tap on the label doesn't toggle).
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(wait(app.staticTexts["$0.00 → -$27.60"]).exists, "off: today's balance changes")
        snap("13-keep-off")
    }

    /// IMP-4 / §6.3: a file the app doesn't recognise asks which app it's from and shows its first line.
    func testUnknownLayoutAsks() {
        launch(importFile: "positions-bad.csv")
        openImportExport()
        wait(id("importExport.importFile")).tap()
        XCTAssertTrue(wait(app.staticTexts["Which app or bank is this file from?"]).exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "doesn't know this file's layout")).firstMatch.exists)
        XCTAssertTrue(app.buttons["Monarch (best known layout)"].exists)
        snap("14-unknown-layout")
        app.buttons["Cancel"].tap()
    }

    /// IMP-6: a large file (5,000 rows) shows "Reading 5,001 rows…" with Cancel while it is read,
    /// then the preview; Import adds them all.
    func testLargeFileShowsProgressLine() {
        var rows: [(daysAgo: Int, merchant: String, account: String, amount: String)] = []
        for i in 0..<5000 { rows.append((10 + i % 700, "Shop \(i)", i % 2 == 0 ? "Card" : "Checking", "-\(1 + i % 90).25")) }
        let path = monarchFile(rows)
        launch(importFile: path, slowImport: true)
        openImportExport()
        wait(id("importExport.importFile")).tap()
        XCTAssertTrue(wait(app.staticTexts["Reading 5,001 rows…"], timeout: 5).exists)
        XCTAssertTrue(id("importFlow.cancelReading").exists)
        snap("18-reading-progress")
        wait(app.navigationBars["Import from Monarch"], timeout: 30)
        XCTAssertEqual(id("importPreview.import").label, "Import 5,000")
        importAndWaitGone("Import from Monarch")
        XCTAssertTrue(wait(id("importExport.importResult"), timeout: 30).label.hasPrefix("Added 5,000 transactions to 2 accounts"))
    }

    private func menuChoice(_ menu: XCUIElement, _ option: String) {
        scrollTo(menu)
        menu.tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", option)).firstMatch).tap()
        sleep(1)
    }

    /// IMP-7, -8, -10, -22 in the UI (household with partner "Priya"): a file account into an existing
    /// account, one skipped, the new card's owner set to Priya, "What you owe today" typed → the
    /// starting balance shown; the card payment's other side chosen → a transfer.
    func testAccountChoicesOwnerBalanceAndOtherSide() {
        launch(importFile: "import-mint.csv")
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        let partner = wait(app.textFields["settings.partnerName"])
        scrollListTo(partner)
        partner.tap()
        partner.typeText("Priya")
        app.navigationBars.buttons["More"].tap()
        wait(app.buttons["Import / Export"]).tap()
        openPreview(title: "Import from Mint")
        wait(id("importPreview.accounts")).tap()
        wait(app.navigationBars["Accounts"])
        menuChoice(id("importAccounts.target.2"), "Cash")                 // Ally Savings → the existing Cash
        menuChoice(id("importAccounts.target.1"), "Skip this account")    // Chase College Checking
        menuChoice(id("importAccounts.owner.0"), "Priya")                 // the new Chase Sapphire
        snap("19-accounts-retarget-skip-owner")
        app.navigationBars["Accounts"].buttons.firstMatch.tap()

        let unpaired = id("importPreview.unpaired")
        scrollTo(unpaired)
        unpaired.tap()
        wait(app.navigationBars["No other side"])
        XCTAssertTrue(app.staticTexts["Payment Thank You"].exists, "the card payment lost its checking side")
        menuChoice(wait(id("importUnpaired.account.0")), "Cash")
        snap("20-other-side-chosen")
        app.navigationBars["No other side"].buttons.firstMatch.tap()

        let accounts = id("importPreview.accounts")
        for _ in 0..<12 where !(accounts.exists && accounts.isHittable) { app.swipeDown() }
        accounts.tap()
        wait(app.navigationBars["Accounts"])
        let owe = wait(id("importAccounts.balance.0"))
        // The field sits right of its label in the row: tap its trailing part.
        owe.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        owe.typeText("300")
        let note = id("importAccounts.balanceNote.0")
        let expected = NSPredicate(format: "label BEGINSWITH %@", "Starting balance -$625.88")
        expectation(for: expected, evaluatedWith: note)
        waitForExpectations(timeout: 5)
        snap("21-balance-today")
        // A2 follow-up: ± makes it a credit (owing −300 = +$300.00 today), and back.
        let sign = id("importAccounts.sign.0")
        sign.tap()
        expectation(for: NSPredicate(format: "label BEGINSWITH %@", "Starting balance -$25.88"), evaluatedWith: note)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(owe.value as? String, "-300")
        snap("21b-balance-today-credit")
        sign.tap()
        expectation(for: expected, evaluatedWith: note)
        waitForExpectations(timeout: 5)
        app.navigationBars["Accounts"].buttons.firstMatch.tap()
        XCTAssertTrue(wait(id("importPreview.totals")).label.hasSuffix("1 transfer"), id("importPreview.totals").label)
        importAndWaitGone("Import from Mint")
        XCTAssertTrue(wait(id("importExport.importResult")).label.hasPrefix("Added 6 transactions to 2 accounts"),
                      id("importExport.importResult").label)
        snap("22-result")
    }

    /// IMP-41: at Accessibility XL the preview wraps and Import stays reachable in the bar.
    func testPreviewAtAccessibilityXL() {
        launch(contentSize: "UICTContentSizeCategoryAccessibilityXL", importFile: "import-mint.csv")
        openImportExport()
        openPreview(title: "Import from Mint")
        XCTAssertTrue(id("importPreview.import").isHittable, "Import is in the bar")
        XCTAssertEqual(id("importPreview.count").label, "8 transactions to add, September 2025")
        snap("15-preview-ax-xl")
        app.swipeUp()
        snap("16-preview-ax-xl-scrolled")
        importAndWaitGone("Import from Mint")
        let result = wait(id("importExport.importResult"))
        scrollTo(result)
        snap("17-result-ax-xl")
    }
}
