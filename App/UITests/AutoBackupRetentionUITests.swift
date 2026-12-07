import XCTest

/// Automatic backup AB2 (docs/requirements/AUTO_BACKUP.md §5.6, §5.7; AB-24, AB-25, AB-26): "Show
/// backups (N)" lists every kind of folder and opens the existing Restore preview without writing
/// anything; a Restore saves a pinned backup first; when that fails, "Restore anyway?" / "Erase
/// anyway?" defaults to Cancel and nothing changes.
final class AutoBackupRetentionUITests: FinanceUITestCase {
    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("UITestBackups-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("My Private Tally Backups", isDirectory: true)
    }

    override func tearDown() {
        if let parent = folder?.deletingLastPathComponent(), parent.lastPathComponent.hasPrefix("UITestBackups-") {
            try? FileManager.default.removeItem(at: parent)
        }
        super.tearDown()
    }

    private func openSettings() {
        tab("More").tap()
        wait(topList.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
    }

    @discardableResult
    private func show(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let element = id(identifier)
        scrollListTo(element)
        return wait(element, file: file, line: line)
    }

    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    private func names() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// Relative path → bytes of everything in the destination.
    private func tree() -> [String: Data] {
        var out: [String: Data] = [:]
        let base = folder.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return out }
        for case let url as URL in walker {
            let path = String(url.standardizedFileURL.path.dropFirst(base.count))
            out[path] = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true ? Data() : (try? Data(contentsOf: url))
        }
        return out
    }

