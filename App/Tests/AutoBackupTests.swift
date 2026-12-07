import XCTest
import SwiftData
import Security
import FinanceCore
@testable import FinanceTracker

/// Automatic backup AB1 (docs/requirements/AUTO_BACKUP.md §7–§8; GUARDRAILS.md GR-18). The AB-GR
/// tests are required by name in verify.sh. Temp folders are the destinations; the clock is fixed.
@MainActor
final class AutoBackupTests: XCTestCase {
    private var fx: AutoBackupFixture!
    private var extra: [AutoBackupFixture] = []

    override func setUpWithError() throws {
        fx = try AutoBackupFixture()
    }

    override func tearDownWithError() throws {
        fx?.cleanUp()
        extra.forEach { $0.cleanUp() }
        extra.removeAll()
        Money.setPreferredCurrencyCode(nil)
    }

    private func newFixture(onDisk: Bool = false) throws -> AutoBackupFixture {
        let f = try AutoBackupFixture(onDisk: onDisk)
        extra.append(f)
        return f
    }

    /// Flips one byte in the middle of a file, keeping its size.
    private func flipByte(_ url: URL) throws {
        var data = try Data(contentsOf: url)
        data[data.count / 2] ^= 0xFF
        try data.write(to: url)
    }

    private func onlyFolder(_ f: AutoBackupFixture, file: StaticString = #filePath, line: UInt = #line) throws -> URL {
        let folders = f.finalFolders
        XCTAssertEqual(folders.count, 1, "one final folder: \(folders)", file: file, line: line)
        return f.dest.appendingPathComponent(try XCTUnwrap(folders.first, file: file, line: line))
    }

    // MARK: - AB-GR-1: reads only

    /// Every record type + receipts, on an on-disk store: after a good run, a verify failure and an
    /// abort, every record, every store file, every receipt file and the standard defaults are as
    /// before; the only keys written are the feature's own (in its suite).
    func testRunChangesNothingButItsOwnKeys() throws {
        let f = try newFixture(onDisk: true)
        try f.populate(receiptCount: 3)
        try SampleDataService.load(context: f.context, now: AutoBackupFixture.start)
        try f.turnOn()
        let records = try StoreSnapshot.take(f.context)
        let storeFolder = f.storeURL!.deletingLastPathComponent()
        func storeFiles() -> [String: Data] {
            // -shm is SQLite's shared-memory index (rebuilt by any reader); the store and its WAL are the data.
            AutoBackupFixture.tree(storeFolder).filter { !$0.key.hasSuffix("-shm") }
        }
        let files = storeFiles()
        let receiptFiles = AutoBackupFixture.tree(f.receipts)
        let standard = UserDefaults.standard.dictionaryRepresentation() as NSDictionary

        func assertUnchanged(_ when: String) throws {
            XCTAssertEqual(try StoreSnapshot.take(ModelContext(f.container)), records, "records after \(when)")
            XCTAssertEqual(storeFiles(), files, "store files after \(when)")
            XCTAssertEqual(AutoBackupFixture.tree(f.receipts), receiptFiles, "receipt files after \(when)")
            XCTAssertEqual(UserDefaults.standard.dictionaryRepresentation() as NSDictionary, standard, "standard defaults after \(when)")
            let own = Set(f.defaults.dictionaryRepresentation().keys).intersection(
                [AutoBackupService.enabledKey, AutoBackupService.bookmarkKey, AutoBackupService.statusKey, "unrelated"])
            XCTAssertEqual(own, [AutoBackupService.enabledKey, AutoBackupService.bookmarkKey, AutoBackupService.statusKey])
            XCTAssertFalse(f.context.hasChanges, "no pending change in the main context after \(when)")
        }

        XCTAssertEqual(f.run().outcome, .success)
        try assertUnchanged("a good run")

        f.clock = f.clock.addingTimeInterval(86_400)
        try f.writeReceipt("x.txt", Data([1]))   // not referenced: never copied, never touched
        let addedFile = AutoBackupFixture.tree(f.receipts)
        // A change so the next run writes again, then a verify failure.
        let account = try XCTUnwrap(try f.context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" })
        f.context.insert(TransactionRecord(FinanceCore.Transaction(date: AutoBackupFixture.start, amount: 1, type: .expense,
                                                                   accountId: account.id)))
        try f.context.save()
        let records2 = try StoreSnapshot.take(f.context)
        let files2 = storeFiles()
        f.hooks.beforeVerify = { temp in try? self.flipByte(temp.appendingPathComponent(AutoBackupNames.backupFileName)) }
        XCTAssertEqual(f.run().outcome, .verifyFailed)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(f.container)), records2)
        XCTAssertEqual(storeFiles(), files2)
        XCTAssertEqual(AutoBackupFixture.tree(f.receipts), addedFile)

