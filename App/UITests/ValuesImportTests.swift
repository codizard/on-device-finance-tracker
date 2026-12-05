import XCTest

/// Portfolio P2b — values CSV import and the values / holdings CSV exports
/// (docs/requirements/PORTFOLIO.md §14.7.4). The picker is replaced by `-UITestImportFile`.
final class ValuesImportTests: FinanceUITestCase {
    /// Scoped to the top list (the sheet's form while one is up): see SESSION_HANDOFF §5.
    private func label(beginsWith text: String) -> XCUIElement { listButton(beginsWith: text) }

    private func openImportExport() {
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
    }

    private func scrollToExist(_ element: XCUIElement) {
        // A lazy list creates rows on screen only.
        // Short drags on the list, never a whole-app swipe (SESSION_HANDOFF §5).
        // Stops as soon as it shows: every check snapshots the list (a 20-check loop on a visible
        // element got the app quarantined for logging volume, A3 run).
        for _ in 0..<20 {
            if element.exists && element.isHittable { return }
            dragListUp()
        }
    }

    /// "Import a file…": the header says which values file it is (IMP-37), no format question.
    /// `preset` documents which one the file is.
    private func startValuesImport(_ preset: String) {
        let row = id("importExport.importFile")
        scrollToExist(row)
        wait(row).tap()
        wait(app.navigationBars["Import Values"])
    }

    // MARK: Files written at runtime, dated relative to today

