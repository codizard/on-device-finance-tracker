import XCTest

/// Shared helpers for the UI tests. Every test launches a fresh app on an in-memory store
/// (`LaunchOptions`, DEBUG only), so tests never depend on each other or on the simulator's data.
///
/// Screenshots: `snap("name")` attaches a screenshot kept even when the test passes.
/// `scripts/ui-test.sh` exports them to `.build/ui-snaps/<run>/` for review by humans and agents.
class FinanceUITestCase: XCTestCase {
    var app: XCUIApplication!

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
    func launch(onboarding: Bool = false, sampleData: Bool = false, receipt: String? = nil,
                receipts: [String] = [], contentSize: String? = nil, keepPreferences: Bool = false,
                importFile: String? = nil, importFiles: [String] = [], newerStore: Bool = false,
                reviewItem: Bool = false, slowImport: Bool = false, openURL: [String] = [],
                openURLOnReturn: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UITestInMemory"]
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
        if !openURL.isEmpty { app.launchArguments += ["-UITestOpenURL", openURL.map(path).joined(separator: "+")] }
        if !openURLOnReturn.isEmpty {
            app.launchArguments += ["-UITestOpenURLOnReturn", openURLOnReturn.map(path).joined(separator: "+")]
        }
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
        // pause on purpose: snaps are review aids, assertions use wait()/waitGone() instead.
        Thread.sleep(forTimeInterval: 0.8)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Waits until an element is gone (e.g. a dismissed sheet's field).
    func waitGone(_ element: XCUIElement, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        if XCTWaiter.wait(for: [gone], timeout: timeout) != .completed {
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

    /// Waits for an element and fails with a readable message if it never appears.
    @discardableResult
    func wait(_ element: XCUIElement, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !element.waitForExistence(timeout: timeout) {
            snap("FAILED-waiting")
            XCTFail("Timed out waiting for \(element)", file: file, line: line)
        }
        return element
    }

    func tab(_ label: String) -> XCUIElement { app.tabBars.buttons[label] }

    /// Element type of each identifier (measured, not guessed). A typed query matters: an `.any`
    /// query walks every element of every type, and repeated per assertion it made XCTest log so much
    /// inside the app that libtrace quarantined it and XCTest's fault hook crashed ("lost connection").
    /// Add new identifiers here; unknown ones fall back to `.any`.
    static let elementTypes: [String: XCUIElement.ElementType] = [
        "categoryPicker.showOther": .button,
        "dashboard.scanReceipt": .button,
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
        "accountDetail.balance": .staticText,
        "accountDetail.updateValue": .button,
        "accountDetail.edit": .button,
        "accountDetail.showAll": .button,
        "account.kind": .button,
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
        "dashboardEdit.reset": .button,
        "dashboardEdit.done": .button,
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