    private func manifest(_ name: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(name).appendingPathComponent("backup-info.json")) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Turn on, choose the folder, the first backup (as AB1's test).
    private func turnOnAndBackUp() -> String {
        openSettings()
        flip(show("autoBackup.toggle"))
        tapUntilGone(wait(id("autoBackup.chooseFolder")), id("autoBackup.chooseTitle"))
        waitLabel(show("autoBackup.lastBackup"), contains: "Last backup: today", timeout: 30)
        let automatic = names().filter { $0.hasPrefix("FinanceTrackerBackup-") }
        XCTAssertEqual(automatic.count, 1)
        return automatic.first ?? ""
    }

    // MARK: AB-25 / AB-26: the list

    func testShowBackupsListsEveryKindAndWritesNothing() throws {
        launch(sampleData: true, autoBackupFolder: folder.path)
        let automatic = turnOnAndBackUp()
        let fm = FileManager.default
        let source = folder.appendingPathComponent(automatic)
        // A manual backup the user saved here (no info file, no claim).
        let manual = folder.appendingPathComponent("FinanceTrackerBackup-2026-10-28")
        try fm.copyItem(at: source, to: manual)
        try fm.removeItem(at: manual.appendingPathComponent("backup-info.json"))
        try fm.removeItem(at: manual.appendingPathComponent("inprogress.json"))
        // Another iPhone's backup.
        let foreignName = "FinanceTrackerBackup-2026-10-30-0700-ffff"
        let foreign = folder.appendingPathComponent(foreignName)
        try fm.copyItem(at: source, to: foreign)
        var info = try XCTUnwrap(manifest(foreignName))
        info["installId"] = "FFFF0000-0000-4000-8000-000000000009"
        info["folderName"] = foreignName
        info["createdAt"] = "2026-10-30T14:00:00.000Z"
        try fm.removeItem(at: foreign.appendingPathComponent("backup-info.json"))
        try JSONSerialization.data(withJSONObject: info).write(to: foreign.appendingPathComponent("backup-info.json"))
        // An incomplete one (still uploading: a listed file missing).
        let incompleteName = "FinanceTrackerBackup-2026-10-29-0700-ffff"
        let incomplete = folder.appendingPathComponent(incompleteName)
        try fm.copyItem(at: foreign, to: incomplete)
        // A listed spreadsheet not there yet (still downloading).
        let csv = try XCTUnwrap(try fm.contentsOfDirectory(atPath: incomplete.path).first { $0.hasSuffix(".csv") })
        try fm.removeItem(at: incomplete.appendingPathComponent(csv))
        let before = tree()

        // Settings → Show backups (4): leave and come back so the count is read again.
        tapUntilGone(app.navigationBars.buttons.firstMatch, app.navigationBars["Settings"])
        wait(topList.buttons["Settings"]).tap()
        let showRow = show("autoBackup.showBackups")
        waitLabel(showRow, contains: "Show backups (4)", timeout: 10)
        snap("01-settings-show-backups")
        showRow.tap()
        wait(app.navigationBars["Backups"])
        let auto = wait(id("backups.row.\(automatic)"), timeout: 10)
        XCTAssertTrue(auto.label.contains("Automatic"), auto.label)
        XCTAssertTrue(auto.label.contains("transactions"), auto.label)
        XCTAssertTrue(wait(id("backups.row.FinanceTrackerBackup-2026-10-28")).label.contains("Saved by you"))
        XCTAssertTrue(wait(id("backups.row.\(foreignName)")).label.contains("From another iPhone or an earlier setup"))
        XCTAssertTrue(wait(id("backups.row.\(incompleteName)")).label.contains("Incomplete"))
        XCTAssertTrue(wait(id("backups.footer")).label.contains("To keep a backup forever, rename it or move it out of this folder."))
        snap("02-backups-list")
        // Tap → the existing Restore preview; Cancel.
        auto.tap()
        wait(app.navigationBars["Restore backup"])
        snap("03-restore-preview")
        tapUntilGone(app.navigationBars["Restore backup"].buttons["Cancel"], app.navigationBars["Restore backup"])
        // An incomplete one is refused with its message.
        id("backups.row.\(incompleteName)").tap()
        let alert = wait(app.alerts["Can't restore this backup"])
        XCTAssertTrue(alert.staticTexts.element(boundBy: 1).label.contains("incomplete"), alert.debugDescription)
        snap("04-incomplete-refused")
        alert.buttons["OK"].tap()
        XCTAssertEqual(tree(), before, "browsing the list and the preview writes nothing")
    }

    // MARK: AB-24: before restore / erase

    /// A Restore from the list saves a pinned "before restore" backup first, then replaces the data.
    func testRestoreSavesABackupOfTheCurrentDataFirst() throws {
        launch(sampleData: true, autoBackupFolder: folder.path)
        let automatic = turnOnAndBackUp()
        show("autoBackup.showBackups").tap()
        wait(id("backups.row.\(automatic)"), timeout: 10).tap()
        wait(app.navigationBars["Restore backup"])
        app.buttons["Replace all data"].firstMatch.tap()
        let confirm = wait(app.buttons["restore.confirmReplace"])
        XCTAssertFalse(app.buttons["restore.backUpFirst"].exists, "automatic backup is on: no manual offer")
        snap("10-confirm-replace")
        confirm.tap()
        let done = wait(app.alerts["Restore complete"], timeout: 30)
        let pinned = names().filter { (manifest($0)?["reason"] as? String) == "beforeRestore" }
        XCTAssertEqual(pinned.count, 1, "the before-restore backup was saved: \(names())")
        snap("11-restored")
        done.buttons["OK"].tap()
        // The list says what it is.
        wait(app.navigationBars["Backups"])
        let row = wait(id("backups.row.\(pinned.first ?? "")"), timeout: 10)
        waitLabel(row, contains: "Before restore", timeout: 10)
        snap("12-before-restore-listed")
        // Settings says it in one calm line under "Show backups", which opens this list.
        tapUntilGone(app.navigationBars["Backups"].buttons.firstMatch, app.navigationBars["Backups"])
        wait(app.navigationBars["Settings"])
        let showRow = show("autoBackup.showBackups")
        waitLabel(showRow, contains: "1 backup from before a restore is kept until you delete it.", timeout: 10)
        snap("12b-settings-kept-longer")
        showRow.tap()
        wait(app.navigationBars["Backups"])
    }

    /// Import / Export → Restore from backup… → Replace all data: the result alert shows once the
    /// preview has gone (it was lost when set while the sheet was dismissing, as in AB2's list).
    func testRestoreFromImportExportShowsTheResult() throws {
        let picked = folder.deletingLastPathComponent().appendingPathComponent("FinanceTrackerBackup-2026-11-01", isDirectory: true)
        launch(sampleData: true, autoBackupFolder: folder.path, restoreFolder: picked.path)
        let automatic = turnOnAndBackUp()
        // The folder "picked" in Files: a copy of the automatic backup outside the backup folder.
        try FileManager.default.copyItem(at: folder.appendingPathComponent(automatic), to: picked)
        tapUntilGone(app.navigationBars.buttons.firstMatch, app.navigationBars["Settings"])
        wait(topList.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
        let restore = app.buttons["Restore from backup…"]
        for _ in 0..<8 where !restore.isHittable { app.swipeUp() }
        restore.tap()
        wait(app.navigationBars["Restore backup"], timeout: 10)
        app.buttons["Replace all data"].firstMatch.tap()
        wait(app.buttons["restore.confirmReplace"]).tap()
        let done = wait(app.alerts["Restore complete"], timeout: 30)
        XCTAssertTrue(done.staticTexts.element(boundBy: 1).label.contains("FinanceTrackerBackup-2026-11-01"), done.debugDescription)
        XCTAssertFalse(app.navigationBars["Restore backup"].exists, "the preview has gone")
        snap("13-import-export-restored")
        done.buttons["OK"].tap()
        waitGone(done)
        wait(app.navigationBars["Import / Export"])
    }

    /// The backup first fails → "Erase anyway?" with Cancel as the default: Cancel changes nothing;
    /// Erase Anyway erases.
    func testEraseAnywayDefaultsToCancelAndChangesNothing() {
        launch(sampleData: true, autoBackupFolder: folder.path, autoBackupOutcome: "success", autoBackupFailBeforeChange: true)
        openSettings()
        scrollListTo(app.buttons["Erase all data"].firstMatch)
        app.buttons["Erase all data"].firstMatch.tap()
        wait(app.sheets.buttons["Erase all data"]).tap()
        let sure = wait(app.alerts["Are you absolutely sure?"])
        let countText = sure.staticTexts.element(boundBy: 1).label
        XCTAssertFalse(countText.hasPrefix("0 transactions"), countText)
        sure.buttons["Erase everything"].tap()
        let anyway = wait(app.alerts["Erase anyway?"], timeout: 10)
        XCTAssertTrue(anyway.staticTexts.element(boundBy: 1).label.contains(
            "Couldn't back up your current data first: Can't reach the backup folder. Erase anyway?"), anyway.debugDescription)
        XCTAssertTrue(anyway.buttons["Cancel"].exists)
        XCTAssertTrue(anyway.buttons["Erase Anyway"].exists)
        snap("20-erase-anyway")
        anyway.buttons["Cancel"].tap()
        waitGone(anyway)
        // Nothing changed: the same count of transactions.
        app.buttons["Erase all data"].firstMatch.tap()
        wait(app.sheets.buttons["Erase all data"]).tap()
        let again = wait(app.alerts["Are you absolutely sure?"])
        XCTAssertEqual(again.staticTexts.element(boundBy: 1).label, countText, "Cancel changed nothing")
        again.buttons["Erase everything"].tap()
        wait(app.alerts["Erase anyway?"], timeout: 10).buttons["Erase Anyway"].tap()
        wait(app.alerts["All data erased"], timeout: 10).buttons["OK"].tap()
    }

    /// Automatic backup off: the Erase confirmation offers "Back up everything… first" (N7; the
    /// Restore confirmation has the same button, `restore.backUpFirst`).
    func testEraseConfirmationOffersAManualBackupWhenOff() {
        launch(sampleData: true, autoBackupFolder: folder.path)
        openSettings()
        scrollListTo(app.buttons["Erase all data"].firstMatch)
        app.buttons["Erase all data"].firstMatch.tap()
        wait(app.sheets.buttons["Back up everything… first"])
        XCTAssertTrue(app.sheets.buttons["Erase all data"].exists)
        snap("30-erase-offers-manual-backup")
        app.sheets.buttons["Cancel"].firstMatch.tap()
    }
}
