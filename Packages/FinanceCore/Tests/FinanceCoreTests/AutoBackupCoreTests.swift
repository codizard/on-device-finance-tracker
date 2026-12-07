import XCTest
@testable import FinanceCore

/// Automatic backup AB1 (AUTO_BACKUP.md): the rules that need no file system. Fixed clock and time
/// zone everywhere — nothing here depends on today's date.
final class AutoBackupCoreTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Los_Angeles")!
    /// 2026-11-03 09:14 local (17:14 UTC).
    private let now = Date(timeIntervalSince1970: 1_793_726_040)
    private let id = "A1B2C3D4-0000-4000-8000-000000000001"

    private func status(lastResultDay: String? = nil, resultFolder: String? = "F1", folder: String = "F1",
                        good: AutoBackupStatus.Good? = nil) -> AutoBackupStatus {
        AutoBackupStatus(installId: id, folder: .init(choiceId: folder, displayName: "Backups", path: "/b", location: nil),
                         lastGood: good, lastResultDay: lastResultDay, lastResultFolderId: resultFolder)
    }

    private func good(hash: String = "h1", folderId: String = "F1", sequence: Int = 3, at: Date? = nil) -> AutoBackupStatus.Good {
        .init(at: at ?? now.addingTimeInterval(-86_400), folderName: "FinanceTrackerBackup-2026-11-02-0900-a1b2", folderId: folderId,
              sequence: sequence, runId: "R", contentHash: hash, sizeBytes: 10, transactions: 1, receipts: 0, unreadable: [])
    }

    // MARK: AutoBackupDue (AB-5, D-2, B12)

    func testDueRule() {
        func due(_ s: AutoBackupStatus?, enabled: Bool = true, store: Bool = true, gate: Bool = false,
                 unlocked: Bool = true, running: Bool = false, at: Date? = nil) -> Bool {
            AutoBackupRules.isDue(enabled: enabled, storeOpened: store, gateHeld: gate, protectedDataAvailable: unlocked,
                                  running: running, status: s, now: at ?? now, timeZone: tz)
        }
        // Done today (good or up to date) for this folder → not due; not today → due.
        XCTAssertFalse(due(status(lastResultDay: "2026-11-03")))
        XCTAssertTrue(due(status(lastResultDay: "2026-11-02")))
        XCTAssertTrue(due(nil), "never ran")
        // Today's result was for another folder → due there (B12).
        XCTAssertTrue(due(status(lastResultDay: "2026-11-03", resultFolder: "F0", folder: "F1")))
        // The local day decides: 23:59 the same day → not due; 00:01 the next → due.
        let lateSameDay = now.addingTimeInterval(14 * 3600 + 45 * 60)
        XCTAssertFalse(due(status(lastResultDay: "2026-11-03"), at: lateSameDay))
        XCTAssertTrue(due(status(lastResultDay: "2026-11-03"), at: lateSameDay.addingTimeInterval(120)))
        // Off, no store (GR-13), a data operation, locked, already running → never.
        XCTAssertFalse(due(nil, enabled: false))
        XCTAssertFalse(due(nil, store: false))
        XCTAssertFalse(due(nil, gate: true))
        XCTAssertFalse(due(nil, unlocked: false))
        XCTAssertFalse(due(nil, running: true))
    }

    func testUpToDateNeedsTheSameHashFolderAndAPassingLastFolder() {
        let s = status(good: good())
        XCTAssertTrue(AutoBackupRules.isUpToDate(contentHash: "h1", status: s, lastFolderPasses: true))
        XCTAssertFalse(AutoBackupRules.isUpToDate(contentHash: "h2", status: s, lastFolderPasses: true), "data changed")
        XCTAssertFalse(AutoBackupRules.isUpToDate(contentHash: "h1", status: s, lastFolderPasses: false),
                       "last folder gone or a size changed")
        XCTAssertFalse(AutoBackupRules.isUpToDate(contentHash: "h1", status: status(folder: "F2", good: good()), lastFolderPasses: true),
                       "another folder chosen")
        XCTAssertFalse(AutoBackupRules.isUpToDate(contentHash: "h1", status: status(), lastFolderPasses: true), "no good backup")
    }

    func testBackgroundEstimate() {
        // 40 MB at 8 MB/s written and read back = 10 s + 5 s margin.
        XCTAssertEqual(AutoBackupRules.estimatedSeconds(bytes: 40_000_000, throughput: 8_000_000), 15, accuracy: 0.001)
        XCTAssertTrue(AutoBackupRules.fitsInBackground(bytes: 40_000_000, throughput: 8_000_000, remaining: 15))
        XCTAssertFalse(AutoBackupRules.fitsInBackground(bytes: 40_000_000, throughput: 8_000_000, remaining: 14.9))
        XCTAssertFalse(AutoBackupRules.fitsInBackground(bytes: 1, throughput: nil, remaining: .infinity),
                       "an unknown remaining time is not time")
        XCTAssertEqual(AutoBackupRules.estimatedSeconds(bytes: 0, throughput: nil), 5)
    }

    // MARK: Space floor (AB-18, B10)

    func testSpaceFloorBoundary() {
        let gb: Int64 = 1_000_000_000
        // 100 GB phone: floor = 10 GB. A 5 GB backup needs 6 GB; after it 10 GB must stay free.
        let fits = AutoBackupRules.space(estimatedBytes: 5 * gb, availableBytes: 15 * gb, capacityBytes: 100 * gb)
        XCTAssertTrue(fits.fits)
        XCTAssertEqual(fits.neededBytes, 6 * gb)
        XCTAssertEqual(fits.floorBytes, 10 * gb)
        XCTAssertFalse(AutoBackupRules.space(estimatedBytes: 5 * gb, availableBytes: 15 * gb - 1, capacityBytes: 100 * gb).fits)
        // Small phone: the 1 GB minimum.
        XCTAssertEqual(AutoBackupRules.space(estimatedBytes: 1, availableBytes: 0, capacityBytes: 5 * gb).floorBytes, gb)
        XCTAssertTrue(AutoBackupRules.space(estimatedBytes: 340_000_000, availableBytes: 1_340_000_000, capacityBytes: 5 * gb).fits)
        XCTAssertFalse(AutoBackupRules.space(estimatedBytes: 340_000_000, availableBytes: 1_339_999_999, capacityBytes: 5 * gb).fits)
        // ×1.2 must fit even when the floor is met.
        XCTAssertFalse(AutoBackupRules.space(estimatedBytes: 100, availableBytes: 119, capacityBytes: 0).fits)
    }

    // MARK: Lineage (AB-32, B6)

    func testLineageSequenceAndConflicts() {
        let own = [AutoBackupRules.OwnFolder(sequence: 3, runId: "R3"), .init(sequence: 2, runId: "R2")]
        var s = status(good: good(sequence: 3))
        s.lastSequence = 3
        // sequence = max(own, stored) + 1.
        XCTAssertEqual(AutoBackupRules.lineage(own: own, status: s, installId: id), .init(conflict: false, nextSequence: 4))
        s.lastSequence = 7
        XCTAssertEqual(AutoBackupRules.lineage(own: own, status: s, installId: id).nextSequence, 8)
        s.lastSequence = 3
        // An own folder newer than lastGood that isn't this device's pending run → new lineage.
        let newer = own + [.init(sequence: 4, runId: "R4")]
        XCTAssertTrue(AutoBackupRules.lineage(own: newer, status: s, installId: id).conflict)
        // …unless it is the pending run (killed after the rename): not a conflict.
        s.pendingRun = .init(runId: "R4", sequence: 4, folderName: "x", contentHash: "h", at: now)
        XCTAssertEqual(AutoBackupRules.lineage(own: newer, status: s, installId: id), .init(conflict: false, nextSequence: 5))
        // Own folders but no status (or a status of another lineage) → new lineage.
        XCTAssertTrue(AutoBackupRules.lineage(own: own, status: nil, installId: id).conflict)
        var other = s
        other.installId = "OTHER"
        XCTAssertTrue(AutoBackupRules.lineage(own: own, status: other, installId: id).conflict)
        // No own folders, no status → sequence 1.
        XCTAssertEqual(AutoBackupRules.lineage(own: [], status: nil, installId: id), .init(conflict: false, nextSequence: 1))
    }

    func testNewerBackupNotice() {
        let a = AutoBackupStatus.Newer(folderName: "A", createdAt: now.addingTimeInterval(-3600))
        let b = AutoBackupStatus.Newer(folderName: "B", createdAt: now.addingTimeInterval(-60))
        XCTAssertEqual(AutoBackupRules.newerBackup(candidates: [a, b], reference: now.addingTimeInterval(-7200)), b)
        XCTAssertNil(AutoBackupRules.newerBackup(candidates: [a, b], reference: now))
        XCTAssertEqual(AutoBackupRules.newerBackup(candidates: [a], reference: nil), a)
        XCTAssertNil(AutoBackupRules.newerBackup(candidates: [], reference: nil))
    }

    // MARK: Upload (AB-28, B10) and location (AB-3)

    func testUploadStateNeedsEveryFileToReportUploaded() {
        let up = AutoBackupRules.UploadReport(isUploaded: true, isUploading: false)
        let waiting = AutoBackupRules.UploadReport(isUploaded: false, isUploading: true)
        let notUploading = AutoBackupRules.UploadReport(isUploaded: false, isUploading: false)
        let silent = AutoBackupRules.UploadReport(isUploaded: nil, isUploading: nil)
        XCTAssertEqual(AutoBackupRules.uploadState([up, up]), .uploaded)
        XCTAssertEqual(AutoBackupRules.uploadState([up, waiting]), .waiting)
        XCTAssertEqual(AutoBackupRules.uploadState([notUploading]), .waiting, "not uploading is not uploaded")
        XCTAssertEqual(AutoBackupRules.uploadState([up, silent]), .unknown, "one file without a report → no claim")
        XCTAssertEqual(AutoBackupRules.uploadState([]), .unknown)
        XCTAssertNil(AutoBackupText.uploadLine(.unknown))
        XCTAssertEqual(AutoBackupText.uploadLine(.uploaded), "Uploaded to iCloud")
        XCTAssertEqual(AutoBackupText.uploadLine(.waiting), "Saved on this iPhone, waiting to upload")
    }

    func testLocationFromResourceValues() {
        func loc(_ ubiq: Bool? = nil, shared: Bool? = nil, removable: Bool? = nil, local: Bool? = nil, path: String = "/p") -> AutoBackupLocation? {
            AutoBackupRules.location(.init(isUbiquitous: ubiq, isShared: shared, volumeIsRemovable: removable, volumeIsLocal: local, path: path))
        }
        XCTAssertEqual(loc(true), .iCloudDrive)
        XCTAssertEqual(loc(path: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/Backups"), .iCloudDrive)
        XCTAssertEqual(loc(true, shared: true), .sharedFolder)
        XCTAssertEqual(loc(removable: true), .removableOrServer)
        XCTAssertEqual(loc(local: false), .removableOrServer)
        XCTAssertEqual(loc(path: "/private/var/mobile/Containers/Shared/AppGroup/X/File Provider Storage/Backups"), .onThisPhone)
        XCTAssertNil(loc(false, shared: false, removable: false, local: true, path: "/tmp/x"), "unknown → no claim")
        XCTAssertNil(AutoBackupText.locationFooter(nil))
        XCTAssertEqual(AutoBackupText.locationFooter(.onThisPhone),
                       "This folder is on this iPhone. It protects you from app problems, not from losing the phone. "
                       + "Choose a folder in iCloud Drive for that.")
    }

    // MARK: References (AB-GR-16 core part)

    /// Every one of the 12 reference kinds (G-N3): one missing target each → dangling of exactly that
    /// kind; broken only when the store has the target.
    func testDanglingAndBrokenReferences() {
        let account = Account(name: "Checking", type: .checking)
        let category = FinanceCore.Category(name: "Food", symbolName: "x", colorHex: "#000000", sortOrder: 0)
        let rule = RecurringRule(name: "R", amount: 1, type: .expense, accountId: account.id, frequency: .monthly, startDate: now,
                                 mode: .remind, isActive: true)
        let value = Valuation(accountId: account.id, date: now, value: 1)
        let base = BackupDocument(accounts: [account], categories: [category], recurringRules: [rule], valuations: [value])
        let gone = UUID()
        typealias Case = (kind: String, apply: (inout BackupDocument) -> Void, storeKind: WritableKeyPath<AutoBackupRules.StoreIds, Set<UUID>>)
        let cases: [Case] = [
            ("transaction.accountId", { $0.transactions = [Transaction(date: self.now, amount: 1, type: .expense, accountId: gone)] }, \.accounts),
            ("transaction.toAccountId", { $0.transactions = [Transaction(date: self.now, amount: 1, type: .transfer, accountId: account.id, toAccountId: gone)] }, \.accounts),
            ("transaction.categoryId", { $0.transactions = [Transaction(date: self.now, amount: 1, type: .expense, categoryId: gone, accountId: account.id)] }, \.categories),
            ("transaction.recurringRuleId", { $0.transactions = [Transaction(date: self.now, amount: 1, type: .expense, accountId: account.id, recurringRuleId: gone)] }, \.rules),
            ("category.parentId", { $0.categories.append(FinanceCore.Category(name: "Child", parentId: gone, symbolName: "x", colorHex: "#000000", sortOrder: 1)) }, \.categories),
            ("rule.accountId", { $0.recurringRules[0].accountId = gone }, \.accounts),
            ("rule.toAccountId", { $0.recurringRules[0].toAccountId = gone }, \.accounts),
            ("rule.categoryId", { $0.recurringRules[0].categoryId = gone }, \.categories),
            ("budget.categoryId", { $0.budgets = [Budget(categoryId: gone, monthlyLimit: 1)] }, \.categories),
            ("valuation.accountId", { $0.valuations[0].accountId = gone }, \.accounts),
            ("holding.valuationId", { $0.holdings = [Holding(valuationId: gone, accountId: account.id, value: 1)] }, \.valuations),
            ("holding.accountId", { $0.holdings = [Holding(valuationId: value.id, accountId: gone, value: 1)] }, \.accounts),
        ]
        XCTAssertEqual(cases.count, 12)
        XCTAssertEqual(AutoBackupRules.danglingReferences(in: base), [:], "the base resolves")
        let empty = AutoBackupRules.StoreIds(accounts: [account.id], categories: [category.id], rules: [rule.id], valuations: [value.id])
        for c in cases {
            var document = base
            c.apply(&document)
            XCTAssertEqual(AutoBackupRules.danglingReferences(in: document), [c.kind: [gone]], c.kind)
            XCTAssertEqual(AutoBackupRules.brokenReferences(in: document, store: empty), [:], "\(c.kind): already dangling in the store")
            var store = empty
            store[keyPath: c.storeKind].insert(gone)
            XCTAssertEqual(AutoBackupRules.brokenReferences(in: document, store: store), [c.kind: [gone]], "\(c.kind): broken only in the backup")
        }
    }

    func testBackOffAfterAFailedRun() {
        var s = status(lastResultDay: "2026-11-02")
        s.lastAttempt = .init(at: now.addingTimeInterval(-3600), outcome: .verifyFailed)
        func due(_ at: Date) -> Bool {
            AutoBackupRules.isDue(enabled: true, storeOpened: true, gateHeld: false, protectedDataAvailable: true, running: false,
                                  status: s, now: at, timeZone: tz)
        }
        XCTAssertFalse(due(now), "1 h after a verify failure: wait")
        XCTAssertTrue(due(now.addingTimeInterval(2 * 3600)), "3 h after: try again")
        s.lastAttempt = .init(at: now.addingTimeInterval(-60), outcome: .interrupted)
        XCTAssertFalse(due(now))
        s.lastAttempt = .init(at: now.addingTimeInterval(-60), outcome: .folderUnreachable)
        XCTAssertTrue(due(now), "can't reach: tried again at once (that check writes nothing)")
    }

    func testRejectedRunsAreNeverALineageConflict() {
        var s = status(good: good(sequence: 3))
        s.lastSequence = 4
        s.rejectedRunIds = ["R4"]
        let own = [AutoBackupRules.OwnFolder(sequence: 3, runId: "R3"), .init(sequence: 4, runId: "R4")]
        XCTAssertEqual(AutoBackupRules.lineage(own: own, status: s, installId: id), .init(conflict: false, nextSequence: 5))
        s.rejectedRunIds = []
        XCTAssertTrue(AutoBackupRules.lineage(own: own, status: s, installId: id).conflict)
    }

    func testListingOfAnyManifestVersion() {
        let newer = #"{"format":"financetracker.autobackup","version":9,"files":[{"path":"backup.json","size":12,"x":1}],"other":true}"#
        XCTAssertEqual(AutoBackupInfo.listing(Data(newer.utf8)), [.init(path: "backup.json", size: 12, sha256: "")])
        XCTAssertNil(AutoBackupInfo.listing(Data(#"{"format":"other","files":[]}"#.utf8)))
        XCTAssertNil(AutoBackupInfo.listing(Data("{".utf8)))
    }

    // MARK: Names (N5, B1)

    func testFolderNamesAndTempNames() {
        XCTAssertEqual(AutoBackupNames.folderName(createdAt: now, timeZone: tz, installId: id), "FinanceTrackerBackup-2026-11-03-0914-a1b2")
        XCTAssertEqual(AutoBackupNames.withSuffix("N", 1), "N")
        XCTAssertEqual(AutoBackupNames.withSuffix("N", 2), "N-2")
        XCTAssertTrue(AutoBackupNames.isFinalName("FinanceTrackerBackup-2026-11-03-0914-a1b2"))
        XCTAssertTrue(AutoBackupNames.isFinalName("FinanceTrackerBackup-2026-11-03-0914-a1b2-2"))
        XCTAssertEqual(AutoBackupNames.tagInFinalName("FinanceTrackerBackup-2026-11-03-0914-a1b2-3"), "a1b2")
        for name in ["FinanceTrackerBackup-2026-11-03", "FinanceTrackerBackup-2026-11-03-0914-A1B2",
                     "FinanceTrackerBackup-2026-11-03-0914-a1b2 copy", "x FinanceTrackerBackup-2026-11-03-0914-a1b2"] {
            XCTAssertFalse(AutoBackupNames.isFinalName(name), name)
        }
        let run = "0F0E0D0C-0000-4000-8000-000000000002"
        XCTAssertEqual(AutoBackupNames.runId(fromTempName: AutoBackupNames.tempName(runId: run)), run)
        XCTAssertNil(AutoBackupNames.runId(fromTempName: ".FinanceTrackerBackup-inprogress-mine"))
        XCTAssertNil(AutoBackupNames.runId(fromTempName: "FinanceTrackerBackup-inprogress-\(run)"))
        XCTAssertTrue(AutoBackupNames.isRunFileName("finance-transactions-2026-11-03.csv"))
        XCTAssertTrue(AutoBackupNames.isRunFileName("inprogress.json"))
        XCTAssertFalse(AutoBackupNames.isRunFileName("notes.txt"))
        XCTAssertFalse(AutoBackupNames.isRunFileName("finance-transactions-2026-11-03.csv.bak"))
        // The balances CSV and the Excel workbook (XLSX1) are run files too.
        XCTAssertTrue(AutoBackupNames.isRunFileName("finance-balances-2026-11-03.csv"))
        XCTAssertTrue(AutoBackupNames.isRunFileName(AutoBackupNames.workbookName(day: "2026-11-03")))
        XCTAssertEqual(AutoBackupNames.workbookName(day: "2026-11-03"), "finance-2026-11-03.xlsx")
        XCTAssertFalse(AutoBackupNames.isRunFileName("finance-2026-11-03.xlsx.tmp"))
        XCTAssertFalse(AutoBackupNames.isRunFileName("budget-2026-11-03.xlsx"))
        XCTAssertEqual(AutoBackupNames.dayKey(now, timeZone: tz), "2026-11-03")
    }

    // MARK: Copy (AB-13, AB-14, AB-28, AB-36)

    func testOutcomeCopySaysWhatIsSafeFirst() {
        let text = AutoBackupText(now: now, locale: Locale(identifier: "en_US"), timeZone: tz)
        // ICU puts a narrow no-break space before AM/PM.
        func n(_ s: String?) -> String? { s?.replacingOccurrences(of: "\u{202F}", with: " ") }
        var s = status(good: good(at: now.addingTimeInterval(-3600)))
        s.folder?.displayName = "My Private Tally Backups"
        func line(_ outcome: AutoBackupOutcome, needed: Int64? = nil, floor: Int64? = nil) -> String {
            s.lastAttempt = .init(at: now, outcome: outcome, neededBytes: needed, floorBytes: floor)
            return n(text.lastBackupLine(s))!
        }
        XCTAssertEqual(line(.success), "Last backup: today 8:14 AM · My Private Tally Backups")
        XCTAssertEqual(line(.upToDate), "Up to date · last backup today 8:14 AM. Nothing changed since.")
        XCTAssertEqual(line(.folderUnreachable), "Can't reach the backup folder. Your earlier backups are kept. Choose the folder again.")
        XCTAssertEqual(line(.noSpace, needed: 340_000_000, floor: 1_000_000_000),
                       "Not enough space on this iPhone for today's backup (it needs 340 MB and 1 GB left free). Your earlier backups are kept.")
        XCTAssertEqual(line(.verifyFailed),
                       "Today's backup didn't check out, so it isn't counted. Your earlier backups are kept. The app will try again.")
        XCTAssertEqual(line(.interrupted), "The last backup didn't finish. The app will try again next time you use it.")
        XCTAssertEqual(n(text.lastGoodLine(s)), "Last good backup: today 8:14 AM")
        XCTAssertEqual(n(text.when(now.addingTimeInterval(-86_400))), "yesterday 9:14 AM")
        // Oct 30 was still daylight time (PDT ended Nov 1): the same instant reads an hour later.
        XCTAssertEqual(n(text.when(now.addingTimeInterval(-4 * 86_400))), "Oct 30, 10:14 AM")
        XCTAssertEqual(AutoBackupText.running(done: 120, total: 412), "Backing up… 120 of 412 receipt photos")
        XCTAssertEqual(AutoBackupText.backedUp(transactions: 1204, receipts: 37), "Backed up · 1,204 transactions, 37 receipt photos")
        XCTAssertEqual(AutoBackupText.backedUp(transactions: 1, receipts: 1), "Backed up · 1 transaction, 1 receipt photo")
        XCTAssertEqual(text.newerBackupLine(.init(folderName: "x", createdAt: now.addingTimeInterval(-86_400))),
                       "A newer backup from Nov 2 is in this folder.")
        let oct12 = now.addingTimeInterval(-22 * 86_400)
        XCTAssertEqual(text.unreadableLine([(oct12, "Costco")]), "1 receipt photo couldn't be read and isn't in the backup: Oct 12 · Costco.")
        XCTAssertEqual(text.unreadableLine(Array(repeating: (oct12, "Costco"), count: 8)),
                       "8 receipt photos couldn't be read and aren't in the backup: Oct 12 · Costco, Oct 12 · Costco, "
                       + "Oct 12 · Costco, Oct 12 · Costco, Oct 12 · Costco and 3 more.")
        XCTAssertNil(text.unreadableLine([]))
        XCTAssertEqual(text.dashboardLine(status(good: good(at: now.addingTimeInterval(-4 * 86_400)))), "No backup since Oct 30. Tap to see why.")
        XCTAssertEqual(text.importExportLine(enabled: false, status: nil), "Automatic backup is off — turn it on in Settings.")
        XCTAssertEqual(n(text.importExportLine(enabled: true, status: s)), "Automatic backup: last today 8:14 AM.")
        XCTAssertEqual(AutoBackupText.keepForever, "To keep a backup forever, rename it or move it out of this folder.")
        XCTAssertEqual(AutoBackupText.privacyStaysDetail(enabled: true), "Stored on this iPhone, and backed up to the folder you chose.")
        XCTAssertEqual(AutoBackupText.privacyStaysDetail(enabled: false), "Your data and receipts are stored only on this device.")
        XCTAssertEqual(AutoBackupText.privacyNetworkDetail(enabled: true, location: .iCloudDrive),
                       "The app never connects to the internet. iOS uploads the files you keep in iCloud Drive.")
        XCTAssertEqual(AutoBackupText.privacyNetworkDetail(enabled: true, location: .onThisPhone), "The app never connects to the internet.")
    }

    func testDashboardLineAndUploadWarning() {
        func attempt(_ o: AutoBackupOutcome) -> AutoBackupStatus.Attempt { .init(at: now, outcome: o) }
        var s = status(good: good(at: now.addingTimeInterval(-4 * 86_400)))
        s.lastAttempt = attempt(.interrupted)
        XCTAssertTrue(AutoBackupRules.showsDashboardLine(enabled: true, status: s, now: now), "4 days, last attempt failed")
        XCTAssertFalse(AutoBackupRules.showsDashboardLine(enabled: false, status: s, now: now), "off → none")
        s.lastAttempt = attempt(.upToDate)
        XCTAssertFalse(AutoBackupRules.showsDashboardLine(enabled: true, status: s, now: now), "up to date → none")
        s.lastGood = good(at: now.addingTimeInterval(-2 * 86_400))
        s.lastAttempt = attempt(.verifyFailed)
        XCTAssertFalse(AutoBackupRules.showsDashboardLine(enabled: true, status: s, now: now), "2 days → not yet")
        s.lastAttempt = attempt(.folderUnreachable)
        XCTAssertTrue(AutoBackupRules.showsDashboardLine(enabled: true, status: s, now: now), "folder must be chosen again")
        s.folder?.location = AutoBackupLocation.removableOrServer.rawValue
        XCTAssertFalse(AutoBackupRules.showsDashboardLine(enabled: true, status: s, now: now), "a drive not plugged in: the 3-day rule")
        s.lastGood = good(at: now.addingTimeInterval(-3 * 86_400))
        XCTAssertTrue(AutoBackupRules.showsDashboardLine(enabled: true, status: s, now: now))
        // Never a good one: counted from when it was turned on.
        var fresh = status()
        fresh.enabledAt = now.addingTimeInterval(-3 * 86_400)
        fresh.lastAttempt = attempt(.interrupted)
        XCTAssertTrue(AutoBackupRules.showsDashboardLine(enabled: true, status: fresh, now: now))

        var u = status(good: good(at: now.addingTimeInterval(-2 * 86_400)))
        u.upload = .init(state: .waiting, checkedAt: now, folderName: u.lastGood!.folderName)
        XCTAssertTrue(AutoBackupRules.notUploaded(status: u, now: now, days: 2))
        XCTAssertFalse(AutoBackupRules.notUploaded(status: u, now: now, days: 3))
        u.upload = .init(state: .unknown, checkedAt: now, folderName: u.lastGood!.folderName)
        XCTAssertFalse(AutoBackupRules.notUploaded(status: u, now: now, days: 2), "no report → no claim either way")
    }
}