        // An abort half-way (the run is cancelled before a receipt).
        let cancellation = AutoBackupCancellation()
        f.hooks.beforeVerify = nil
        f.hooks.beforeFile = { path in if path.hasPrefix("receipts/") { cancellation.cancel(.user) } }
        XCTAssertEqual(f.run(cancellation: cancellation).outcome, .interrupted)
        XCTAssertEqual(try StoreSnapshot.take(ModelContext(f.container)), records2)
        XCTAssertEqual(storeFiles(), files2)
        XCTAssertEqual(AutoBackupFixture.tree(f.receipts), addedFile)
    }

    /// N1: the build is insert-free — a store with no settings row still has none after a run (and
    /// after the manual export's build too).
    func testStoreWithoutSettingsRowStaysWithout() throws {
        try fx.populate(settingsRow: false)
        try fx.turnOn()
        XCTAssertEqual(try fx.context.fetchCount(FetchDescriptor<AppSettingsRecord>()), 0)
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(try ModelContext(fx.container).fetchCount(FetchDescriptor<AppSettingsRecord>()), 0)
        _ = try BackupService.makeDocument(context: fx.context)
        XCTAssertFalse(fx.context.hasChanges, "the manual build inserts nothing either")
        XCTAssertEqual(try fx.context.fetchCount(FetchDescriptor<AppSettingsRecord>()), 0)
        // The backup carries the defaults a new row would have.
        let folder = try onlyFolder(fx)
        let document = try BackupCodec.decode(Data(contentsOf: folder.appendingPathComponent("backup.json")))
        XCTAssertEqual(document.settings[BackupService.SettingsKey.currencyCode], Money.defaultCurrencyCode)
        XCTAssertEqual(document.settings[BackupService.SettingsKey.partnerName], "")
    }

    // MARK: - AB-GR-2: never overwrites

    func testNeverOverwritesExistingFolders() throws {
        try fx.populate()
        try fx.turnOn()
        let id = try XCTUnwrap(try fx.ids.current() ?? fx.ids.addNext())
        let name = AutoBackupNames.folderName(createdAt: fx.clock, timeZone: AutoBackupFixture.timeZone, installId: id)
        // Today's name and its "-2" already exist (another copy, the user's), plus a manual backup.
        for existing in [name, name + "-2", "FinanceTrackerBackup-2026-11-02"] {
            let folder = fx.dest.appendingPathComponent(existing)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("mine \(existing)".utf8).write(to: folder.appendingPathComponent("backup.json"))
        }
        let before = fx.destTree
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.status?.lastGood?.folderName, name + "-3")
        let after = fx.destTree
        for (path, bytes) in before { XCTAssertEqual(after[path], bytes, "\(path) unchanged") }
        // Every file a run writes is created new: an existing file is never written over.
        let probe = fx.root.appendingPathComponent("probe")
        try Data([1]).write(to: probe)
        XCTAssertThrowsError(try BackupService.writeNew(Data([2]), to: probe))
        XCTAssertEqual(try Data(contentsOf: probe), Data([1]))
        XCTAssertThrowsError(try BackupService.copyStreaming(from: probe, to: probe))
        XCTAssertEqual(try Data(contentsOf: probe), Data([1]))
        // The rename refuses an existing target (never replaces).
        let a = fx.root.appendingPathComponent("A"), b = fx.root.appendingPathComponent("B")
        for url in [a, b] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try Data([7]).write(to: b.appendingPathComponent("keep"))
        XCTAssertFalse(AutoBackupService.Runner.rename(a, to: b))
        XCTAssertEqual(try Data(contentsOf: b.appendingPathComponent("keep")), Data([7]))
    }

    // MARK: - AB-GR-3: never reported good unless verified

    func testOnlyVerifiedBackupsAreReportedGood() throws {
        let names = try fx.populate(receiptCount: 2)
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let good = try XCTUnwrap(fx.status?.lastGood)
        let earlier = fx.destTree

        var n = 0
        func failingRun(_ label: String, expect: AutoBackupOutcome = .verifyFailed, _ hook: @escaping (URL) -> Void) throws {
            n += 1
            fx.clock = AutoBackupFixture.start.addingTimeInterval(Double(n) * 86_400)
            // A change, so every run writes anew.
            let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first)
            fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: Decimal(n), type: .expense,
                                                                        accountId: account.id)))
            try fx.context.save()
            fx.hooks.beforeVerify = hook
            XCTAssertEqual(fx.run().outcome, expect, label)
            XCTAssertEqual(fx.status?.lastGood, good, "\(label): lastGood kept")
            XCTAssertEqual(fx.finalFolders, [good.folderName], "\(label): nothing new counted")
            let now = fx.destTree
            for (path, bytes) in earlier { XCTAssertEqual(now[path], bytes, "\(label): \(path) of the earlier backup") }
        }
        try failingRun("byte changed") { temp in try? self.flipByte(temp.appendingPathComponent("receipts/\(names[0])")) }
        try failingRun("truncated JSON") { temp in
            let url = temp.appendingPathComponent("backup.json")
            let data = try! Data(contentsOf: url)
            try! data.prefix(data.count / 2).write(to: url)
        }
        try failingRun("CSV changed") { temp in
            let csv = try! FileManager.default.contentsOfDirectory(atPath: temp.path).first { $0.hasPrefix("finance-transactions") }!
            try? self.flipByte(temp.appendingPathComponent(csv))
        }
        try failingRun("Restore read fails: a receipt gone") { temp in
            try? FileManager.default.removeItem(at: temp.appendingPathComponent("receipts/\(names[1])"))
        }
        try failingRun("an extra file") { temp in try? Data([1]).write(to: temp.appendingPathComponent("extra.txt")) }
        let cancellation = AutoBackupCancellation()
        n += 1
        fx.clock = AutoBackupFixture.start.addingTimeInterval(Double(n) * 86_400)
        fx.hooks.beforeVerify = { _ in cancellation.cancel(.user) }
        XCTAssertEqual(fx.run(cancellation: cancellation).outcome, .interrupted, "abort before the rename")
        XCTAssertEqual(fx.status?.lastGood, good)
        XCTAssertEqual(fx.finalFolders, [good.folderName])

        // The verify itself: a count off, a document that isn't the snapshot, a broken reference.
        fx.hooks = .init()
        n += 1
        fx.clock = AutoBackupFixture.start.addingTimeInterval(Double(n) * 86_400)
        var captured: (temp: URL, snapshot: AutoBackupService.Snapshot)?
        fx.hooks.beforeVerify = { temp in
            captured = (temp, try! AutoBackupService.snapshot(container: self.fx.container, env: self.fx.env, createdAt: self.fx.clock))
        }
        let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first)
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: 99, type: .expense, accountId: account.id)))
        try fx.context.save()
        XCTAssertEqual(fx.run().outcome, .success)
        let folder = fx.dest.appendingPathComponent(try XCTUnwrap(fx.status?.lastGood?.folderName))
        let info = try XCTUnwrap(fx.info(folder.lastPathComponent))
        var snapshot = try XCTUnwrap(captured?.snapshot)
        snapshot.json = try BackupCodec.encode(BackupCodec.decode(Data(contentsOf: folder.appendingPathComponent("backup.json"))))
        XCTAssertTrue(try AutoBackupService.Runner.verifyContents(folder, info: info, snapshot: snapshot, expectedMissing: []),
                      "the folder as written verifies")
        var countOff = snapshot
        countOff.expected.transactions += 1
        XCTAssertFalse(try AutoBackupService.Runner.verifyContents(folder, info: info, snapshot: countOff, expectedMissing: []), "count off")
        var otherDocument = snapshot
        var changedDocument = snapshot.document
        changedDocument.transactions.removeLast()
        otherDocument.json = try BackupCodec.encode(changedDocument)
        XCTAssertFalse(try AutoBackupService.Runner.verifyContents(folder, info: info, snapshot: otherDocument, expectedMissing: []),
                       "decoded document ≠ snapshot")
        XCTAssertFalse(try AutoBackupService.Runner.verifyContents(folder, info: info, snapshot: snapshot, expectedMissing: ["x.jpg"]),
                       "the Restore read's missing photos must be the expected ones")
    }

    // MARK: - AB-GR-4: every automatic backup restores

    func testEveryAutomaticBackupRestores() throws {
        let names = try fx.populate(receiptCount: 3)
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let folder = try onlyFolder(fx)
        // CSVs, the claim and the manifest are in the folder and don't disturb Restore.
        let top = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        XCTAssertTrue(top.isSuperset(of: ["backup.json", "receipts", "inprogress.json", "backup-info.json",
                                          "finance-transactions-2026-11-03.csv", "finance-values-2026-11-03.csv",
                                          "finance-balances-2026-11-03.csv", "finance-holdings-2026-11-03.csv",
                                          "finance-2026-11-03.xlsx"]), "\(top)")
        let package = try BackupService.readBackup(at: folder)
        XCTAssertEqual(package.receiptCount, 3)
        XCTAssertTrue(package.missingReceipts.isEmpty)
        let target = try newFixture()
        try BackupService.restore(package, context: target.context, receiptsDirectory: target.receipts)
        XCTAssertEqual(try AutoBackupFixture.canonical(BackupService.makeDocument(context: target.context)),
                       try AutoBackupFixture.canonical(BackupService.makeDocument(context: fx.context)), "the same StoreSnapshot")
        for name in names {
            XCTAssertEqual(try Data(contentsOf: target.receipts.appendingPathComponent(name)),
                           try Data(contentsOf: fx.receipts.appendingPathComponent(name)), "receipt \(name) byte-identical")
        }
    }

    /// XLSX1: Restore never reads the workbook — `backup.json` is the source. The same folder restores to
    /// the same store with the workbook, with it replaced by bytes that aren't a workbook (same size, so
    /// the manifest's check passes), and as an older folder without it (file and manifest entry gone).
    func testRestoreIgnoresTheWorkbook() throws {
        try fx.populate(receiptCount: 2)
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let folder = try onlyFolder(fx)
        let workbook = folder.appendingPathComponent("finance-2026-11-03.xlsx")
        let size = try Data(contentsOf: workbook).count
        XCTAssertGreaterThan(size, 0)
        let expected = try AutoBackupFixture.canonical(BackupService.makeDocument(context: fx.context))
        func restored(_ folder: URL) throws -> Data {
            let target = try newFixture()
            try BackupService.restore(try BackupService.readBackup(at: folder), context: target.context,
                                      receiptsDirectory: target.receipts)
            return try AutoBackupFixture.canonical(BackupService.makeDocument(context: target.context))
        }
        XCTAssertEqual(try restored(folder), expected, "with the workbook")

        let garbled = fx.dest.appendingPathComponent("garbled")
        try FileManager.default.copyItem(at: folder, to: garbled)
        try Data(repeating: 0x2A, count: size).write(to: garbled.appendingPathComponent("finance-2026-11-03.xlsx"))
        XCTAssertEqual(try restored(garbled), expected, "its bytes are never read")

        let older = fx.dest.appendingPathComponent("older")
        try FileManager.default.copyItem(at: folder, to: older)
        try FileManager.default.removeItem(at: older.appendingPathComponent("finance-2026-11-03.xlsx"))
        var info = try XCTUnwrap(fx.info(folder.lastPathComponent))
        XCTAssertTrue(info.files.contains { $0.path == "finance-2026-11-03.xlsx" }, "listed like the CSVs")
        info.files.removeAll { $0.path == "finance-2026-11-03.xlsx" }
        try info.encoded().write(to: older.appendingPathComponent(AutoBackupNames.infoFileName))
        XCTAssertEqual(try restored(older), expected, "a folder from before XLSX1 restores the same")

        // Listed but missing is an incomplete folder, like a missing CSV (never restored half).
        let missing = fx.dest.appendingPathComponent("missing")
        try FileManager.default.copyItem(at: folder, to: missing)
        try FileManager.default.removeItem(at: missing.appendingPathComponent("finance-2026-11-03.xlsx"))
        XCTAssertThrowsError(try BackupService.readBackup(at: missing))
    }

    /// AB-GR-4 / AB-6: the automatic `backup.json` is byte-identical to the manual backup's for the same
    /// store and time.
    func testAutomaticJSONEqualsManualJSON() throws {
        try fx.populate()
        try SampleDataService.load(context: fx.context, now: AutoBackupFixture.start)
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let automatic = try Data(contentsOf: try onlyFolder(fx).appendingPathComponent("backup.json"))
        let manual = try BackupService.makeBackupContents(context: fx.context, now: AutoBackupFixture.start).backupJSON
        XCTAssertEqual(automatic, manual)
    }

    // MARK: - AB-GR-5: no silent loss of receipts

    func testLockedDeviceInterrupts() throws {
        try fx.populate(receiptCount: 2)
        try fx.turnOn()
        fx.unlocked = false
        XCTAssertEqual(fx.run().outcome, .interrupted, "locked at the start")
        XCTAssertTrue(fx.destTree.isEmpty, "nothing written")
        // Locked during the run: the photo read fails while protected data is unavailable.
        fx.unlocked = true
        fx.hooks.receiptReadError = { _ in
            self.fx.unlocked = false
            return CocoaError(.fileReadNoPermission)
        }
        XCTAssertEqual(fx.run().outcome, .interrupted, "locked during the run")
        XCTAssertTrue(fx.finalFolders.isEmpty, "never a backup with fewer photos")
        XCTAssertNil(fx.status?.lastGood)
        XCTAssertEqual(fx.status?.unreadableRuns ?? [:], [:], "a locked read is not damage")
        fx.unlocked = true
        fx.hooks = .init()
        XCTAssertEqual(fx.run().outcome, .success, "next time it works")
        XCTAssertEqual(fx.status?.lastGood?.receipts, 2)
    }

    /// G-N5 / S-N3: a permission error (a locked photo) and a failure on the WRITE side (the
    /// destination full, a provider error) end the run "didn't finish" and are never counted as damage.
    func testPermissionAndWriteFailuresAreNeverDamage() throws {
        let names = try fx.populate(receiptCount: 2)
        try fx.turnOn()
        for error in [CocoaError(.fileReadNoPermission) as Error, NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)),
                      NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))] {
            fx.hooks.receiptReadError = { $0 == names[0] ? error : nil }
            let result = fx.run()
            XCTAssertEqual(result.outcome, .interrupted)
            XCTAssertEqual(result.detail, "locked")
            XCTAssertEqual(fx.status?.unreadableRuns ?? [:], [:], "\(error)")
        }
        fx.hooks = .init()
        fx.hooks.receiptWriteError = { $0 == names[1] ? CocoaError(.fileWriteOutOfSpace) : nil }
        for _ in 0..<2 {
            let result = fx.run()
            XCTAssertEqual(result.outcome, .interrupted)
            XCTAssertTrue(result.detail?.hasPrefix("writing receipts/") ?? false, result.detail ?? "")
            XCTAssertEqual(fx.status?.unreadableRuns ?? [:], [:], "a full destination is not a damaged photo")
        }
        XCTAssertTrue(fx.finalFolders.isEmpty)
        fx.hooks = .init()
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.status?.lastGood?.receipts, 2)
    }

    /// S-N2: verify (and the streaming read inside it) stops between files when the run must stop:
    /// interrupted, never "didn't check out".
    func testVerifyStopsBetweenFilesWhenTheRunMustStop() throws {
        try fx.populate(receiptCount: 3)
        try fx.turnOn()
        var captured: (URL, AutoBackupService.Snapshot)?
        fx.hooks.beforeVerify = { temp in
            captured = (temp, try! AutoBackupService.snapshot(container: self.fx.container, env: self.fx.env, createdAt: self.fx.clock))
        }
        XCTAssertEqual(fx.run().outcome, .success)
        let folder = fx.dest.appendingPathComponent(try XCTUnwrap(fx.status?.lastGood?.folderName))
        let info = try XCTUnwrap(fx.info(folder.lastPathComponent))
        var calls = 0
        let stop = { calls += 1; if calls == 3 { throw AutoBackupService.Stop.interrupted("expired") } }
        XCTAssertThrowsError(try AutoBackupService.Runner.verify(temp: folder, info: info, snapshot: try XCTUnwrap(captured?.1),
                                                                 expectedMissing: [], checkContinue: stop)) { error in
            guard case AutoBackupService.Stop.interrupted? = error as? AutoBackupService.Stop else { return XCTFail("\(error)") }
        }
        XCTAssertGreaterThanOrEqual(calls, 3)
        XCTAssertThrowsError(try BackupService.readBackupContents(folder: folder, checkContinue: { throw CancellationError() }))
    }

    /// G-N1 (probe P4): a folder chosen while a run goes is kept — the run merges only its own fields.
    func testChooseDuringARunIsKept() throws {
        try fx.populate(receiptCount: 1)
        try fx.turnOn()
        let other = fx.root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let env = fx.env
        var once = false
        fx.hooks.beforeFile = { _ in
            guard !once else { return }
            once = true
            _ = try? AutoBackupService.choose(folder: other, env: env)
        }
        _ = fx.run()
        XCTAssertEqual(fx.status?.folder?.path, AutoBackupService.comparablePath(other), "the newly chosen folder is kept")
        XCTAssertNil(fx.status?.lastResultDay, "the old folder's result doesn't count for the new one")
        fx.hooks = .init()
        fx.clock = fx.clock.addingTimeInterval(86_400)
        XCTAssertEqual(fx.run().outcome, .success, "the next run reaches the chosen folder")
        XCTAssertEqual(AutoBackupFixture.tree(other).keys.filter { $0.hasSuffix("backup-info.json") }.count, 1)
    }

    func testUnreadableReceiptIsListedOnTheSecondRun() throws {
        let names = try fx.populate(receiptCount: 3)
        try fx.turnOn()
        let damaged = names[1]
        fx.hooks.receiptReadError = { $0 == damaged ? CocoaError(.fileReadCorruptFile) : nil }
        XCTAssertEqual(fx.run().outcome, .interrupted, "run 1: the backup isn't written")
        XCTAssertTrue(fx.finalFolders.isEmpty)
        XCTAssertEqual(fx.status?.unreadableRuns, [damaged: 1])
        XCTAssertEqual(fx.run().outcome, .success, "run 2: written anyway")
        let folder = try onlyFolder(fx)
        let info = try XCTUnwrap(fx.info(folder.lastPathComponent))
        XCTAssertEqual(info.unreadable, [damaged])
        XCTAssertEqual(info.counts.receipts, 2)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("receipts").path)),
                       Set(names).subtracting([damaged]))
        XCTAssertEqual(fx.status?.lastGood?.unreadable, [damaged], "Settings names it")
        // Restore of that backup warns about exactly that photo.
        XCTAssertEqual(try BackupService.readBackup(at: folder).missingReceipts, [damaged])
        // Readable again → the next backup has it and the count is gone.
        fx.hooks = .init()
        fx.clock = fx.clock.addingTimeInterval(86_400)
        try fx.writeReceipt("touch", Data([1]))
        let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first)
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: 2, type: .expense, accountId: account.id)))
        try fx.context.save()
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.status?.lastGood?.unreadable, [])
        XCTAssertEqual(fx.status?.unreadableRuns, [:])
    }

    // MARK: - AB-GR-8: the data-operation gate

    func testRestoreCancelsARunningBackup() throws {
        try fx.populate(receiptCount: 3)
        try fx.turnOn()
        // What gets restored: another store's backup.
        let other = try newFixture()
        let otherNames = try other.populate(receiptCount: 1)
        let otherDocument = try BackupService.makeDocument(context: other.context, now: AutoBackupFixture.start)
        let package = BackupService.BackupPackage(document: otherDocument,
                                                  receipts: [otherNames[0]: try Data(contentsOf: other.receipts.appendingPathComponent(otherNames[0]))],
                                                  missingReceipts: [])
        var restored = false
        fx.hooks.beforeFile = { path in
            guard path.hasPrefix("receipts/"), !restored else { return }
            restored = true
            try? BackupService.restore(package, context: self.fx.context, receiptsDirectory: self.fx.receipts)
        }
        let result = fx.run()
        XCTAssertEqual(result.outcome, .interrupted)
        XCTAssertEqual(result.detail, "cancelled: dataOperation", "stopped BY the restore, not by a side effect of it")
        XCTAssertTrue(restored)
        XCTAssertTrue(fx.finalFolders.isEmpty, "a cancelled run leaves only its temp folder")
        XCTAssertNil(fx.status?.lastGood, "never good")
        XCTAssertFalse(DataOperationGate.shared.isHeld)
        // The restore's result is the same as the restore alone.
        let alone = try newFixture()
        try BackupService.restore(package, context: alone.context, receiptsDirectory: alone.receipts)
        XCTAssertEqual(try AutoBackupFixture.canonical(BackupService.makeDocument(context: ModelContext(fx.container))),
                       try AutoBackupFixture.canonical(BackupService.makeDocument(context: alone.context)))
        XCTAssertEqual(AutoBackupFixture.tree(fx.receipts), AutoBackupFixture.tree(alone.receipts))
    }

    func testBackupNeverStartsWhileTheGateIsHeld() throws {
        try fx.populate()
        try fx.turnOn()
        let statusBefore = fx.defaults.data(forKey: AutoBackupService.statusKey)
        let hold = DataOperationGate.shared.begin()
        XCTAssertNil(fx.run().outcome, "not started")
        XCTAssertNil(AutoBackupService.runIfDue(container: fx.container, env: fx.env), "never due while held")
        XCTAssertTrue(fx.destTree.isEmpty)
        XCTAssertEqual(fx.defaults.data(forKey: AutoBackupService.statusKey), statusBefore, "nothing recorded")
        hold.end()
        XCTAssertEqual(fx.run().outcome, .success)
        // Every data operation holds it: import apply, undo, values / positions apply, clear sample data,
        // restore, erase (static: each begins the shared gate).
        for (file, count) in [("ImportService", 2), ("BackupService", 2), ("ValuesImportService", 1),
                              ("PositionsImportService", 1), ("SampleDataService", 1)] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../Sources/Services/\(file).swift").standardizedFileURL
            let source = try String(contentsOf: url, encoding: .utf8)
            XCTAssertEqual(source.components(separatedBy: "DataOperationGate.shared.begin()").count - 1, count, file)
        }
    }

    // MARK: - AB-GR-9: pinned, never rewritten

    func testNewerStatusIsNotRewritten() throws {
        try fx.populate()
        try fx.turnOn()
        let newer = Data(#"{"version":2,"future":true}"#.utf8)
        fx.defaults.set(newer, forKey: AutoBackupService.statusKey)
        let bookmark = fx.defaults.data(forKey: AutoBackupService.bookmarkKey)
        let result = fx.run()
        XCTAssertNil(result.outcome)
        XCTAssertTrue(result.newerSettings)
        XCTAssertNil(AutoBackupService.runIfDue(container: fx.container, env: fx.env))
        AutoBackupService.setEnabled(false, env: fx.env)
        _ = try? AutoBackupService.choose(folder: fx.root, env: fx.env)
        AutoBackupService.refreshUpload(env: fx.env)
        XCTAssertEqual(fx.defaults.data(forKey: AutoBackupService.statusKey), newer, "never rewritten")
        XCTAssertEqual(fx.defaults.data(forKey: AutoBackupService.bookmarkKey), bookmark)
        XCTAssertTrue(fx.defaults.bool(forKey: AutoBackupService.enabledKey), "the toggle is left alone too")
        XCTAssertTrue(fx.destTree.isEmpty, "nothing runs")
        XCTAssertEqual(AutoBackupText.newerSettings, "Automatic backup was set up by a newer version of My Private Tally.")
    }

    /// Restore and Erase leave the feature's keys (and the device's install id) as they are.
    func testRestoreAndEraseKeepAutoBackupSettings() throws {
        let keys = [AutoBackupService.enabledKey, AutoBackupService.bookmarkKey, AutoBackupService.statusKey]
        let standard = UserDefaults.standard
        let saved = keys.map { standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { standard.set(value, forKey: key) } }
        standard.set(true, forKey: AutoBackupService.enabledKey)
        standard.set(Data([1, 2, 3]), forKey: AutoBackupService.bookmarkKey)
        standard.set(Data(#"{"version":1}"#.utf8), forKey: AutoBackupService.statusKey)
        let before = keys.map { standard.object(forKey: $0) as? NSObject }

        try fx.populate()
        let document = try BackupService.makeDocument(context: fx.context, now: AutoBackupFixture.start)
        let target = try newFixture()
        try BackupService.restore(BackupService.BackupPackage(document: document, receipts: [:], missingReceipts: []),
                                  context: target.context, receiptsDirectory: target.receipts)
        XCTAssertEqual(keys.map { standard.object(forKey: $0) as? NSObject }, before, "after a restore")
        try BackupService.eraseAllData(context: target.context)
        XCTAssertEqual(keys.map { standard.object(forKey: $0) as? NSObject }, before, "after an erase")
        try? BackupService.replaceReceipts(with: [:])
    }

    // MARK: - AB-GR-10: never without an opened store

    func testNoRunWithoutAnOpenedStore() throws {
        try fx.populate()
        try fx.turnOn()
        let status = fx.defaults.data(forKey: AutoBackupService.statusKey)
        XCTAssertNil(AutoBackupService.runIfDue(container: nil, env: fx.env))
        XCTAssertTrue(fx.destTree.isEmpty)
        XCTAssertEqual(fx.defaults.data(forKey: AutoBackupService.statusKey), status)
        XCTAssertFalse(AutoBackupRules.isDue(enabled: true, storeOpened: false, gateHeld: false, protectedDataAvailable: true,
                                             running: false, status: nil, now: fx.clock, timeZone: AutoBackupFixture.timeZone))
        // With the store, the same call runs (it was only the store).
        XCTAssertEqual(AutoBackupService.runIfDue(container: fx.container, env: fx.env)?.outcome, .success)
    }

    // MARK: - AB-GR-12: nothing left in the sandbox

    func testRunLeavesTheSandboxUnchanged() throws {
        try fx.populate(receiptCount: 3)
        try fx.turnOn()
        let fileManager = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let places = [home.appendingPathComponent("Documents"), home.appendingPathComponent("tmp"),
                      home.appendingPathComponent("Library/Caches"), home.appendingPathComponent("Library/Application Support")]
        func listing() -> [String: Int] {
            var out: [String: Int] = [:]
            for place in places {
                guard let walker = fileManager.enumerator(at: place, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
                for case let url as URL in walker {
                    let path = url.standardizedFileURL.path
                    // The test's own folders (destination, its receipts) and system caches aren't the run's.
                    if path.contains("AutoBackupTests-") || path.contains("/Library/Caches/com.apple") { continue }
                    out[path] = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
                }
            }
            return out
        }
        let before = listing()
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(listing(), before, "no staged copy of a receipt or of backup.json anywhere in the sandbox")
        XCTAssertEqual(fx.status?.lastGood?.receipts, 3)
    }

    // MARK: - AB-GR-16: snapshot consistency

    func testSaveDuringSnapshotIsRetried() throws {
        try fx.populate()
        try fx.turnOn()
        let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" })
        var saves = 0
        let late = UUID()
        fx.hooks.afterSnapshot = {
            guard saves == 0 else { return }
            saves += 1
            self.fx.context.insert(TransactionRecord(FinanceCore.Transaction(id: late, date: AutoBackupFixture.start, amount: 3,
                                                                             type: .expense, accountId: account.id)))
            try? self.fx.context.save()
        }
        XCTAssertEqual(fx.run().outcome, .success)
        let document = try BackupCodec.decode(Data(contentsOf: try onlyFolder(fx).appendingPathComponent("backup.json")))
        XCTAssertTrue(document.transactions.contains { $0.id == late }, "the final backup is the state after the save")
        XCTAssertEqual(try AutoBackupFixture.canonical(document),
                       try AutoBackupFixture.canonical(BackupService.makeDocument(context: fx.context)))

        // A save during every attempt → interrupted after 3, nothing counted.
        let f = try newFixture()
        try f.populate()
        try f.turnOn()
        let acc = try XCTUnwrap(try f.context.fetch(FetchDescriptor<AccountRecord>()).first)
        var attempts = 0
        f.hooks.afterSnapshot = {
            attempts += 1
            f.context.insert(TransactionRecord(FinanceCore.Transaction(date: AutoBackupFixture.start, amount: 1, type: .expense,
                                                                       accountId: acc.id)))
            try? f.context.save()
        }
        XCTAssertEqual(f.run().outcome, .interrupted)
        XCTAssertEqual(attempts, AutoBackupService.maxSnapshotAttempts)
        XCTAssertTrue(f.finalFolders.isEmpty)
        // A save while the receipts are copied is caught too (the counter is read again after them).
        let g = try newFixture()
        try g.populate(receiptCount: 2)
        try g.turnOn()
        let accG = try XCTUnwrap(try g.context.fetch(FetchDescriptor<AccountRecord>()).first)
        var duringCopy = 0
        g.hooks.beforeFile = { path in
            guard path.hasPrefix("receipts/"), duringCopy == 0 else { return }
            duringCopy += 1
            g.context.insert(TransactionRecord(FinanceCore.Transaction(date: AutoBackupFixture.start, amount: 4, type: .expense,
                                                                       accountId: accG.id)))
            try? g.context.save()
        }
        XCTAssertEqual(g.run().outcome, .success)
        XCTAssertEqual(try BackupCodec.decode(Data(contentsOf: try onlyFolder(g).appendingPathComponent("backup.json"))).transactions.count,
                       try g.context.fetchCount(FetchDescriptor<TransactionRecord>()))
    }

    func testEveryReferenceResolvesOrWasAlreadyDangling() throws {
        try fx.populate()
        // A transaction pointing at a category deleted long ago (dangling in the store already).
        let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" })
        let gone = UUID()
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: AutoBackupFixture.start, amount: 4, type: .expense,
                                                                    categoryId: gone, accountId: account.id)))
        try fx.context.save()
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.info(try onlyFolder(fx).lastPathComponent)?.counts.danglingReferences, ["transaction.categoryId": 1])

        // A reference broken only in the document: a user holding on a SAMPLE value (the value is left
        // out of the backup, the holding kept) → verifyFailed.
        let f = try newFixture()
        try f.populate()
        let brokerage = try XCTUnwrap(try f.context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Brokerage" })
        let sampleValue = ValuationRecord(Valuation(accountId: brokerage.id, date: AutoBackupFixture.start, value: 5))
        sampleValue.isSample = true
        f.context.insert(sampleValue)
        f.context.insert(HoldingRecord(Holding(valuationId: sampleValue.id, accountId: brokerage.id, symbol: "X", value: 5)))
        try f.context.save()
        try f.turnOn()
        XCTAssertEqual(f.run().outcome, .verifyFailed)
        XCTAssertNil(f.status?.lastGood)
        XCTAssertTrue(f.finalFolders.isEmpty)
    }

    // MARK: - AB-GR-17: lineage

    /// Writes a folder that LOOKS like an own backup of `installId` (a manifest only).
    private func fakeOwnFolder(_ f: AutoBackupFixture, installId: String, sequence: Int, createdAt: Date) throws -> String {
        let name = AutoBackupNames.folderName(createdAt: createdAt, timeZone: AutoBackupFixture.timeZone, installId: installId)
        let folder = f.dest.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let info = AutoBackupInfo(installId: installId, runId: UUID().uuidString, sequence: sequence, folderName: name,
                                  createdAt: createdAt, reason: .daily, appVersion: "x", backupSchemaVersion: 5,
                                  counts: .init(), unreadable: [], files: [])
        try info.encoded().write(to: folder.appendingPathComponent(AutoBackupNames.infoFileName))
        return name
    }

    func testNewerOwnFolderStartsANewLineage() throws {
        try fx.populate()
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let first = try XCTUnwrap(try fx.ids.current())
        XCTAssertEqual(fx.status?.lastGood?.sequence, 1)
        // A folder of the same id with a higher sequence that this device didn't write (a cloned id).
        let clone = try fakeOwnFolder(fx, installId: first, sequence: 7, createdAt: fx.clock.addingTimeInterval(3600))
        let before = fx.destTree
        fx.clock = fx.clock.addingTimeInterval(86_400)
        try fx.writeReceipt("unrelated", Data([1]))
        let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first)
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: 1, type: .expense, accountId: account.id)))
        try fx.context.save()
        XCTAssertEqual(fx.run().outcome, .success)
        let second = try XCTUnwrap(try fx.ids.current())
        XCTAssertNotEqual(second, first, "a new install id (a Keychain add)")
        XCTAssertEqual(fx.ids.ids, [first, second], "add-only: the old id is still there")
        let good = try XCTUnwrap(fx.status?.lastGood)
        XCTAssertEqual(good.sequence, 1, "the new lineage starts at 1")
        XCTAssertEqual(AutoBackupNames.tagInFinalName(good.folderName), AutoBackupNames.tag(of: second))
        XCTAssertEqual(fx.info(good.folderName)?.installId, second)
        let after = fx.destTree
        for (path, bytes) in before { XCTAssertEqual(after[path], bytes, "old lineage kept: \(path)") }
        XCTAssertTrue(fx.finalFolders.contains(clone))
        // Sequence = max(own folders, stored) + 1 in the current lineage.
        fx.clock = fx.clock.addingTimeInterval(86_400)
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: 2, type: .expense, accountId: account.id)))
        try fx.context.save()
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.status?.lastGood?.sequence, 2)
    }

    func testOwnFoldersWithoutStatusStartANewLineage() throws {
        try fx.populate()
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let first = try XCTUnwrap(try fx.ids.current())
        let firstFolder = try XCTUnwrap(fx.status?.lastGood?.folderName)
        // A reinstall: the defaults are gone, the Keychain id stays (this-device-only items survive).
        let bookmark = fx.defaults.data(forKey: AutoBackupService.bookmarkKey)
        fx.defaults.removeObject(forKey: AutoBackupService.statusKey)
        fx.defaults.removeObject(forKey: AutoBackupService.bookmarkKey)
        try fx.turnOn()
        XCTAssertNotNil(bookmark)
        fx.clock = fx.clock.addingTimeInterval(86_400)
        XCTAssertEqual(fx.run().outcome, .success)
        let second = try XCTUnwrap(try fx.ids.current())
        XCTAssertNotEqual(second, first)
        XCTAssertNotEqual(fx.status?.lastGood?.folderName, firstFolder)
        XCTAssertEqual(fx.status?.lastGood?.sequence, 1)
        XCTAssertNotNil(fx.info(firstFolder), "the earlier lineage's folder is kept")
    }

    func testNewerBackupNoticeIsShown() throws {
        try fx.populate()
        try fx.turnOn()
        // Another phone's backup, written after the newest change in this data.
        let other = try fakeOwnFolder(fx, installId: "FFFF0000-0000-4000-8000-000000000009", sequence: 40,
                                      createdAt: Date(timeIntervalSince1970: 1_790_000_000 + 20 * 86_400))
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.status?.newerBackup?.folderName, other)
        let text = AutoBackupText(now: fx.clock, locale: Locale(identifier: "en_US"), timeZone: AutoBackupFixture.timeZone)
        XCTAssertEqual(text.newerBackupLine(try XCTUnwrap(fx.status?.newerBackup)), "A newer backup from Oct 11 is in this folder.")
        // An older one of another phone is no notice.
        let f = try newFixture()
        try f.populate()
        try f.turnOn()
        _ = try fakeOwnFolder(f, installId: "FFFF0000-0000-4000-8000-000000000009", sequence: 3,
                              createdAt: Date(timeIntervalSince1970: 1_780_000_000))
        XCTAssertEqual(f.run().outcome, .success)
        XCTAssertNil(f.status?.newerBackup)
    }

    func testKilledAfterRenameIsFullyReverified() throws {
        let names = try fx.populate(receiptCount: 2)
        try fx.turnOn()
        fx.hooks.afterRename = { false }
        _ = fx.run()
        let killed = try XCTUnwrap(fx.status?.pendingRun?.folderName)
        XCTAssertNil(fx.status?.lastGood, "not recorded")
        XCTAssertEqual(fx.finalFolders, [killed])
        // One receipt byte changed in the renamed folder (same size): not accepted.
        try flipByte(fx.dest.appendingPathComponent(killed).appendingPathComponent("receipts/\(names[0])"))
        fx.hooks = .init()
        fx.clock = fx.clock.addingTimeInterval(600)
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertNotEqual(fx.status?.lastGood?.folderName, killed, "the killed run's folder isn't counted")
        XCTAssertNil(fx.status?.pendingRun)
        XCTAssertEqual(fx.finalFolders.count, 2, "it is kept (listed, not counted)")
        XCTAssertEqual(fx.status?.rejectedRunIds, [fx.info(killed)?.runId ?? "?"], "recorded as this device's rejected run")
        // Later runs never take it for another device's newer backup (no new lineage).
        let idBefore = try fx.ids.current()
        fx.clock = fx.clock.addingTimeInterval(86_400)
        let acc = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first)
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: 1, type: .expense, accountId: acc.id)))
        try fx.context.save()
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(try fx.ids.current(), idBefore)

        // Untouched, the killed run's folder is accepted after the full re-check (and is up to date).
        let f = try newFixture()
        try f.populate(receiptCount: 2)
        try f.turnOn()
        f.hooks.afterRename = { false }
        _ = f.run()
        let pending = try XCTUnwrap(f.status?.pendingRun?.folderName)
        f.hooks = .init()
        f.clock = f.clock.addingTimeInterval(600)
        XCTAssertEqual(f.run().outcome, .upToDate)
        XCTAssertEqual(f.status?.lastGood?.folderName, pending)
        XCTAssertEqual(f.finalFolders, [pending])
    }

    // MARK: - AB-GR-18 (fast part): the manifest's hash is of the source bytes

    /// A fault on the write path (the bytes written differ from the bytes read, after they were
    /// hashed) is caught because the manifest holds the hash of the SOURCE bytes as read; hashing the
    /// written copy would hide it.
    func testManifestHashIsOfTheSourceBytes() throws {
        let names = try fx.populate(receiptCount: 2)
        try fx.turnOn()
        fx.hooks.writeTransform = { path, data in
            guard path == "receipts/\(names[1])" else { return data }
            var changed = data
            changed[0] ^= 0x01
            return changed
        }
        XCTAssertEqual(fx.run().outcome, .verifyFailed)
        XCTAssertNil(fx.status?.lastGood)
        // The hash recorded for a copied file is the source's.
        let source = fx.receipts.appendingPathComponent(names[0])
        let target = fx.root.appendingPathComponent("copy.jpg")
        let copied = try BackupService.copyStreaming(from: source, to: target) { var d = $0; d[0] ^= 1; return d }
        XCTAssertEqual(copied.sha256, try BackupService.sha256(of: source).0)
        XCTAssertNotEqual(copied.sha256, try BackupService.sha256(of: target).0)
    }

    // MARK: - AB-GR-19: space floor, honest upload state

    func testSpaceFloor() throws {
        try fx.populate(receiptCount: 2)
        try fx.turnOn()
        let snapshot = try AutoBackupService.snapshot(container: fx.container, env: fx.env, createdAt: fx.clock)
        let estimated = snapshot.estimatedBytes
        let total: Int64 = 64 * AutoBackupFixture.gb
        let floor: Int64 = 6_400_000_000   // 10 % of 64 GB > 1 GB
        // One byte under: noSpace with both sizes, nothing written.
        fx.capacity = (estimated + floor - 1, total)
        XCTAssertEqual(fx.run().outcome, .noSpace)
        XCTAssertEqual(fx.status?.lastAttempt?.floorBytes, floor)
        XCTAssertEqual(fx.status?.lastAttempt?.neededBytes, estimated + (estimated + 4) / 5)
        XCTAssertTrue(fx.destTree.isEmpty)
        // Exactly the floor left: it fits.
        fx.capacity = (estimated + floor, total)
        XCTAssertEqual(fx.run().outcome, .success)

        // G-B2: a destination that doesn't report its capacity → this iPhone's own volume decides…
        let f = try newFixture()
        try f.populate(receiptCount: 1)
        try f.turnOn()
        let appVolume = f.env.appVolume
        f.capacityFor = { url in url == appVolume ? (0, total) : nil }
        XCTAssertEqual(f.run().outcome, .noSpace, "the app volume is full")
        XCTAssertTrue(f.finalFolders.isEmpty)
        f.capacityFor = { url in url == appVolume ? (500 * AutoBackupFixture.gb, 1000 * AutoBackupFixture.gb) : nil }
        XCTAssertEqual(f.run().outcome, .success)
        // …and when nothing reports, nothing is written blind.
        let g = try newFixture()
        try g.populate(receiptCount: 1)
        try g.turnOn()
        g.capacity = nil
        XCTAssertEqual(g.run().outcome, .noSpace)
        XCTAssertTrue(g.destTree.isEmpty, "written blind: never")
    }

    func testNoUploadClaimWithoutReport() throws {
        try fx.populate()
        try fx.turnOn()
        // Keys don't report (a local folder): no upload words at all.
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.status?.upload?.state, .unknown)
        XCTAssertNil(AutoBackupText.uploadLine(fx.status?.upload?.state))
        // Reporting, still uploading → waiting; "is uploading" is never "uploaded".
        fx.upload = { _ in .init(isUploaded: false, isUploading: true) }
        AutoBackupService.refreshUpload(env: fx.env)
        XCTAssertEqual(fx.status?.upload?.state, .waiting)
        XCTAssertEqual(AutoBackupText.uploadLine(.waiting), "Saved on this iPhone, waiting to upload")
        // One file not reporting → no claim.
        var calls = 0
        fx.upload = { _ in calls += 1; return calls == 2 ? .init(isUploaded: nil, isUploading: nil) : .init(isUploaded: true, isUploading: false) }
        AutoBackupService.refreshUpload(env: fx.env)
        XCTAssertEqual(fx.status?.upload?.state, .unknown)
        // Every file uploaded → "Uploaded to iCloud".
        fx.upload = { _ in .init(isUploaded: true, isUploading: false) }
        AutoBackupService.refreshUpload(env: fx.env)
        XCTAssertEqual(fx.status?.upload?.state, .uploaded)
        // Not uploaded 2 days after the backup → the quota line.
        fx.upload = { _ in .init(isUploaded: false, isUploading: false) }
        fx.clock = fx.clock.addingTimeInterval(2 * 86_400 + 1)
        AutoBackupService.refreshUpload(env: fx.env)
        XCTAssertTrue(AutoBackupRules.notUploaded(status: fx.status, now: fx.clock, days: AutoBackupRules.uploadWarningDays))
    }

    // MARK: - AB-GR-21: the temp-folder claim and AB1's only delete

    func testOnlyOwnFinishedTempFoldersAreRemoved() throws {
        let me = "A1B2C3D4-0000-4000-8000-000000000001"
        let now = AutoBackupFixture.start
        let old = now.addingTimeInterval(-2 * 3600)
        let fileManager = FileManager.default
        @discardableResult
        func temp(runId: String = UUID().uuidString, name: String? = nil, claimId: String? = me, claimRun: String? = nil,
                  claimAt: Date = old, filesAt: Date = old, extra: String? = nil) throws -> URL {
            let folder = fx.dest.appendingPathComponent(name ?? AutoBackupNames.tempName(runId: runId))
            try fileManager.createDirectory(at: folder.appendingPathComponent("receipts"), withIntermediateDirectories: true)
            if let claimId {
                try AutoBackupClaim(installId: claimId, runId: claimRun ?? runId, createdAt: claimAt).encoded()
                    .write(to: folder.appendingPathComponent("inprogress.json"))
            }
            try Data("{}".utf8).write(to: folder.appendingPathComponent("backup.json"))
            try Data([1, 2]).write(to: folder.appendingPathComponent("receipts/a.jpg"))
            if let extra { try Data("user".utf8).write(to: folder.appendingPathComponent(extra)) }
            for path in ["inprogress.json", "backup.json", "receipts/a.jpg", "receipts", extra].compactMap({ $0 })
            where fileManager.fileExists(atPath: folder.appendingPathComponent(path).path) {
                try fileManager.setAttributes([.modificationDate: filesAt], ofItemAtPath: folder.appendingPathComponent(path).path)
            }
            return folder
        }
        let current = UUID().uuidString
        let mine = try temp()
        try temp(claimId: "FFFF0000-0000-4000-8000-000000000009")        // another install's
        try temp(runId: current)                                          // the current run's
        try temp(claimAt: now.addingTimeInterval(-1800))                  // claimed < 1 h ago
        try temp(filesAt: now.addingTimeInterval(-60))                    // still being written
        try temp(claimRun: UUID().uuidString)                             // claim of another run
        try temp(extra: "my notes.txt")                                   // a user file inside
        try temp(claimId: nil)                                            // no claim
        try temp(name: ".FinanceTrackerBackup-inprogress-notauuid")       // not a run's name
        try temp(name: "FinanceTrackerBackup-inprogress-\(UUID().uuidString)")   // not hidden: not a temp folder
        // A link named like a temp folder, to a copy of an own leftover (the link and its target stay).
        let target = try temp(name: "target-of-link")
        try fileManager.createSymbolicLink(at: fx.dest.appendingPathComponent(AutoBackupNames.tempName(runId: UUID().uuidString)),
                                           withDestinationURL: target)
        // Probe P3: a link NAMED with its target's run id, the target an own finished leftover elsewhere.
        let elsewhereRun = UUID().uuidString
        let elsewhere = fx.root.appendingPathComponent("elsewhere", isDirectory: true)
        try fileManager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let elsewhereTarget = elsewhere.appendingPathComponent(AutoBackupNames.tempName(runId: elsewhereRun))
        try fileManager.moveItem(at: try temp(runId: elsewhereRun), to: elsewhereTarget)
        try fileManager.createSymbolicLink(at: fx.dest.appendingPathComponent(AutoBackupNames.tempName(runId: elsewhereRun)),
                                           withDestinationURL: elsewhereTarget)
        let elsewhereBefore = AutoBackupFixture.tree(elsewhere)
        // An own leftover outside the destination (not a direct child).
        let nested = fx.dest.appendingPathComponent("sub", isDirectory: true)
        try fileManager.createDirectory(at: nested, withIntermediateDirectories: true)
        let nestedRun = UUID().uuidString
        let deep = nested.appendingPathComponent(AutoBackupNames.tempName(runId: nestedRun))
        try fileManager.moveItem(at: try temp(runId: nestedRun), to: deep)

        var before = fx.destTree
        for key in before.keys where key.hasPrefix(mine.lastPathComponent) { before[key] = nil }
        AutoBackupService.cleanUpOwnTempFolders(destination: fx.dest, installId: me, currentRunIds: [current], now: now)
        XCTAssertFalse(fileManager.fileExists(atPath: mine.path), "own finished leftover → gone")
        XCTAssertEqual(fx.destTree, before, "everything else byte-identical")
        XCTAssertEqual(AutoBackupFixture.tree(elsewhere), elsewhereBefore, "a link's target is never removed")
        // Not a direct child: never removed, even when asked directly.
        XCTAssertFalse(AutoBackupService.removeOwnTempFolder(deep, destination: fx.dest, installId: me, currentRunIds: [], now: now))
        XCTAssertTrue(fileManager.fileExists(atPath: deep.path))
        // The real run's cleanup: its own leftovers from a killed run, an hour later.
        try fx.populate()
        try fx.turnOn()
        fx.hooks.beforeVerify = { _ in }
        let cancellation = AutoBackupCancellation()
        fx.hooks.beforeFile = { path in if path == "backup.json" { cancellation.cancel(.user) } }
        let tempsBefore = Set(fx.tempFolders)
        XCTAssertEqual(fx.run(cancellation: cancellation).outcome, .interrupted)
        let leftover = try XCTUnwrap(Set(fx.tempFolders).subtracting(tempsBefore).first)
        fx.hooks = .init()
        fx.clock = fx.clock.addingTimeInterval(30 * 60)
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertTrue(fx.tempFolders.contains(leftover), "30 min later: still kept")
        let leftoverURL = fx.dest.appendingPathComponent(leftover)
        for path in try fileManager.subpathsOfDirectory(atPath: leftoverURL.path) + [""] {
            try fileManager.setAttributes([.modificationDate: AutoBackupFixture.start],
                                          ofItemAtPath: leftoverURL.appendingPathComponent(path).path)
        }
        fx.clock = AutoBackupFixture.start.addingTimeInterval(2 * 3600)
        let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first)
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: 1, type: .expense, accountId: account.id)))
        try fx.context.save()
        XCTAssertTrue(AutoBackupService.isOwnFinishedTempFolder(leftoverURL, destination: fx.dest,
                                                                installId: try XCTUnwrap(try fx.ids.current()), currentRunIds: [],
                                                                now: fx.clock))
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertFalse(fx.tempFolders.contains(leftover), "2 h later: removed by the run's cleanup")
    }

    // MARK: - AB-4 bookmark, AB-5 due / up to date, AB-7 contents, AB-8 scope, AB-17, AB-36

    func testFolderMovedOrDeletedIsUnreachableAndNothingIsWrittenElsewhere() throws {
        try fx.populate()
        try fx.turnOn()
        let moved = fx.root.appendingPathComponent("Recently Deleted", isDirectory: true)
        try FileManager.default.moveItem(at: fx.dest, to: moved)
        XCTAssertEqual(fx.run().outcome, .folderUnreachable)
        XCTAssertTrue(AutoBackupFixture.tree(moved).isEmpty, "the bookmark is never followed to the new place")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fx.dest.path))
        try FileManager.default.moveItem(at: moved, to: fx.dest)
        XCTAssertEqual(fx.run().outcome, .success, "back in place: reachable again")
        let f = try newFixture()
        try f.populate()
        try f.turnOn()
        try FileManager.default.removeItem(at: f.dest)
        XCTAssertEqual(f.run().outcome, .folderUnreachable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.dest.path), "deleted: not created again")
        let text = AutoBackupText(now: f.clock, locale: Locale(identifier: "en_US"), timeZone: AutoBackupFixture.timeZone)
        XCTAssertEqual(text.lastBackupLine(try XCTUnwrap(f.status)),
                       "Can't reach the backup folder. Your earlier backups are kept. Choose the folder again.")
    }

    func testUpToDateWritesNothingAndChangesWriteAnew() throws {
        let names = try fx.populate(receiptCount: 2)
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertNil(AutoBackupService.runIfDue(container: fx.container, env: fx.env), "done today → not due")
        fx.clock = fx.clock.addingTimeInterval(86_400)
        let tree = fx.destTree
        XCTAssertEqual(AutoBackupService.runIfDue(container: fx.container, env: fx.env)?.outcome, .upToDate, "unchanged")
        XCTAssertEqual(fx.destTree, tree, "destination byte-identical")
        // A file size changed in the last folder → writes anew.
        fx.clock = fx.clock.addingTimeInterval(86_400)
        let last = fx.dest.appendingPathComponent(try XCTUnwrap(fx.status?.lastGood?.folderName))
        try Data([1]).write(to: last.appendingPathComponent("receipts/\(names[0])"))
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.finalFolders.count, 2)
        // Another folder chosen → writes anew there; the old one is forgotten, untouched (AB-15).
        let other = fx.root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let oldTree = fx.destTree
        try AutoBackupService.choose(folder: other, env: fx.env)
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.destTree, oldTree)
        XCTAssertEqual(AutoBackupFixture.tree(other).keys.filter { $0.hasSuffix("backup-info.json") }.count, 1)
        // The last folder gone → writes anew.
        fx.clock = fx.clock.addingTimeInterval(86_400)
        let lastOther = other.appendingPathComponent(try XCTUnwrap(fx.status?.lastGood?.folderName))
        try FileManager.default.removeItem(at: lastOther)
        XCTAssertEqual(fx.run().outcome, .success)
        // Turning off changes nothing on disk.
        let before = AutoBackupFixture.tree(other)
        AutoBackupService.setEnabled(false, env: fx.env)
        XCTAssertEqual(AutoBackupFixture.tree(other), before)
        XCTAssertNil(AutoBackupService.runIfDue(container: fx.container, env: fx.env), "off → not due")
    }

    func testFolderHoldsExactlyTheRunFilesAndTheCSVsAreTheExports() throws {
        let names = try fx.populate(receiptCount: 2)
        // A balance update of the checking account (A2), so the balances CSV has a row.
        let checking = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first { $0.name == "Checking" })
        fx.context.insert(ValuationRecord(Valuation(accountId: checking.id, date: Date(timeIntervalSince1970: 1_790_400_000),
                                                    value: Decimal(string: "-80.5")!, sourceRaw: Valuation.balanceSource)))
        try fx.context.save()
        try SampleDataService.load(context: fx.context, now: AutoBackupFixture.start)
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let folder = try onlyFolder(fx)
        XCTAssertEqual(folder.lastPathComponent, AutoBackupNames.folderName(createdAt: AutoBackupFixture.start,
                                                                             timeZone: AutoBackupFixture.timeZone,
                                                                             installId: try XCTUnwrap(try fx.ids.current())))
        let files = Set(fx.destTree.keys.map { String($0.dropFirst(folder.lastPathComponent.count + 1)) })
        XCTAssertEqual(files, Set(["", "backup.json", "receipts/", "inprogress.json", "backup-info.json",
                                   "finance-transactions-2026-11-03.csv", "finance-values-2026-11-03.csv",
                                   "finance-balances-2026-11-03.csv", "finance-holdings-2026-11-03.csv",
                                   "finance-2026-11-03.xlsx"] + names.map { "receipts/\($0)" }))
        let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = AutoBackupFixture.timeZone; return c }()
        let document = try BackupService.makeDocument(context: fx.context, now: AutoBackupFixture.start)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("finance-transactions-2026-11-03.csv"), encoding: .utf8),
                       BackupService.transactionsCSV(document, calendar: calendar))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("finance-values-2026-11-03.csv"), encoding: .utf8),
                       try ValuesImportService.valuesExport(context: fx.context, calendar: calendar).csv)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("finance-holdings-2026-11-03.csv"), encoding: .utf8),
                       try ValuesImportService.holdingsCSV(context: fx.context, calendar: calendar))
        // The balances CSV (A2 follow-up): the Export balances file, header pinned, listed in the manifest
        // with its hash like the other spreadsheets (verify checks every listed file).
        let balances = try String(contentsOf: folder.appendingPathComponent("finance-balances-2026-11-03.csv"), encoding: .utf8)
        XCTAssertEqual(balances, try ValuesImportService.balancesExport(context: fx.context, calendar: calendar).csv)
        XCTAssertTrue(balances.hasPrefix("date,account,balance_update,source,note"), balances)
        XCTAssertTrue(balances.contains("Checking,-80.5,balance"), balances)
        let info = try XCTUnwrap(fx.info(folder.lastPathComponent))
        XCTAssertEqual(info.files.first?.path, "inprogress.json", "the claim is the first file")
        let listedBalances = try XCTUnwrap(info.files.first { $0.path == "finance-balances-2026-11-03.csv" })
        XCTAssertEqual(listedBalances.sha256, BackupService.sha256(of: Data(balances.utf8)))
        XCTAssertEqual(listedBalances.size, Int64(Data(balances.utf8).count))
        // XLSX1: the workbook is the Import / Export one for the same document and time, listed with its
        // hash, and every sheet with a CSV reads back as exactly that CSV (sample rows left out).
        let workbook = try Data(contentsOf: folder.appendingPathComponent("finance-2026-11-03.xlsx"))
        XCTAssertEqual(workbook, try WorkbookExport.data(document: document, context: fx.context, calendar: calendar,
                                                         now: AutoBackupFixture.start))
        let listedWorkbook = try XCTUnwrap(info.files.first { $0.path == "finance-2026-11-03.xlsx" })
        XCTAssertEqual(listedWorkbook.sha256, BackupService.sha256(of: workbook))
        XCTAssertEqual(listedWorkbook.size, Int64(workbook.count))
        guard case let .success(sheets) = XLSXReader.sheets(workbook) else { return XCTFail("our reader reads it") }
        func sheet(_ name: String) -> [[String]]? {
            sheets.first { $0.name == name }.map { s in
                let width = s.rows.first?.fields.count ?? 0
                return s.rows.map { $0.fields + Array(repeating: "", count: max(0, width - $0.fields.count)) }
            }
        }
        XCTAssertEqual(sheet("Transactions"), CSVCodec.decode(BackupService.transactionsCSV(document, calendar: calendar)))
        XCTAssertEqual(sheet("Balances"), CSVCodec.decode(balances))
        XCTAssertEqual(sheet("Accounts")?.first, FinanceWorkbook.accountsHeader)
        XCTAssertEqual(info.folderName, folder.lastPathComponent)
        XCTAssertEqual(info.reason, "daily")
        XCTAssertEqual(info.counts.receipts, 2)
        XCTAssertEqual(info.backupSchemaVersion, BackupDocument.currentSchemaVersion)
        // The manifest holds no amounts, names or merchant text.
        let text = try String(contentsOf: folder.appendingPathComponent("backup-info.json"), encoding: .utf8)
        for secret in ["Checking", "Store 0", "87.4", "Groceries", "Sam"] { XCTAssertFalse(text.contains(secret), secret) }
    }

    /// AB-8: the transactions CSV (automatic AND manual) leaves sample transactions out.
    func testTransactionsCSVLeavesOutSampleRows() throws {
        try fx.populate(receiptCount: 0)
        try SampleDataService.load(context: fx.context, now: AutoBackupFixture.start)
        let all = try fx.context.fetchCount(FetchDescriptor<TransactionRecord>())
        let mine = try fx.context.fetch(FetchDescriptor<TransactionRecord>()).filter { !$0.isSample }.count
        XCTAssertGreaterThan(all, mine)
        let calendar = Calendar(identifier: .gregorian)
        let csv = BackupService.transactionsCSV(try BackupService.makeDocument(context: fx.context), calendar: calendar)
        XCTAssertEqual(csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count, mine + 1, "header + the user's rows")
        // The manual export goes through exactly this function (ImportExportView.exportCSV).
        let view = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Sources/Features/ImportExport/ImportExportView.swift").standardizedFileURL, encoding: .utf8)
        XCTAssertTrue(view.contains("BackupService.transactionsCSV(try BackupService.makeDocument(context: context)"))
        XCTAssertFalse(view.contains("TransactionCSV.export("), "no second export path")
    }

    /// AB-17: the run is not main-actor bound; an expiration (background time over) interrupts it.
    func testRunOffTheMainThreadAndExpirationInterrupts() throws {
        try fx.populate(receiptCount: 2)
        try fx.turnOn()
        let env = fx.env
        let container = fx.container
        let done = expectation(description: "background run")
        var outcome: AutoBackupOutcome?
        var wasMain = true
        DispatchQueue.global(qos: .utility).async {
            wasMain = Thread.isMainThread
            outcome = AutoBackupService.run(container: container, reason: .daily, env: env).outcome
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
        XCTAssertFalse(wasMain)
        XCTAssertEqual(outcome, .success)
        // Expiration mid-run → interrupted, never counted.
        let f = try newFixture()
        try f.populate(receiptCount: 2)
        try f.turnOn()
        let cancellation = AutoBackupCancellation()
        f.hooks.beforeFile = { path in if path.hasPrefix("receipts/") { cancellation.cancel(.expired) } }
        XCTAssertEqual(f.run(cancellation: cancellation).outcome, .interrupted)
        XCTAssertNil(f.status?.lastGood)
        XCTAssertEqual(AutoBackupRules.fitsInBackground(bytes: 1_000_000_000, throughput: nil, remaining: 30), false,
                       "a big first backup is left for the next time the app is active")
    }

    /// AB-36: a renamed own folder is no longer the app's (not own, not counted, not in the lineage).
    func testRenamedOwnFolderIsNotOwn() throws {
        try fx.populate()
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        let folder = try onlyFolder(fx)
        let kept = fx.dest.appendingPathComponent("FinanceTrackerBackup-2026-11-03-0914-keep")
        try FileManager.default.moveItem(at: folder, to: kept)
        let scan = AutoBackupService.Runner.Scan(folder: fx.dest, installId: try XCTUnwrap(try fx.ids.current()))
        XCTAssertTrue(scan.own.isEmpty, "renamed → not own")
        // Renamed to another backup-like name: the manifest's folderName no longer matches → not own.
        let other = fx.dest.appendingPathComponent("FinanceTrackerBackup-2026-11-03-0915-" + AutoBackupNames.tag(of: try fx.ids.current()!))
        try FileManager.default.moveItem(at: kept, to: other)
        XCTAssertTrue(AutoBackupService.Runner.Scan(folder: fx.dest, installId: try fx.ids.current()!).own.isEmpty)
        // It still restores (it is the user's now).
        XCTAssertNoThrow(try BackupService.readBackup(at: other))
    }

    /// The Keychain store adds only, this device only, never synchronised.
    func testKeychainInstallIdsAreAddOnly() throws {
        let service = "com.codizard.financetracker.autobackup.tests.\(UUID().uuidString)"
        let store = AutoBackupService.KeychainInstallIds(service: service)
        defer { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary) }
        do {
            XCTAssertNil(try store.current())
            let first = try store.addNext()
            XCTAssertEqual(try store.current(), first)
            let second = try store.addNext()
            XCTAssertEqual(try store.current(), second, "the current id is the highest n")
            XCTAssertNotEqual(first, second)
        } catch let error as AutoBackupService.InstallIdError where error.status == errSecMissingEntitlement {
            throw XCTSkip("no Keychain in this test host")
        }
    }
}
