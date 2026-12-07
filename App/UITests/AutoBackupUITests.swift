import XCTest

/// Automatic backup AB1 (docs/requirements/AUTO_BACKUP.md §5.6, AB-1, AB-2, AB-12…14, AB-19, AB-28).
/// `-UITestAutoBackupFolder <path>` replaces the folder picker with a folder this test made (like
/// `-UITestImportFile`); `-UITestAutoBackupOutcome <name>` shows a fixed state for screenshots. The
/// feature's keys live in a throwaway defaults suite during UI tests and the install id in memory.
final class AutoBackupUITests: FinanceUITestCase {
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

    /// The automatic-backup section's rows are below Appearance: scroll until `element` shows.
    @discardableResult
    private func show(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let element = id(identifier)
        scrollListTo(element)
        return wait(element, file: file, line: line)
    }

    /// A SwiftUI Toggle in a Form toggles only when its switch (the trailing end of the row) is tapped.
    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    private var backupFolders: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("FinanceTrackerBackup-") }
    }

    // MARK: AB-2: turn on, choose, first backup; Back up now

    func testTurnOnChooseFolderAndFirstBackup() {
        launch(sampleData: true, autoBackupFolder: folder.path)
        openSettings()
        let toggle = show("autoBackup.toggle")
        XCTAssertEqual(toggle.value as? String, "0", "off by default")
        XCTAssertTrue(id("autoBackup.footer").label.hasPrefix("A full backup and spreadsheets, saved once a day"))
        snap("01-off")
        flip(toggle)
        wait(id("autoBackup.chooseTitle"))
        XCTAssertTrue(app.staticTexts["Choose where to keep your backups"].exists)
        snap("02-choose-sheet")
        tapUntilGone(id("autoBackup.chooseFolder"), id("autoBackup.chooseTitle"))
        // The first backup runs at once in the foreground; the Last backup row says today.
        let last = show("autoBackup.lastBackup")
        _ = last.waitForExistence(timeout: 5)
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Last backup: today'"),
                                                           object: last)], timeout: 30)
        XCTAssertTrue(last.label.contains("Last backup: today"), "\(last.label) — \(id("autoBackup.result").label)")
        XCTAssertTrue(last.label.contains("My Private Tally Backups"), last.label)
        waitLabel(id("autoBackup.result"), contains: "Backed up ·", timeout: 10)
        XCTAssertTrue(id("autoBackup.folder").label.contains("My Private Tally Backups"))
        XCTAssertTrue(show("autoBackup.footer").label.contains(
            "To keep a backup forever, rename it or move it out of this folder."))
        XCTAssertEqual(backupFolders.count, 1, "the folder holds one automatic backup")
        snap("03-first-backup")
        // Back up now: another verified backup, the result line with counts.
        show("autoBackup.backUpNow").tap()
        waitLabel(id("autoBackup.result"), contains: "transactions,", timeout: 30)
        XCTAssertTrue(id("autoBackup.result").label.contains("receipt photo"))
        // Privacy row (N8) says where the data is now.
        let privacy = show("settings.privacyStays")
        XCTAssertTrue(privacy.label.contains("backed up to the folder you chose"), privacy.label)
        snap("04-privacy-on")
    }

    /// Cancel on the sheet leaves it off and writes nothing; off again keeps every backup.
    func testCancelLeavesItOffAndOffKeepsBackups() {
        launch(autoBackupFolder: folder.path)
        openSettings()
        flip(show("autoBackup.toggle"))
        wait(id("autoBackup.chooseTitle"))
        tapUntilGone(id("autoBackup.chooseCancel"), id("autoBackup.chooseTitle"))
        XCTAssertEqual(id("autoBackup.toggle").value as? String, "0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "nothing written, not even the folder")
        XCTAssertFalse(id("autoBackup.backUpNow").exists)
        // On, then off: the backup stays; on again asks once to reuse the folder.
        flip(id("autoBackup.toggle"))
        tapUntilGone(wait(id("autoBackup.chooseFolder")), id("autoBackup.chooseTitle"))
        waitLabel(show("autoBackup.lastBackup"), contains: "Last backup: today", timeout: 30)
        flip(id("autoBackup.toggle"))
        XCTAssertEqual(id("autoBackup.toggle").value as? String, "0")
        XCTAssertEqual(backupFolders.count, 1, "off never deletes or moves anything")
        flip(id("autoBackup.toggle"))
        wait(app.buttons["autoBackup.reuseFolder"]).tap()
        waitLabel(show("autoBackup.lastBackup"), contains: "today", timeout: 30)
        flip(show("autoBackup.toggle"))
        let privacy = show("settings.privacyStays")
        XCTAssertTrue(privacy.label.contains("Your data and receipts are stored only on this device."), privacy.label)
    }

    // MARK: AB-1 / AB-13 states (fixed outcomes)

    private func state(_ outcome: String, contains text: String, snapName: String, file: StaticString = #filePath, line: UInt = #line) {
        launch(autoBackupFolder: folder.path, autoBackupOutcome: outcome)
        openSettings()
        waitLabel(show("autoBackup.lastBackup", file: file, line: line), contains: text, timeout: 5, file: file, line: line)
        snap(snapName)
    }

    func testProblemStatesSayWhatIsSafeFirst() {
        state("folderUnreachable", contains: "Can't reach the backup folder. Your earlier backups are kept. Choose the folder again.",
              snapName: "10-unreachable")
        XCTAssertTrue(show("autoBackup.chooseAgain").exists, "the fix button")
        XCTAssertFalse(id("autoBackup.changeFolder").exists, "one fix at a time (S-N8)")
        XCTAssertTrue(id("autoBackup.lastBackup").label.contains("Last good backup: yesterday"))
        state("noSpace", contains: "Not enough space on this iPhone for today's backup (it needs 340 MB and 1 GB left free). "
              + "Your earlier backups are kept.", snapName: "11-no-space")
        state("verifyFailed", contains: "Today's backup didn't check out, so it isn't counted. Your earlier backups are kept. "
              + "The app will try again.", snapName: "12-verify-failed")
        state("interrupted", contains: "The last backup didn't finish. The app will try again next time you use it.",
              snapName: "13-interrupted")
    }

    func testGoodStatesAndUploadLines() {
        state("success", contains: "Last backup: today", snapName: "20-success-no-upload-words")
        XCTAssertFalse(id("autoBackup.lastBackup").label.contains("iCloud"), "keys don't report → no upload words")
        XCTAssertFalse(id("autoBackup.lastBackup").label.contains("upload"))
        state("waitingToUpload", contains: "Saved on this iPhone, waiting to upload", snapName: "21-waiting")
        state("uploaded", contains: "Uploaded to iCloud", snapName: "22-uploaded")
        state("notUploaded", contains: "Your latest backups haven't reached iCloud yet. iCloud storage may be full.",
              snapName: "23-not-uploaded-2-days")
        state("upToDate", contains: "Up to date · last backup", snapName: "24-up-to-date")
        XCTAssertTrue(id("autoBackup.lastBackup").label.contains("Nothing changed since."))
    }

    func testRunningNewerBackupUnreadableAndNewerSettings() {
        launch(autoBackupFolder: folder.path, autoBackupOutcome: "running")
        openSettings()
        waitLabel(show("autoBackup.running"), contains: "Backing up… 120 of 412 receipt photos")
        XCTAssertFalse(id("autoBackup.backUpNow").isEnabled, "Back up now disabled while running")
        snap("30-running")

        state("newerBackup", contains: "Last backup:", snapName: "31-newer-backup")
        // Restore… opens the existing Restore flow; this state's folder isn't really there → the calm alert.
        show("autoBackup.restoreNewer").tap()
        wait(app.alerts["Can't restore this backup"])
        snap("31b-restore-newer-alert")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(id("autoBackup.newerBackup").label.hasPrefix("A newer backup from"), id("autoBackup.newerBackup").label)

        launch(autoBackupFolder: folder.path, autoBackupOutcome: "unreadable")
        openSettings()
        let line = show("autoBackup.unreadable")
        XCTAssertTrue(line.label.hasPrefix("1 receipt photo couldn't be read and isn't in the backup: "), line.label)
        XCTAssertTrue(line.label.hasSuffix(" · Costco."), line.label)
        snap("32-unreadable")

        launch(autoBackupFolder: folder.path, autoBackupOutcome: "newerSettings")
        openSettings()
        XCTAssertEqual(show("autoBackup.newerSettings").label, "Automatic backup was set up by a newer version of My Private Tally.")
        XCTAssertFalse(id("autoBackup.toggle").exists, "nothing to turn on: nothing runs, nothing is rewritten")
        snap("33-newer-settings")
    }

    // MARK: AB-14: the Dashboard's calm line

    func testDashboardLineOnlyWhenItMatters() {
        launch(autoBackupFolder: folder.path, autoBackupOutcome: "stale")
        let line = wait(id("dashboard.autoBackupLine"))
        XCTAssertTrue(line.label.hasPrefix("No backup since "), line.label)
        XCTAssertTrue(line.label.hasSuffix("Tap to see why."), line.label)
        snap("40-dashboard-line")
        line.tap()
        wait(app.navigationBars["Settings"])
        // Opened scrolled to Automatic Backup (S-N9): the row is on screen without scrolling.
        let last = wait(id("autoBackup.lastBackup"))
        let shown = expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: last)
        wait(for: [shown], timeout: 5)
        waitLabel(last, contains: "didn't finish")
        snap("41-dashboard-line-opens-settings")

        launch(autoBackupFolder: folder.path, autoBackupOutcome: "upToDate")
        wait(app.navigationBars["Dashboard"])
        XCTAssertFalse(id("dashboard.autoBackupLine").waitForExistence(timeout: 2), "up to date → no line")
        launch()
        wait(app.navigationBars["Dashboard"])
        XCTAssertFalse(id("dashboard.autoBackupLine").waitForExistence(timeout: 2), "off → no line")
    }

    /// Import / Export → Backup footer says the automatic backup's state.
    func testImportExportFooterLine() {
        launch(autoBackupFolder: folder.path, autoBackupOutcome: "success")
        tab("More").tap()
        wait(topList.buttons["Import / Export"]).tap()
        let footer = id("importExport.backupFooter")
        scrollListTo(footer)
        waitLabel(footer, contains: "Automatic backup: last today")
        launch()
        tab("More").tap()
        wait(topList.buttons["Import / Export"]).tap()
        let off = id("importExport.backupFooter")
        scrollListTo(off)
        waitLabel(off, contains: "Automatic backup is off — turn it on in Settings.")
    }

    // MARK: Accessibility XL and Dark (screenshots)

    func testSettingsSectionAtAccessibilityXL() {
        launch(contentSize: "UICTContentSizeCategoryAccessibilityXL", autoBackupFolder: folder.path, autoBackupOutcome: "waitingToUpload")
        openSettings()
        let last = show("autoBackup.lastBackup")
        XCTAssertTrue(last.label.contains("Saved on this iPhone, waiting to upload"))
        snap("50-ax-xl-last-backup")
        scrollListTo(id("autoBackup.backUpNow"))
        snap("51-ax-xl-back-up-now")
        launch(contentSize: "UICTContentSizeCategoryAccessibilityXL", autoBackupFolder: folder.path, autoBackupOutcome: "noSpace")
        openSettings()
        show("autoBackup.lastBackup")
        snap("52-ax-xl-no-space")
        launch(contentSize: "UICTContentSizeCategoryAccessibilityXL", autoBackupFolder: folder.path)
        openSettings()
        flip(show("autoBackup.toggle"))
        wait(id("autoBackup.chooseTitle"))
        snap("53-ax-xl-choose-sheet")
    }

    func testSettingsSectionInDark() {
        launch(autoBackupFolder: folder.path, autoBackupOutcome: "folderUnreachable")
        openSettings()
        wait(id("settings.appearance")).tap()
        wait(app.buttons["Dark"]).tap()
        show("autoBackup.lastBackup")
        snap("60-dark-unreachable")
        scrollListTo(id("autoBackup.backUpNow"))
        snap("61-dark-back-up-now")
    }
}