    /// The sample data has values on the last day of every month before this one, back 5 months
    /// (`SampleData`), so a fixed date would leave its range. Same calendar as the app.
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        return c
    }()

    private struct Days {
        /// Last day of the month two months ago: the 401(k) has a sample value there.
        let differs: Date
        /// The 15th, three months ago: no sample value.
        let add401k: Date
        let yesterday: Date
    }

    private var days: Days {
        let today = calendar.startOfDay(for: Date())
        let thisMonth = calendar.dateInterval(of: .month, for: today)!.start
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: thisMonth)!
        func noon(_ d: Date) -> Date { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: d)! }
        return Days(differs: noon(calendar.date(byAdding: .day, value: -1, to: lastMonth)!),
                    add401k: noon(calendar.date(byAdding: .day, value: 14,
                                                to: calendar.date(byAdding: .month, value: -3, to: thisMonth)!)!),
                    yesterday: noon(calendar.date(byAdding: .day, value: -1, to: today)!))
    }

    private func ymd(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// "Jul 2026", as the preview's "To add" list shows a month.
    private func month(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).year()) }

    /// Writes a values file (this app's layout) for this run and returns its absolute path, for
    /// `launch(importFile:)` (`-UITestImportFile`).
    private func valuesFile(_ name: String, _ lines: [(Date, String, String, String)]) -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("values-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        let text = (["date,account,value,note"] + lines.map { "\(ymd($0.0)),\($0.1),\($0.2),\($0.3)" })
            .joined(separator: "\n") + "\n"
        XCTAssertNoThrow(try text.write(to: url, atomically: true, encoding: .utf8))
        return url.path
    }

    /// A differing 401(k) row on a sample value's day, a 401(k) value to add, a non-investment line
    /// (skipped) and a new account (Roth IRA, yesterday).
    private func nativeFile() -> String {
        let d = days
        return valuesFile("values-native.csv", [(d.differs, "401(k)", "1.00", "from a spreadsheet"),
                                                (d.add401k, "401(k)", "30000", "mid-month"),
                                                (d.yesterday, "Checking", "5", ""),
                                                (d.yesterday, "Roth IRA", "7000", "")])
    }

    /// The newest history row of `account` whose label contains `text`.
    private func historyRow(of account: String, containing text: String) -> XCUIElement {
        app.buttons.matching(identifier: "accountDetail.value").containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// PORT-P2-23, P2-GR-14: a differing row defaults to Keep yours — Import leaves your value as it
    /// is; importing the same file again and switching that row to the file's replaces it.
    func testDifferingRowKeepsYoursThenUseFile() {
        let d = days
        launch(sampleData: true, importFile: nativeFile())
        openImportExport()
        startValuesImport("This app")
        // The differing value is a sample value: the wording says so everywhere (backlog 7).
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "2 to add · 0 already there · 1 differs from the sample data")
        let additions = listButton(beginsWith: "To add (2)")
        scrollToExist(additions)
        wait(additions).tap()
        XCTAssertTrue(wait(app.staticTexts["401(k) · 1 value, \(month(d.add401k))"]).exists)
        XCTAssertTrue(app.staticTexts["Roth IRA (new) · 1 value, \(month(d.yesterday))"].exists)
        let row = id("valuesImport.difference.0")
        scrollToExist(row)
        XCTAssertEqual(wait(row).value as? String, "0", "Keep yours by default")
        XCTAssertTrue(row.label.contains("Sample: $"), "a sample value is labelled so: \(row.label)")
        XCTAssertTrue(row.label.contains("File: $1.00"), row.label)
        XCTAssertTrue(id("valuesImport.useAll").label.hasPrefix("Use the file's value for all 1"))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH[c] %@", "Different from the sample data (1)"))
                      .firstMatch.exists, "the header says sample data")
        snap("01-values-preview")
        id("valuesImport.import").tap()
        waitGone(app.navigationBars["Import Values"])
        XCTAssertEqual(wait(id("importExport.valuesResult")).label, "Added 2 values (1 new account).")

        // Same file again: only the difference is left; switch it on.
        startValuesImport("This app")
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "0 to add · 2 already there · 1 differs from the sample data")
        scrollToExist(row)
        XCTAssertFalse(id("valuesImport.import").isEnabled, "nothing to write while you keep yours")
        let hint = id("valuesImport.nothingHint")
        scrollToExist(hint)
        XCTAssertEqual(hint.label, "Nothing to change: every value is already there or kept as it is.", "says why Import is off")
        scrollToExist(row)
        row.switches.firstMatch.exists ? row.switches.firstMatch.tap() : row.tap()
        XCTAssertEqual(row.value as? String, "1")
        XCTAssertTrue(id("valuesImport.import").isEnabled)
        snap("02-values-use-file")
        id("valuesImport.import").tap()
        waitGone(app.navigationBars["Import Values"])
        XCTAssertEqual(wait(id("importExport.valuesResult")).label, "Replaced 1 value.")

        // The 401(k)'s value of that day (e.g. Aug 31) is the file's now.
        app.navigationBars["Import / Export"].buttons.firstMatch.tap()
        wait(app.buttons["Accounts"]).tap()
        // Investments sit below the net worth chart (A1): scroll to them.
        wait(app.navigationBars["Accounts"])
        scrollToExist(label(beginsWith: "401(k)"))
        wait(label(beginsWith: "401(k)")).tap()
        wait(app.navigationBars["401(k)"])
        let changed = historyRow(of: "401(k)", containing: "$1.00")
        scrollToExist(changed)
        XCTAssertTrue(wait(changed).label.contains(d.differs.formatted(.dateTime.month(.wide).day())), changed.label)
        XCTAssertTrue(changed.label.contains("from a values file"), changed.label)
        snap("03-detail-after-use-file")
    }

    /// The Monarch balances preset (best known layout): Date, Balance, Account; a non-investment
    /// account is skipped with its reason.
    func testMonarchBalancesFile() {
        launch(sampleData: true, importFile: "values-monarch.csv")
        openImportExport()
        startValuesImport("Monarch balances (best known layout)")
        XCTAssertEqual(wait(id("valuesImport.summary")).label, "1 to add · 0 already there · 0 differ from yours")
        let skipped = listButton(beginsWith: "Skipped lines (1)")
        scrollToExist(skipped)
        wait(skipped).tap()
        XCTAssertTrue(wait(app.staticTexts["Line 3: Savings is not an investment account"]).exists)
        snap("04-monarch-preview")
        id("valuesImport.import").tap()
        waitGone(app.navigationBars["Import Values"])
        XCTAssertEqual(wait(id("importExport.valuesResult")).label, "Added 1 value.")
    }

    /// PORT-P2-21/22 (+ the A2 balances export): every export opens the system's save sheet. Its contents run in another
    /// process (not in the app's element tree), so the test sees the sheet by the screen behind it
    /// shrinking into a card, looks at it in the screenshot, and swipes it away.
    func testExportSheetsAppear() {
        launch(sampleData: true)
        openImportExport()
        let bar = app.navigationBars["Import / Export"]
        func waitFor(_ condition: () -> Bool) -> Bool {
            for _ in 0..<20 { if condition() { return true }; Thread.sleep(forTimeInterval: 0.5) }
            return condition()
        }
        for (row, snapName) in [("importExport.exportBalances", "04-export-balances"), ("importExport.exportValues", "05-export-values"),
                                ("importExport.exportHoldings", "06-export-holdings")] {
            let button = id(row)
            scrollToExist(button)
            wait(button).tap()
            XCTAssertTrue(waitFor { bar.frame.minX > 1 }, "the export sheet appears (\(row))")
            snap(snapName)
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                .press(forDuration: 0.1, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
            XCTAssertTrue(waitFor { bar.frame.minX < 1 }, "the sheet closed")
        }
    }

    /// Accessibility XL: the preview wraps, Import is reachable, the difference row is readable.
    func testValuesPreviewAtAccessibilityXL() {
        launch(sampleData: true, contentSize: "UICTContentSizeCategoryAccessibilityXL", importFile: nativeFile())
        openImportExport()
        startValuesImport("This app")
        XCTAssertTrue(id("valuesImport.import").isHittable)
        let row = id("valuesImport.difference.0")
        scrollToExist(row)
        XCTAssertTrue(wait(row).label.contains("File: $1.00"))
        snap("07-values-preview-ax-xl")
    }

    // MARK: Review NITs (P2b), one fresh app per case
    //
    // A3 sign-off: these three were one test that crashed the app via XCTest's logging-volume
    // quarantine (SESSION_HANDOFF §5). Each case now runs in its own fresh app, and every query is
    // scoped to the top list (the sheet's form while one is up) — no whole-app lookups.

    /// An element of the top list by identifier (typed via `elementTypes`).
    private func listId(_ identifier: String) -> XCUIElement {
        topList.descendants(matching: Self.elementTypes[identifier] ?? .any)[identifier]
    }

    /// Opens Import / Export from More and starts the picked values file.
    private func startValuesImportFromMore() {
        tab("More").tap()
        wait(topList.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
        let row = listId("importExport.importFile")
        scrollToExist(row)
        wait(row).tap()
        wait(app.navigationBars["Import Values"])
    }

    private func switchOff(_ element: XCUIElement) {
        scrollToExist(element)
        let toggle = element.switches.firstMatch
        (toggle.exists ? toggle : element).tap()
    }

    /// An existing (archived) account's value and a new account: switching the new one off leaves 1,
    /// the switched-off account isn't listed under "To add", and the archived target says so.
    func testSwitchedOffNewAccountIsNotCountedOrListed() {
        let d = days
        let mixed = valuesFile("values-mixed.csv", [(d.add401k, "401(k)", "30000", ""), (d.yesterday, "Roth IRA", "7000", "")])
        launch(sampleData: true, importFile: mixed)
        // Archive the 401(k) first: the only match may still be backfilled, and the list says so.
        tab("More").tap()
        wait(topList.buttons["Accounts"]).tap()
        wait(app.navigationBars["Accounts"])
        let account = label(beginsWith: "401(k)")
        scrollToExist(account)
        wait(account).tap()
        wait(app.navigationBars.firstMatch.buttons["accountDetail.edit"]).tap()
        wait(app.navigationBars["Edit Account"])
        let archived = topList.switches["Archived"]
        scrollToExist(archived)
        switchOff(archived)
        XCTAssertEqual(archived.value as? String, "1")
        app.navigationBars["Edit Account"].buttons["Save"].tap()
        waitGone(app.navigationBars["Edit Account"])
        wait(app.navigationBars["401(k)"]).buttons.firstMatch.tap()
        wait(app.navigationBars["Accounts"]).buttons.firstMatch.tap()
        wait(topList.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
        let row = listId("importExport.importFile")
        scrollToExist(row)
        wait(row).tap()
        wait(app.navigationBars["Import Values"])

        let summary = listId("valuesImport.summary")
        XCTAssertEqual(wait(summary).label, "2 to add · 0 already there · 0 differ from yours")
        let newAccount = listId("valuesImport.newAccount.0")
        switchOff(newAccount)
        XCTAssertEqual(newAccount.value as? String, "0")
        waitLabel(summary, equals: "1 to add · 0 already there · 0 differ from yours")
        let additions = label(beginsWith: "To add (1)")
        scrollToExist(additions)
        wait(additions).tap()
        XCTAssertTrue(wait(topList.staticTexts["401(k) (archived) · 1 value, \(month(d.add401k))"]).exists)
        XCTAssertFalse(topList.staticTexts["Roth IRA (new) · 1 value, \(month(d.yesterday))"].exists,
                       "a switched-off account isn't listed")
        XCTAssertTrue(app.navigationBars["Import Values"].buttons["valuesImport.import"].isEnabled)
        XCTAssertFalse(listId("valuesImport.nothingHint").exists)
        snap("08-values-switched-off")
    }

    /// Only a new account's values (and a skipped line): switched off → nothing to import, and the
    /// hint names the cause.
    func testNothingHintWhenTheNewAccountsAreSwitchedOff() {
        let d = days
        let newOnly = valuesFile("values-new-only.csv", [(d.yesterday, "Roth IRA", "7000", ""), (d.yesterday, "Checking", "5", "")])
        launch(sampleData: true, importFile: newOnly)
        startValuesImportFromMore()
        let summary = listId("valuesImport.summary")
        XCTAssertEqual(wait(summary).label, "1 to add · 0 already there · 0 differ from yours")
        switchOff(listId("valuesImport.newAccount.0"))
        waitLabel(summary, equals: "0 to add · 0 already there · 0 differ from yours")
        XCTAssertFalse(label(beginsWith: "To add").exists, "nothing left to list")
        XCTAssertFalse(app.navigationBars["Import Values"].buttons["valuesImport.import"].isEnabled)
        let hint = listId("valuesImport.nothingHint")
        scrollToExist(hint)
        XCTAssertEqual(wait(hint).label, "Nothing to import: the new accounts are switched off.")
        snap("09-values-hint-switched-off")
    }

    /// Every line skipped: nothing to import, and the hint says so.
    func testNothingHintWhenEveryLineIsSkipped() {
        let d = days
        let skippedOnly = valuesFile("values-skipped-only.csv", [(d.yesterday, "Checking", "5", "")])
        launch(sampleData: true, importFile: skippedOnly)
        startValuesImportFromMore()
        XCTAssertEqual(wait(listId("valuesImport.summary")).label, "0 to add · 0 already there · 0 differ from yours")
        XCTAssertFalse(app.navigationBars["Import Values"].buttons["valuesImport.import"].isEnabled)
        let hint = listId("valuesImport.nothingHint")
        scrollToExist(hint)
        XCTAssertEqual(wait(hint).label, "Nothing to import: every line was skipped (see Skipped lines).")
        snap("10-values-hint-all-skipped")
    }
}
