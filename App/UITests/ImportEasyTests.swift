import XCTest

/// Import I1b "Make it easy" (docs/requirements/IMPORT.md §11 UI): "Open in…" from another app
/// (`-UITestOpenURL`: the file is copied into Documents/Inbox and handed over as iOS does), the file
/// waiting behind an open entry form, first launch → Bring my data, onboarding's three choices,
/// several files at once, Monarch balances for every account, the category list, the format list
/// with "how to get this file" hints — with screenshots, also at Accessibility XL. Fixtures are dated
/// 2025: no test depends on today's date.
final class ImportEasyTests: FinanceUITestCase {
    private let axXL = "UICTContentSizeCategoryAccessibilityXL"

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    private func openImportExport() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
    }

    private func importFromImportExport(title: String) {
        openImportExport()
        let row = id("importExport.importFile")
        scrollTo(row)
        wait(row).tap()
        wait(app.navigationBars[title], timeout: 15)
    }

    private func tapImport(_ title: String) {
        let button = id("importPreview.import")
        XCTAssertTrue(button.isEnabled)
        button.tap()
        waitGone(app.navigationBars[title], timeout: 30)
    }

    /// Get Started → Currency → "How do you want to start?".
    private func onboardingToTheChoice() {
        wait(app.buttons["Get Started"]).tap()
        wait(app.navigationBars["Currency"])
        let next = app.buttons["Continue"]
        for _ in 0..<30 where !next.isHittable { app.swipeUp(velocity: .fast) }
        next.tap()
        wait(app.staticTexts["How do you want to start?"])
    }

    // MARK: IMP-2 Open in

    /// A Monarch file opened in My Private Tally from another app while the Dashboard shows: the
    /// preview opens over it; Import; the result line with Undo shows where the user was; Undo works.
    func testOpenInFromTheDashboard() {
        launch(openURL: ["import-monarch.csv"])
        wait(app.navigationBars["Import from Monarch"], timeout: 15)
        XCTAssertEqual(id("importPreview.file").label.hasPrefix("import-monarch"), true, id("importPreview.file").label)
        XCTAssertEqual(id("importPreview.count").label, "7 transactions to add, September 2025")
        snap("01-open-in-preview")
        tapImport("Import from Monarch")
        let result = wait(id("openIn.result"), timeout: 10)
        XCTAssertTrue(result.label.hasPrefix("Added 7 transactions to 2 accounts (Sep 2025)"), result.label)
        XCTAssertTrue(tab("Dashboard").isSelected, "the result shows where the user was")
        snap("02-open-in-result-on-dashboard")
        wait(id("openIn.undo")).tap()
        wait(id("openIn.confirmUndo")).tap()
        XCTAssertEqual(wait(id("openIn.result")).label, "Removed 7 imported transactions.")
        XCTAssertFalse(id("openIn.undo").exists, "offered once")
        id("openIn.done").tap()
        waitGone(id("openIn.result"))
    }

    /// A file arrives while the entry form is open with typed text: nothing typed is discarded, a
    /// banner says the file waits — hidden while the keyboard is up (it would cover the field being
    /// typed, even the lowest one), shown when it goes away; once the form is saved, the preview opens.
    func testOpenInWaitsBehindTheEntryFormAndKeepsTypedText() {
        launch(openURLOnReturn: ["import-monarch.csv"])
        tab("Add").tap()
        let amount = wait(id("entry.amount"))
        amount.tap()
        amount.typeText("12.34")
        let merchant = id("entry.merchant")
        merchant.tap()
        merchant.typeText("Corner Shop")
        // The file arrives as a real "Open in…" does: the app comes back to the front with it.
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        if id("entry.hideKeyboard").waitForExistence(timeout: 5) { id("entry.hideKeyboard").tap() }
        let banner = wait(id("openIn.banner"), timeout: 15)
        XCTAssertEqual(banner.label, "A file is ready to import — finish or cancel this first.")
        XCTAssertFalse(app.navigationBars["Import from Monarch"].exists, "the form is never closed for the file")
        snap("03-file-waits-behind-entry-form")
        // Typing in the lowest field: the field stays visible, the banner is away.
        let tags = app.textFields["Tags (comma separated)"]
        for _ in 0..<6 where !tags.isHittable { app.swipeUp(velocity: .slow) }
        tags.tap()
        tags.typeText("weekly")
        waitGone(id("openIn.banner"))
        XCTAssertTrue(tags.isHittable, "the field being typed stays visible")
        snap("03b-typing-lowest-field-no-banner")
        id("entry.hideKeyboard").tap()
        wait(id("openIn.banner"), timeout: 5)
        XCTAssertEqual(value(of: id("entry.merchant")), "Corner Shop", "typed text kept")
        showTopOfEntryForm()
        XCTAssertEqual(value(of: wait(id("entry.amount"))), "$12.34", "typed text kept")
        XCTAssertTrue(id("openIn.banner").exists, "still waiting")
        wait(id("entry.save")).tap()
        waitGone(id("entry.amount"))
        wait(app.navigationBars["Import from Monarch"], timeout: 15)
        XCTAssertFalse(id("openIn.banner").exists)
        snap("04-after-save-the-import-opens")
        id("importPreview.cancel").tap()
        waitGone(app.navigationBars["Import from Monarch"])
        tab("Transactions").tap()
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Corner Shop")).firstMatch)
    }

    /// A file opened in the app before onboarding finished: onboarding goes straight to Bring my data
    /// with it; after the import, Continue finishes onboarding — the Dashboard has the data, no sample.
    func testOpenInOnFirstLaunchGoesToBringMyData() {
        launch(onboarding: true, openURL: ["import-monarch.csv"])
        wait(app.navigationBars["Import from Monarch"], timeout: 20)
        snap("05-first-launch-open-in-preview")
        tapImport("Import from Monarch")
        let result = wait(id("onboarding.importResult"), timeout: 10)
        XCTAssertTrue(result.label.hasPrefix("Added 7 transactions"), result.label)
        snap("06-first-launch-result")
        id("onboarding.finishImport").tap()
        waitGone(id("onboarding.finishImport"), timeout: 10)
        tab("More").tap()
        wait(app.buttons["Accounts"]).tap()
        wait(app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "Chase Checking")).firstMatch)
        snap("06b-accounts-after-first-launch-import")
        // Only Cash (seeded) and the two imported accounts: net worth = the imported rows, no sample data.
        XCTAssertTrue(app.staticTexts["$1,313.33"].exists, "net worth of the imported rows only")
        XCTAssertFalse(app.staticTexts["Savings"].exists, "no sample accounts")
    }

    // MARK: IMP-32 Onboarding

    /// "How do you want to start?" → Bring my data (the sources with how to get each file) → the file
    /// picker → preview → Import → "Your data is in" → Continue → the app, with the data.
    func testOnboardingBringMyData() {
        launch(onboarding: true, importFile: "import-monarch.csv")
        onboardingToTheChoice()
        XCTAssertTrue(id("onboarding.bringData").exists)
        XCTAssertTrue(id("onboarding.startEmpty").exists)
        XCTAssertTrue(id("onboarding.sampleData").exists)
        snap("07-onboarding-three-choices")
        id("onboarding.bringData").tap()
        wait(id("onboarding.chooseFile"))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Monarch: Settings → Data → Download Transactions"))
            .firstMatch.exists)
        snap("08-bring-my-data")
        id("onboarding.chooseFile").tap()
        wait(app.navigationBars["Import from Monarch"], timeout: 15)
        tapImport("Import from Monarch")
        wait(id("onboarding.importResult"), timeout: 10)
        id("onboarding.finishImport").tap()
        waitGone(id("onboarding.finishImport"), timeout: 10)
        tab("Transactions").tap()
        wait(app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Whole Foods")).firstMatch)
    }

    /// Cancel in the preview goes back to the choice; "I'll do it later" goes to the Start empty path
    /// (the first-account step, unchanged).
    func testOnboardingCancelAndLater() {
        launch(onboarding: true, importFile: "import-monarch.csv")
        onboardingToTheChoice()
        id("onboarding.bringData").tap()
        wait(id("onboarding.chooseFile")).tap()
        wait(app.navigationBars["Import from Monarch"], timeout: 15)
        id("importPreview.cancel").tap()
        wait(app.staticTexts["How do you want to start?"], timeout: 10)
        id("onboarding.bringData").tap()
        // I3: the "How to get the file" list is longer (bank and app presets): scroll to the button.
        let later = wait(id("onboarding.later"))
        scrollTo(later)
        later.tap()
        wait(app.navigationBars["Account"])
        XCTAssertTrue(app.buttons["Skip, I'll add later"].exists)
        app.buttons["Skip, I'll add later"].tap()
        waitGone(app.buttons["Skip, I'll add later"], timeout: 10)
        XCTAssertTrue(tab("Dashboard").exists)
    }

    /// Bring my data at Accessibility XL: everything wraps, the button stays reachable.
    func testBringMyDataAtAccessibilitySize() {
        launch(onboarding: true, contentSize: axXL)
        wait(app.buttons["Get Started"])
        let start = app.buttons["Get Started"]
        for _ in 0..<10 where !start.isHittable { app.swipeUp() }
        start.tap()
        wait(app.navigationBars["Currency"])
        let next = app.buttons["Continue"]
        for _ in 0..<40 where !next.isHittable { app.swipeUp(velocity: .fast) }
        next.tap()
        let bring = wait(id("onboarding.bringData"))
        snap("09-choices-AX-XL")
        bring.tap()
        wait(id("onboarding.chooseFile"))
        snap("10-bring-my-data-AX-XL")
        let later = id("onboarding.later")
        // At AX-XL every format, bank and budget hint wraps: the page is many screens long.
        for _ in 0..<40 where !(later.exists && later.isHittable) { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(later.isHittable)
        snap("11-bring-my-data-AX-XL-bottom")
    }

    // MARK: IMP-45 Several files, IMP-38 balances

    /// Two overlapping Monarch downloads picked together: one preview names both files, the overlap
    /// is counted (not added), one Import, one result line.
    func testSeveralFilesAtOnce() {
        launch(importFile: "import-monarch.csv+import-monarch-part2.csv")
        importFromImportExport(title: "Import from Monarch")
        XCTAssertEqual(id("importPreview.file").label, "import-monarch.csv")
        XCTAssertEqual(id("importPreview.file.1").label, "import-monarch-part2.csv")
        XCTAssertEqual(id("importPreview.count").label, "9 transactions to add, September 2025")
        XCTAssertEqual(id("importPreview.import").label, "Import 9")
        snap("12-two-files-preview")
        let overlap = id("importPreview.inOtherFile")
        scrollTo(overlap)
        XCTAssertEqual(overlap.label, "3 rows are also in another of these files")
        snap("13-two-files-overlap")
        tapImport("Import from Monarch")
        XCTAssertTrue(wait(id("importExport.importResult")).label.hasPrefix("Added 9 transactions to 2 accounts"),
                      id("importExport.importResult").label)
        XCTAssertTrue(id("importExport.undo").exists)
    }

    /// A Monarch balances file picked with the transactions: the new checking account's starting
    /// balance comes from the file (no field to type); the brokerage row is counted as not used.
    func testMonarchBalancesSetStartingBalances() {
        launch(importFile: "import-monarch.csv+import-monarch-balances.csv")
        importFromImportExport(title: "Import from Monarch")
        XCTAssertTrue(id("importPreview.balancesFile").exists)
        let unused = id("importPreview.unusedBalances")
        scrollTo(unused)
        XCTAssertEqual(unused.label, "1 balance row not used: 1 for an account that isn't in the transactions file (it looks like "
                       + "an investment account: import the balances file on its own to add investment values)")
        snap("14-balances-file-preview")
        let accounts = id("importPreview.accounts")
        for _ in 0..<12 where !(accounts.exists && accounts.isHittable) { app.swipeDown() }
        accounts.tap()
        wait(app.navigationBars["Accounts"])
        let note = id("importAccounts.balanceNote.1")
        scrollTo(note)
        XCTAssertEqual(note.label, "Starting balance $1,000.00 (from the balances file: $1,000.00 on Sep 1, 2025)")
        // The balances file gives it: no "Balance today" field to type (a typed one would be ignored).
        XCTAssertFalse(id("importAccounts.balance.1").exists)
        XCTAssertFalse(id("importAccounts.balance.0").exists, "the card's balance comes from the file too")
        XCTAssertTrue(id("importAccounts.balance.2").exists, "Ally Savings isn't in the balances file: the field stays")
        snap("15-starting-balance-from-the-file")
    }

    // MARK: IMP-18 / IMP-19 Categories

    /// Mint's categories with the seeded ones: obvious pairs are suggested (in words, not only ✨);
    /// changing one row's target moves its rows; at Accessibility XL everything wraps.
    func testCategoryListSuggestsAndChanges() {
        launch(contentSize: axXL, importFile: "import-mint.csv")
        importFromImportExport(title: "Import from Mint")
        let line = id("importPreview.categories")
        scrollTo(line)
        XCTAssertTrue(line.label.contains("suggested"), line.label)
        snap("16-categories-line-AX-XL")
        line.tap()
        wait(app.navigationBars["Categories"])
        let gas = id("importCategories.target.2")
        XCTAssertTrue(wait(id("importCategories.suggested.2")).exists, "Gas & Fuel → Transportation > Gas is a suggestion")
        snap("17-categories-list-AX-XL")
        // Short drags: a full swipe overshoots the tall AX XL rows (a lazy list then drops the row).
        let list = app.collectionViews.firstMatch
        let window = app.windows.firstMatch.frame
        func onScreen() -> Bool { gas.exists && gas.frame.minY > 150 && gas.frame.maxY < window.maxY - 60 }
        for _ in 0..<12 where !onScreen() {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
        }
        gas.tap()
        let leave = app.buttons["Leave uncategorised"]
        // The menu opens at the chosen item; Leave uncategorised is at its top.
        for _ in 0..<6 where !(leave.exists && leave.isHittable) { app.swipeDown(velocity: .slow) }
        wait(leave).tap()
        waitGone(id("importCategories.suggested.2"), timeout: 10)
        XCTAssertEqual(gas.label, "Goes into, Leave uncategorised", "the whole choice is readable")
        snap("18-category-changed-AX-XL")
    }

    // MARK: IMP-39 How to get the file

    /// The format list ("Which app or bank is this file from?") shows one line per format on how to
    /// get the file; it wraps at Accessibility XL.
    func testFormatListShowsHowToGetEachFile() {
        launch(contentSize: axXL, importFile: "positions-bad.csv")
        openImportExport()
        let row = id("importExport.importFile")
        scrollTo(row)
        row.tap()
        wait(id("importFormats.message"), timeout: 10)
        let monarch = app.buttons["Monarch (best known layout)"]
        XCTAssertTrue(monarch.exists)
        snap("19-format-list-AX-XL")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Monarch: Settings → Data")).firstMatch.exists)
        app.buttons["Cancel"].tap()
        waitGone(id("importFormats.message"))
    }
}
