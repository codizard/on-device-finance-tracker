import XCTest

/// Shared helpers for the UI tests. Every test launches a fresh app on an in-memory store
/// (`LaunchOptions`, DEBUG only), so tests never depend on each other or on the simulator's data.
///
/// Screenshots: `snap("name")` attaches a screenshot kept even when the test passes.
/// `scripts/ui-test.sh` exports them to `.build/ui-snaps/<run>/` for review by humans and agents.
class FinanceUITestCase: XCTestCase {
    var app: XCUIApplication!
    /// Whether the last `launch` kept animations on (`snap` waits longer for transitions then).
    private(set) var animationsOn = false

    /// `UITEST_ANIMATIONS=1` in the runner's environment: every launch keeps animations on.
    static let animationsByDefault = ProcessInfo.processInfo.environment["UITEST_ANIMATIONS"] == "1"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Launches with a clean in-memory store.
    /// - onboarding: show first-run onboarding (default: skipped)
    /// - sampleData: load the deterministic sample set
    /// - receipt: fixture file name in `App/TestFixtures` returned by "Take Photo"
    /// - receipts: several fixtures, returned in turn (first scan, then Replace, …)
    @discardableResult
    /// - importFile: fixture file name in `App/TestFixtures` the positions / values import "picks"
    ///   (`-UITestImportFile`), or an absolute path (a file the test wrote at runtime)
    /// - newerStore: show the GR-13 refusal screen (`-UITestNewerStore`)
    /// - reviewItem: with sample data, one transaction waits for review (`-UITestReviewItem`)
    /// - importFiles: picks in turn; `a+b` = files picked together (IMP-45)
    /// - openURL: files that arrive through "Open in…" after launch (`-UITestOpenURL`, IMP-2)
    /// - openURLOnReturn: files that arrive each time the app comes back from the background
    /// - balanceScreenshots: fixture images (App/TestFixtures `balance-*.png`) "Read from a screenshot"
    ///   takes in turn instead of a Photos pick (A4)
    /// - animations: run the app WITH animations. Default off (`-UITestNoAnimations`): faster and
    ///   steadier under host load. `UI_ANIMATIONS=1 scripts/ui-test.sh …` turns them on for a whole run
    ///   (xcodebuild hands `TEST_RUNNER_UITEST_ANIMATIONS` to this process as `UITEST_ANIMATIONS`).
    func launch(onboarding: Bool = false, sampleData: Bool = false, receipt: String? = nil,
                receipts: [String] = [], contentSize: String? = nil, keepPreferences: Bool = false,
                importFile: String? = nil, importFiles: [String] = [], newerStore: Bool = false,
                reviewItem: Bool = false, slowImport: Bool = false, openURL: [String] = [],
                openURLOnReturn: [String] = [], autoBackupFolder: String? = nil, autoBackupOutcome: String? = nil,
                balanceScreenshots: [String] = [], autoBackupFailBeforeChange: Bool = false,
                bankAlertText: String? = nil,
                restoreFolder: String? = nil,
                animations: Bool = FinanceUITestCase.animationsByDefault) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestInMemory"]
        animationsOn = animations
        if !animations { app.launchArguments.append("-UITestNoAnimations") }
        // GR-13 refusal screen: the real check on a throwaway "generation 99" (never the real marker).
        if newerStore { app.launchArguments.append("-UITestNewerStore") }
        if keepPreferences { app.launchArguments.append("-UITestKeepPreferences") }
        // "Import a file…" waits 3 s before planning, so the progress line is always seen.
        if slowImport { app.launchArguments.append("-UITestSlowImport") }
        // e.g. "UICTContentSizeCategoryAccessibilityXL" (Dynamic Type for this launch only).
        if let contentSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize] }
        app.launchArguments += ["-hasCompletedOnboarding", onboarding ? "NO" : "YES"]
        if sampleData { app.launchArguments.append("-UITestSampleData") }
        // One sample transaction "to review" (the Dashboard's review card).
        if reviewItem { app.launchArguments.append("-UITestReviewItem") }
        let fixtures = (receipt.map { [$0] } ?? []) + receipts
        if !fixtures.isEmpty {
            app.launchArguments += ["-UITestReceiptImage", fixtures.map(fixturePath).joined(separator: ",")]
        }
        func path(_ name: String) -> String { name.hasPrefix("/") ? name : fixturePath(name) }
        func paths(_ pick: String) -> String { pick.split(separator: "+").map { path(String($0)) }.joined(separator: "+") }
        let positions = (importFile.map { [$0] } ?? []) + importFiles
        if !positions.isEmpty {
            app.launchArguments += ["-UITestImportFile", positions.map(paths).joined(separator: ",")]
        }
        // A4: "Read from a screenshot" takes these fixture images in turn (`-UITestBalanceScreenshot`).
        if !balanceScreenshots.isEmpty {
            app.launchArguments += ["-UITestBalanceScreenshot", balanceScreenshots.map(path).joined(separator: ",")]
        }
        if !openURL.isEmpty { app.launchArguments += ["-UITestOpenURL", openURL.map(path).joined(separator: "+")] }
        if !openURLOnReturn.isEmpty {
            app.launchArguments += ["-UITestOpenURLOnReturn", openURLOnReturn.map(path).joined(separator: "+")]
        }
        // Automatic backup (AB1): "Choose Folder…" picks this folder; an outcome shows a fixed state.
        if let autoBackupFolder { app.launchArguments += ["-UITestAutoBackupFolder", autoBackupFolder] }
        if let autoBackupOutcome { app.launchArguments += ["-UITestAutoBackupOutcome", autoBackupOutcome] }
        // AB2: the before-restore / before-erase backup fails ("Restore anyway?" / "Erase anyway?").
        if autoBackupFailBeforeChange { app.launchArguments.append("-UITestAutoBackupFailBeforeChange") }
        // ALERT1: "Paste a Bank Alert" starts with this text, as if pasted (`-UITestBankAlertText`).
        if let bankAlertText { app.launchArguments += ["-UITestBankAlertText", bankAlertText] }
        // Import / Export's "Restore from backup…" picks this folder (`-UITestRestoreFolder`).
        if let restoreFolder { app.launchArguments += ["-UITestRestoreFolder", restoreFolder] }
        app.launch()
        self.app = app
        return app
    }

    func fixturePath(_ name: String) -> String {
        let bundle = Bundle(for: FinanceUITestCase.self)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        guard let path = bundle.path(forResource: base, ofType: ext.isEmpty ? "png" : ext) else {
            // Seen once intermittently (the file was in the bundle afterwards): record what the
            // runner saw, to diagnose a next occurrence.
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: bundle.bundlePath))?.sorted() ?? []
            XCTFail("Missing fixture \(name) in \(bundle.bundlePath): \(contents.filter { $0.hasSuffix(".png") || $0.hasSuffix(".csv") })")
            return ""
        }
        return path
    }

    /// Attaches a full-screen screenshot named `name` (kept on success).
    func snap(_ name: String) {
        // Let transitions finish: a screenshot right after a tap shows the previous screen. A fixed
        // pause on purpose: snaps are review aids, assertions use wait()/waitGone() instead. Without
        // animations a transition is over at once; the short pause is for the next frame and layout.
        Thread.sleep(forTimeInterval: animationsOn ? 0.8 : 0.3)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Taps `button` until `screen` is gone (up to 3 taps, each followed by a 3 s wait). For a screen
    /// that has just appeared: without animations a tap can come before it takes touches and is lost.
    /// Only taps again while that screen (and so its button) is still there.
    func tapUntilGone(_ button: XCUIElement, _ screen: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 where screen.exists {
            if button.exists { button.tap() }
            if checkFirstThenWait(NSPredicate(format: "exists == false"), screen, timeout: 3) { return }
        }
        waitGone(screen, file: file, line: line)
    }

    /// Waits until an element is gone (e.g. a dismissed sheet's field).
    func waitGone(_ element: XCUIElement, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        if !checkFirstThenWait(NSPredicate(format: "exists == false"), element, timeout: timeout) {
            snap("FAILED-still-there")
            XCTFail("Still showing \(element)", file: file, line: line)
        }
    }

    /// Scans with the next fixture: from the form's scan row (or Replace) through "Take Photo".
    func takeFixturePhoto(file: StaticString = #filePath, line: UInt = #line) {
        wait(app.buttons["Take Photo"], file: file, line: line).tap()
        waitGone(app.buttons["Take Photo"], timeout: 15, file: file, line: line)
    }

    /// Hides the keyboard and scrolls the entry form back to the top WITHOUT a whole-screen swipe
    /// (a swipe-down on a sheet whose content fits can dismiss the sheet instead of scrolling).
    func showTopOfEntryForm(file: StaticString = #filePath, line: UInt = #line) {
        if id("entry.hideKeyboard").exists {
            id("entry.hideKeyboard").tap()
            waitGone(app.keyboards.firstMatch, file: file, line: line)
        }
        let form = app.collectionViews.firstMatch
        var tries = 0
        while !app.buttons["Income"].isHittable, tries < 3 {
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
            tries += 1
        }
        XCTAssertTrue(id("entry.amount").exists, "entry form was dismissed", file: file, line: line)
    }

    /// Brings a text field clear of the keyboard and taps it until it has keyboard focus (then
    /// `typeText` goes to it). A sheet that focuses its first field on appear (Update Values) raises
    /// the keyboard a moment after it shows; without animations a test's scroll and tap can come
    /// before that and end under the keyboard, or lose the focus to the first field.
    @discardableResult
    func focus(_ field: XCUIElement, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        for _ in 0..<3 {
            // Clear of the keyboard first: the sheet's own focus raises it, and a tap on a field
            // under the keyboard lands on a key.
            scrollListTo(field)
            field.tap()
            if checkFirstThenWait(focused, field, timeout: 2) { return field }
        }
        snap("FAILED-focus")
        XCTFail("No keyboard focus on \(field)", file: file, line: line)
        return field
    }

    /// XCTest's own wait. Note (measured 2026-11-02, fastgate): `waitForExistence` and
    /// `XCTNSPredicateExpectation` check first after a full second even when the element is already
    /// there (964 waits ≈ 16 min of a 55 min UI run). Checking first saved ~13 min per run but many
    /// tests rely on that second (a label read right after `wait` before it updates, a tap on a sheet
    /// that doesn't take touches yet), and the faster query rate got the app quarantined for XCTest's
    /// logging volume 3–4 times per run: 5–12 failures per full run. So waits stay XCTest's. Never
    /// poll faster than XCTest does (SESSION_HANDOFF §5).
    func checkFirstThenWait(_ predicate: NSPredicate, _ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Waits for an element and fails with a readable message if it never appears.
    @discardableResult
    func wait(_ element: XCUIElement, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !element.waitForExistence(timeout: timeout) {
            snap("FAILED-waiting")
            XCTFail("Timed out waiting for \(element)", file: file, line: line)
        }
        return element
    }

    /// Waits until an element's label equals `text`, then asserts it. For an element that ALREADY
    /// exists and changes in place after a tap or typing: `wait()` returns at once there, and without
    /// animations the label was read before the app updated it (RecurringTests, merge gate A3).
    @discardableResult
    func waitLabel(_ element: XCUIElement, equals text: String, timeout: TimeInterval = 5,
                   file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        waitFor(element, NSPredicate(format: "label == %@", text), timeout: timeout)
        XCTAssertEqual(element.label, text, file: file, line: line)
        return element
    }

    /// The same, for a label that must contain `text`.
    @discardableResult
    func waitLabel(_ element: XCUIElement, contains text: String, timeout: TimeInterval = 5,
                   file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        waitFor(element, NSPredicate(format: "label CONTAINS %@", text), timeout: timeout)
        XCTAssertTrue(element.label.contains(text), element.label, file: file, line: line)
        return element
    }

    /// The same, for a text field's value.
    func waitValue(_ element: XCUIElement, equals text: String, timeout: TimeInterval = 5,
                   file: StaticString = #filePath, line: UInt = #line) {
        waitFor(element, NSPredicate(format: "value == %@", text), timeout: timeout)
        XCTAssertEqual(value(of: element), text, file: file, line: line)
    }

    /// Types into a field and makes sure it all arrived: waits for the keyboard focus first, then for
    /// the field to hold the text; if keystrokes were lost (seen at high host load: "98400" arrived as
    /// "984"), clears the field and types once more. `expected`: the field's value when it differs from
    /// the keys (a formatted amount, e.g. "$98,400.00").
    func typeVerified(_ text: String, into field: XCUIElement, expected: String? = nil,
                      file: StaticString = #filePath, line: UInt = #line) {
        let want = expected ?? text
        for attempt in 0..<2 {
            if attempt > 0 {
                let current = value(of: field)
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
            }
            if !((field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false) { field.tap() }
            waitFor(field, NSPredicate(format: "hasKeyboardFocus == true"), timeout: 5)
            field.typeText(text)
            waitFor(field, NSPredicate(format: "value == %@", want), timeout: 3)
            if value(of: field) == want { return }
        }
        XCTAssertEqual(value(of: field), want, "typed text did not arrive", file: file, line: line)
    }

    private func waitFor(_ element: XCUIElement, _ predicate: NSPredicate, timeout: TimeInterval) {
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout)
    }

    func tab(_ label: String) -> XCUIElement { app.tabBars.buttons[label] }

    // MARK: Scoped queries for long tests (SESSION_HANDOFF §5: XCTest's "high logging volume" quarantine)

    /// The topmost list: a presented sheet's Form while one is up, else the screen's List (SwiftUI
    /// List and Form are collection views). Measured on iOS 18.2: XCUITest lists the presented
    /// sheet's collection view FIRST, and `app.sheets` never matches a SwiftUI sheet. Long tests
    /// scope their label queries to it instead of the whole app: a whole-app `containing` query
    /// snapshots every element of every window, which flooded the log and got the app quarantined.
    var topList: XCUIElement { app.collectionViews.firstMatch }

    /// A row / button of the top list whose label begins with `text`.
    func listButton(beginsWith text: String) -> XCUIElement {
        topList.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    /// One short drag up on the top list (no momentum), instead of `app.swipeUp()` on the whole app.
    func dragListUp() {
        let list = topList
        // In the upper half: with the keyboard up, the lower part of the list is under the keyboard.
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)))
    }

    /// One short drag down on the top list (back towards its top), instead of `app.swipeDown()`.
    func dragListDown() {
        let list = topList
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
            .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    }

    /// Short drags on the top list until `element` exists, is hittable and is clear of the tab bar
    /// (a lazy list creates rows on screen only).
    func scrollListTo(_ element: XCUIElement, tries: Int = 20) {
        let tabBar = app.tabBars.firstMatch
        let keyboard = app.keyboards.firstMatch
        for _ in 0..<tries {
            // Clear of the tab bar AND of the keyboard: a field under the keyboard counts as hittable,
            // but a tap there lands on a key.
            if element.exists && element.isHittable && (!tabBar.exists || element.frame.maxY < tabBar.frame.minY)
                && (!keyboard.exists || element.frame.maxY < keyboard.frame.minY - 44) { return }
            dragListUp()
        }
    }

    /// Element type of each identifier (measured, not guessed). A typed query matters: an `.any`
    /// query walks every element of every type, and repeated per assertion it made XCTest log so much
    /// inside the app that libtrace quarantined it and XCTest's fault hook crashed ("lost connection").
    /// Add new identifiers here; unknown ones fall back to `.any`.
    static let elementTypes: [String: XCUIElement.ElementType] = [
        "categoryPicker.showOther": .button,
        // Toolbar buttons: SwiftUI reports a toolbar item as an Other wrapping the Button, both with the id.
        "budgetImport.import": .button,
        "budgetSuggest.save": .button,
        "move.done": .button,
        "dashboard.scanReceipt": .button,
        "dashboard.addTransaction": .button,
        "dashboard.markPaid": .button,
        "dashboard.markPaidDuplicate": .staticText,
        "recurring.markPaidDuplicate": .staticText,
        "entry.amount": .textField,
        "entry.merchant": .textField,
        "entry.category": .button,
        "entry.hideKeyboard": .button,
        "entry.nextField": .button,
        "entry.save": .other,
        "entry.scanReceipt": .button,
        "entry.suggestedCategory": .other,
        "entry.duplicateWarning": .staticText,
        "entry.duplicateBarNote": .staticText,
        "entry.receipt": .staticText,
        "entry.receiptOptions": .button,
        "entry.useReceiptValues": .button,
        "form.hideKeyboard": .button,
        "household.filter": .button,
        "household.wideNote": .staticText,
        "recurring.category": .button,
        "settings.appearance": .button,
        // Automatic backup (AB1).
        "autoBackup.toggle": .switch,
        "autoBackup.chooseFolder": .button,
        "autoBackup.chooseCancel": .button,
        "autoBackup.changeFolder": .button,
        "autoBackup.backUpNow": .button,
        "autoBackup.chooseAgain": .button,
        "autoBackup.restoreNewer": .button,
        "autoBackup.reuseFolder": .button,
        "autoBackup.lastBackup": .staticText,
        "autoBackup.folder": .staticText,
        "autoBackup.running": .staticText,
        "autoBackup.unreadable": .staticText,
        "autoBackup.newerSettings": .staticText,
        "autoBackup.result": .staticText,
        "autoBackup.footer": .staticText,
        "autoBackup.newerBackup": .staticText,
        "autoBackup.chooseTitle": .staticText,
        "dashboard.autoBackupLine": .button,
        "settings.privacyStays": .staticText,
        "importExport.backupFooter": .staticText,
        "settings.accent.green": .button,
        "settings.accent.blue": .button,
        "settings.accent.indigo": .button,
        "settings.accent.purple": .button,
        "settings.accent.teal": .button,
        "settings.accent.graphite": .button,
        "recurring.suggestedCategory": .staticText,
        "recurring.semiMonthlyFirst": .button,
        "accounts.updateValues": .button,
        "dashboard.updateValues": .button,
        // Accounts & net worth A2: Update Balances (the `balances.field.<name>` fields are text fields,
        // `balances.inApp/difference/replaces.<name>` static texts, `balances.sign.<name>` buttons).
        "dashboard.updateBalances": .button,
        "accounts.updateBalances": .button,
        "accountDetail.updateBalance": .button,
        "balances.cashHint": .staticText,
        "balances.save": .button,
        "balances.date": .datePicker,
        "importExport.valuesExportResult": .staticText,
        "account.keptFooter": .staticText,
        "accountDetail.balance": .staticText,
        "accountDetail.updateValue": .button,
        "accountDetail.edit": .button,
        "accountDetail.showAll": .button,
        "account.kind": .button,
        // Accounts & net worth A3: the account form (Type → Bank / brokerage → Kind → Name), sections.
        "account.type": .button,
        "account.institution": .textField,
        "account.institutionSuggestion.0": .button,
        "account.institutionSuggestion.1": .button,
        "account.institutionChip": .button,
        "account.institutionFooter": .staticText,
        "account.name": .textField,
        "account.nameSuggested": .staticText,
        "account.nameHint": .staticText,
        "account.save": .button,
        "account.loanFooter": .staticText,
        "accounts.updateProperty": .button,
        "accounts.updateLoans": .button,
        "accountDetail.balanceChange": .staticText,
        "accountDetail.historyFooter": .staticText,
        "accountDetail.subtitle": .staticText,
        "importUnpaired.loanLine.0": .staticText,
        "restore.unknownTypes": .staticText,
        "values.save": .button,
        "values.date": .datePicker,
        "recurring.semiMonthlySecond": .button,
        "importExport.positionsResult": .staticText,
        "importExport.valuesResult": .staticText,
        // Import I1a ("Import a file…").
        "importExport.importFile": .button,
        "importExport.importResult": .staticText,
        "importExport.undo": .button,
        "importExport.undoLast": .button,
        "importExport.undoResult": .staticText,
        "importExport.recurringHint": .button,
        "importFlow.progress": .other,
        "importFlow.cancelReading": .button,
        "importPreview.file": .staticText,
        "importPreview.changeFormat": .button,
        "importPreview.count": .staticText,
        "importPreview.totals": .staticText,
        "importPreview.nothingToImport": .staticText,
        "importPreview.accounts": .button,
        "importPreview.categories": .button,
        "importPreview.reviewNote": .staticText,
        "importPreview.nothingElse": .staticText,
        "importPreview.undoWarning": .staticText,
        "importPreview.alreadyThere": .button,
        "importPreview.lookAlikes": .button,
        "importPreview.unpaired": .button,
        "importPreview.unreadable": .button,
        "importPreview.skippedRows": .staticText,
        "importPreview.balanceAdjustments": .staticText,
        "importPreview.keepBalance.0": .switch,
        "importPreview.import": .button,
        "importPreview.cancel": .button,
        "importPreview.importing": .other,
        "importLookAlike.add.0": .switch,
        "importUnpaired.account.0": .button,
        "importAccounts.target.0": .button,
        "importAccounts.target.1": .button,
        "importAccounts.target.2": .button,
        "importAccounts.owner.0": .button,
        "importAccounts.name.0": .textField,
        "importAccounts.balance.0": .textField,
        "importAccounts.sign.0": .button,
        "importAccounts.balanceNote.0": .staticText,
        // Import I1b ("Make it easy": Open in, several files, categories, onboarding, balances, hints).
        "openIn.banner": .staticText,
        "openIn.result": .staticText,
        "openIn.recurringHint": .staticText,
        "openIn.undo": .button,
        "openIn.done": .button,
        "openIn.confirmUndo": .button,
        "onboarding.bringData": .button,
        "onboarding.startEmpty": .button,
        "onboarding.sampleData": .button,
        "onboarding.chooseFile": .button,
        "onboarding.later": .button,
        "onboarding.importResult": .staticText,
        "onboarding.finishImport": .button,
        "importPreview.file.1": .staticText,
        "importPreview.changeFormat.1": .button,
        "importPreview.balancesFile": .staticText,
        "importPreview.inOtherFile": .staticText,
        "importPreview.unusedBalances": .staticText,
        "importCategories.target.0": .button,
        "importCategories.target.1": .button,
        "importCategories.target.2": .button,
        "importCategories.suggested.0": .staticText,
        "importCategories.suggested.1": .staticText,
        "importCategories.suggested.2": .staticText,
        "importFormats.message": .staticText,
        "importAccounts.balanceNote.1": .staticText,
        "importAccounts.balance.1": .textField,
        "importAccounts.balance.2": .textField,
        "importExport.exportValues": .button,
        "importExport.exportBalances": .button,
        "importExport.exportHoldings": .button,
        "valuesImport.summary": .staticText,
        "valuesImport.failure": .staticText,
        "valuesImport.import": .button,
        "valuesImport.cancel": .button,
        "valuesImport.useAll": .button,
        "valuesImport.nothingHint": .staticText,
        "valuesImport.difference.0": .switch,
        "valuesImport.newAccount.0": .switch,
        "valuesImport.newAccount.1": .switch,
        "values.importPositions": .button,
        "values.importResult": .staticText,
        "positions.import": .button,
        "positions.cancel": .button,
        "positions.dateSource": .staticText,
        "positions.failure": .staticText,
        "positions.target.0": .button,
        "positions.target.1": .button,
        "positions.count.0": .staticText,
        "positions.fact.0": .staticText,
        "accountDetail.showAllHoldings": .button,
        "positions.chooseHint": .staticText,
        "accountDetail.holdingsNewer": .staticText,
        "accountDetail.holdingsMismatch": .staticText,
        "newerStore.title": .staticText,
        "newerStore.message": .staticText,
        // Import I2 ("Any file": column mapping, Which account?, day-first, wide sheets, paste).
        "importExport.paste": .button,
        "importFormats.map": .button,
        "importFormats.paste": .button,
        "importMapping.continue": .button,
        "importMapping.cancel": .button,
        "importMapping.paste": .button,
        "importMapping.sign": .button,
        "importMapping.signExample.negative": .staticText,
        "importMapping.signExample.positive": .staticText,
        "importMapping.dateQuestion": .staticText,
        "importMapping.dateOrder": .button,
        "importMapping.field.date": .button,
        "importMapping.field.amount": .button,
        "importMapping.field.description": .button,
        "importMapping.guess.date": .staticText,
        "importMapping.guess.amount": .staticText,
        "importMapping.guess.description": .staticText,
        "importMapping.kindGuess": .staticText,
        "importMapping.confirmGuesses": .button,
        "importMapping.sample": .staticText,
        "importMapping.valuesSample": .staticText,
        "importMapping.labelColumn": .button,
        "importMapping.series.0": .switch,
        "importMapping.series.1": .switch,
        "importMapping.series.2": .switch,
        "importMapping.series.3": .switch,
        "importAccount.target.0": .button,
        "importAccount.reason.0": .staticText,
        "importAccount.name.0": .textField,
        "importAccount.type.0": .button,
        "importAccount.continue": .button,
        "importAccount.cancel": .button,
        "importPreview.layoutDetail": .staticText,
        "importPreview.pending": .staticText,
        "importPreview.balanceCheck.0": .staticText,
        "valuesImport.layout": .staticText,
        "valuesImport.newAccount.2": .switch,
        "valuesImport.newAccount.3": .switch,
        "valuesImport.newAccount.4": .switch,
        "importMapping.monthQuestion": .staticText,
        "importMapping.monthDay": .button,
        "importMapping.markQuestion": .staticText,
        "importMapping.mark": .button,
        "importCategories.createAll": .button,
        "valuesImport.changeLayout": .button,
        // Configurable Dashboard (iteration B). Card ids: the scan card keeps `dashboard.scanReceipt`;
        // cards with a header carry the id on the header text.
        "dashboard.edit": .button,
        "dashboard.allHidden": .staticText,
        "dashboard.welcome": .staticText,
        "dashboard.card.review": .button,
        "dashboard.card.month": .staticText,
        "dashboard.card.comparison": .staticText,
        "dashboard.card.upcoming": .staticText,
        "dashboard.card.topCategories": .staticText,
        "dashboard.card.accounts": .staticText,
        "dashboard.card.investments": .staticText,
        "dashboardEdit.fixed.review": .staticText,
        "dashboardEdit.toggle.scanReceipt": .switch,
        "dashboardEdit.toggle.month": .switch,
        "dashboardEdit.toggle.comparison": .switch,
        "dashboardEdit.toggle.upcoming": .switch,
        "dashboardEdit.toggle.topCategories": .switch,
        "dashboardEdit.toggle.accounts": .switch,
        "dashboardEdit.toggle.investments": .switch,
        // Portfolio P3 (performance): the optional card and its editor switch.
        "dashboard.card.performance": .staticText,
        "dashboardEdit.toggle.performance": .switch,
        // FORECAST1 Cash ahead: the screen, its Recurring row, the optional card and its editor switch.
        "recurring.cashAhead": .button,
        "cashAhead.horizon": .segmentedControl,
        "cashAhead.lowest": .staticText,
        "cashAhead.lowestWithTypical": .staticText,
        "cashAhead.typicalToggle": .switch,
        "cashAhead.typicalText": .staticText,
        "cashAhead.floor": .button,
        "cashAhead.floorSave": .button,
        "dashboard.card.cashAhead": .staticText,
        "dashboard.cashAheadLowest": .staticText,
        "dashboardEdit.toggle.cashAhead": .switch,
        // SUBS1 Subscriptions: the screen, its Recurring row, the optional card and its editor switch.
        "recurring.subscriptions": .button,
        "subscriptions.total": .staticText,
        "subscriptions.toggleHidden": .button,
        "subscriptions.setUp": .button,
        "subscriptions.notASubscription": .button,
        "dashboard.card.subscriptions": .staticText,
        "dashboard.subscriptionsTotal": .staticText,
        "dashboardEdit.toggle.subscriptions": .switch,
        "dashboardEdit.reset": .button,
        "dashboardEdit.done": .button,
        // Accounts & net worth A4: "Read from a screenshot" (`<prefix>.screenshotChip.<n>` /
        // `.screenshotChoose.<n>` are buttons, `<prefix>.sparkle.<name>` images).
        "balances.readScreenshot": .button,
        "values.readScreenshot": .button,
        "account.readScreenshot": .button,
        "balances.screenshotBanner": .staticText,
        "values.screenshotBanner": .staticText,
        "account.screenshotBanner": .staticText,
        "balances.screenshotMessage": .staticText,
        "values.screenshotMessage": .staticText,
        "account.screenshotMessage": .staticText,
        "balances.screenshotChip.0": .button,
        "balances.screenshotChip.1": .button,
        "account.screenshotChip.0": .button,
        "account.screenshotChip.1": .button,
        "balances.screenshotChoose.0": .button,
        "values.screenshotChoose.0": .button,
        "account.sparkle": .image,
    ]

    /// Element by accessibility identifier, using its known type (see `elementTypes`).
    func id(_ identifier: String) -> XCUIElement {
        app.descendants(matching: Self.elementTypes[identifier] ?? .any)[identifier]
    }

    /// Text field value as a String ("" when empty / showing its placeholder).
    func value(of element: XCUIElement) -> String {
        let text = element.value as? String ?? ""
        return text == element.placeholderValue ? "" : text
    }
}
