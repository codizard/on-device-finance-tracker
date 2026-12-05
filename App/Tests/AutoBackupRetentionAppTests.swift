import XCTest
import SwiftData
import UIKit
import FinanceCore
@testable import FinanceTracker

/// Automatic backup AB2 "Keep it tidy, safely" (AUTO_BACKUP.md §5.4, §5.6, §5.7; AB-22, AB-24…27,
/// AB-37; AB-GR-6, -7, -13, -14). Temp folders as destinations. The clock starts two days after the
/// real time (the ownership check compares the files' real modification dates with the manifest's
/// `createdAt` + 1 h) and only moves forward. Older own folders are "forged": copies of a real run's
/// folder with a rewritten manifest (test code only).
@MainActor
final class AutoBackupRetentionAppTests: XCTestCase {
    private var fx: AutoBackupFixture!
    private var extra: [AutoBackupFixture] = []
    private let tz = AutoBackupFixture.timeZone
    private var base: Date!
    /// Another install's id; another one with the SAME 4-hex tag as the current one.
    private let otherId = "FFFF0000-0000-4000-8000-000000000009"
    private let olderId = "0BCD0000-0000-4000-8000-000000000001"
    private let currentId = "A1B2C3D4-0000-4000-8000-000000000001"
    private let sameTagId = "A1B20000-9999-4000-8000-000000000002"

    override func setUpWithError() throws {
        fx = try AutoBackupFixture(ids: [olderId, currentId])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        base = calendar.date(byAdding: .hour, value: 9, to: calendar.startOfDay(for: Date().addingTimeInterval(2 * 86_400)))!
        fx.clock = base
    }

    override func tearDownWithError() throws {
        fx?.cleanUp()
        extra.forEach { $0.cleanUp() }
        extra.removeAll()
        Money.setPreferredCurrencyCode(nil)
    }

    private func day(_ n: Double) -> Date { base.addingTimeInterval(n * 86_400) }

    // MARK: Helpers

    /// A first real backup: the template every forged folder is copied from.
    @discardableResult
    private func firstBackup() throws -> String {
        try fx.populate(receiptCount: 2)
        try fx.turnOn()
        XCTAssertEqual(fx.run().outcome, .success)
        return try XCTUnwrap(fx.finalFolders.first)
    }

    /// A copy of `template` as another backup: its manifest rewritten (name, sequence, time, reason,
    /// install id). `edit` changes the manifest JSON afterwards (a newer version, …).
    @discardableResult
    private func forge(_ template: String, sequence: Int, at date: Date, reason: AutoBackupReason = .daily,
                       installId: String? = nil, into folder: URL? = nil) throws -> String {
        let id = installId ?? currentId
        let parent = folder ?? fx.dest
        let baseName = AutoBackupNames.folderName(createdAt: date, timeZone: tz, installId: id)
        var name = baseName
        var n = 1
        while FileManager.default.fileExists(atPath: parent.appendingPathComponent(name).path) {
            n += 1
            name = AutoBackupNames.withSuffix(baseName, n)
        }
        let target = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.copyItem(at: fx.dest.appendingPathComponent(template), to: target)
        var info = try XCTUnwrap(fx.info(template))
        info.installId = id
        info.sequence = sequence
        info.folderName = name
        info.createdAt = date
        info.runId = UUID().uuidString
        info.reason = reason.rawValue
        let manifest = target.appendingPathComponent(AutoBackupNames.infoFileName)
        try FileManager.default.removeItem(at: manifest)
        try info.encoded().write(to: manifest)
        return name
    }

    /// The status as if `name` (sequence `sequence`) was the last good backup.
    private func adopt(_ name: String, sequence: Int) {
        fx.env.settings.update { status in
            status.lastGood = .init(at: self.fx.clock, folderName: name, folderId: status.folder?.choiceId ?? "", sequence: sequence,
                                    runId: "forged", contentHash: "forged", sizeBytes: 1, transactions: 0, receipts: 0, unreadable: [])
            status.lastSequence = sequence
        }
    }

    /// A data change (so the next run writes a new backup).
    private func touch(_ n: Int = 0) throws {
        let account = try XCTUnwrap(try fx.context.fetch(FetchDescriptor<AccountRecord>()).first)
        fx.context.insert(TransactionRecord(FinanceCore.Transaction(date: fx.clock, amount: Decimal(n + 1), type: .expense,
                                                                    merchant: "Touch \(n)", accountId: account.id,
                                                                    createdAt: fx.clock, updatedAt: fx.clock)))
        try fx.context.save()
    }

    private func tree(_ url: URL) -> [String: Data] { AutoBackupFixture.tree(url) }

    private func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: fx.dest.appendingPathComponent(name).path) }

    private func ownCount() -> Int {
        fx.finalFolders.filter { AutoBackupService.isOwnBackupFolder(fx.dest.appendingPathComponent($0), destination: fx.dest,
                                                                     installId: currentId) }.count
    }

    /// One good run on day `n` after a change.
    @discardableResult
    private func goodRun(day n: Double, reason: AutoBackupReason = .daily, file: StaticString = #filePath, line: UInt = #line) throws -> String? {
        fx.clock = day(n)
        try touch(Int(n * 100))
        let result = fx.run(reason)
        XCTAssertEqual(result.outcome, .success, result.detail ?? "", file: file, line: line)
        return result.folderName
    }

    // MARK: - AB-GR-6: only own folders, by content (B5, N3, N5)

    /// Every look-alike that is not this install's own finished automatic backup stays byte-identical
    /// through runs that do prune (own deletable folders go).
    func testOnlyOwnFoldersAreEverDeleted() throws {
        let template = try firstBackup()
        XCTAssertEqual(fx.info(template)?.installId, currentId)
        // 14 own deletable folders on the first day (only that day's newest is "daily").
        var own: [String] = []
        for k in 2...15 { own.append(try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60))) }
        let fm = FileManager.default
        var keep: [String] = []
        // A manual backup the user saved here.
        let manual = "FinanceTrackerBackup-2026-10-28"
        try fm.copyItem(at: fx.dest.appendingPathComponent(template), to: fx.dest.appendingPathComponent(manual))
        try fm.removeItem(at: fx.dest.appendingPathComponent(manual).appendingPathComponent(AutoBackupNames.infoFileName))
        try fm.removeItem(at: fx.dest.appendingPathComponent(manual).appendingPathComponent(AutoBackupNames.claimFileName))
        keep.append(manual)
        // A renamed copy (another backup-like name with this install's tag; and a free name).
        let renamedA = try forge(template, sequence: 2, at: base.addingTimeInterval(20 * 60))
        let renamedAName = "FinanceTrackerBackup-2020-01-01-0000-" + AutoBackupNames.tag(of: currentId)
        try fm.moveItem(at: fx.dest.appendingPathComponent(renamedA), to: fx.dest.appendingPathComponent(renamedAName))
        let renamedB = try forge(template, sequence: 2, at: base.addingTimeInterval(21 * 60))
        try fm.moveItem(at: fx.dest.appendingPathComponent(renamedB), to: fx.dest.appendingPathComponent("My backup keep"))
        keep += [renamedAName, "My backup keep"]
        // An own folder the user added a file to.
        let added = try forge(template, sequence: 3, at: base.addingTimeInterval(22 * 60))
        try Data("mine".utf8).write(to: fx.dest.appendingPathComponent(added).appendingPathComponent("notes.txt"))
        keep.append(added)
        // An own folder with a file replaced: same size, newer date.
        let replaced = try forge(template, sequence: 3, at: base.addingTimeInterval(23 * 60))
        let json = fx.dest.appendingPathComponent(replaced).appendingPathComponent(AutoBackupNames.backupFileName)
        var bytes = try Data(contentsOf: json)
        bytes[bytes.count / 2] ^= 0x01
        try fm.removeItem(at: json)
        try bytes.write(to: json)
        try fm.setAttributes([.modificationDate: base.addingTimeInterval(23 * 60 + 2 * 3600)], ofItemAtPath: json.path)
        keep.append(replaced)
        // Another install, an older lineage of this phone, another id with the same 4-hex tag.
        keep.append(try forge(template, sequence: 2, at: base.addingTimeInterval(24 * 60), installId: otherId))
        keep.append(try forge(template, sequence: 2, at: base.addingTimeInterval(25 * 60), installId: olderId))
        keep.append(try forge(template, sequence: 2, at: base.addingTimeInterval(26 * 60), installId: sameTagId))
        // A newer manifest version, an unreadable manifest, a placeholder whose manifest isn't downloaded.
        let v2 = try forge(template, sequence: 4, at: base.addingTimeInterval(27 * 60))
        let v2URL = fx.dest.appendingPathComponent(v2).appendingPathComponent(AutoBackupNames.infoFileName)
        let v2Text = try String(contentsOf: v2URL, encoding: .utf8).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        try fm.removeItem(at: v2URL)
        try Data(v2Text.utf8).write(to: v2URL)
        XCTAssertEqual(AutoBackupService.readInfo(fx.dest.appendingPathComponent(v2)), .newerVersion(2))
        keep.append(v2)
        let garbled = try forge(template, sequence: 4, at: base.addingTimeInterval(28 * 60))
        let garbledURL = fx.dest.appendingPathComponent(garbled).appendingPathComponent(AutoBackupNames.infoFileName)
        try fm.removeItem(at: garbledURL)
        try Data("{not json".utf8).write(to: garbledURL)
        keep.append(garbled)
        let placeholder = try forge(template, sequence: 4, at: base.addingTimeInterval(29 * 60))
        let p = fx.dest.appendingPathComponent(placeholder)
        try fm.moveItem(at: p.appendingPathComponent(AutoBackupNames.infoFileName), to: p.appendingPathComponent(".backup-info.json.icloud"))
        keep.append(placeholder)
        // A symlink named like an own folder, to an own folder OUTSIDE the destination (and that target).
        let outside = fx.root.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let outsideName = try forge(template, sequence: 4, at: base.addingTimeInterval(30 * 60), into: outside)
        let linkName = "FinanceTrackerBackup-2020-01-02-0000-" + AutoBackupNames.tag(of: currentId)
        try fm.createSymbolicLink(at: fx.dest.appendingPathComponent(linkName), withDestinationURL: outside.appendingPathComponent(outsideName))
        keep.append(linkName)
        // A file named like a backup.
        let fileName = "FinanceTrackerBackup-2020-01-03-0000-" + AutoBackupNames.tag(of: currentId)
        try Data("x".utf8).write(to: fx.dest.appendingPathComponent(fileName))
        keep.append(fileName)
        adopt(own.last!, sequence: 15)

        // Direct checks first: none of them is own; the forged own ones are.
        for name in keep {
            XCTAssertFalse(AutoBackupService.isOwnBackupFolder(fx.dest.appendingPathComponent(name), destination: fx.dest,
                                                               installId: currentId), name)
            XCTAssertFalse(AutoBackupService.deleteOwnFolder(fx.dest.appendingPathComponent(name), destination: fx.dest,
                                                             installId: currentId), name)
        }
        XCTAssertFalse(AutoBackupService.isOwnBackupFolder(outside.appendingPathComponent(outsideName), destination: fx.dest,
                                                           installId: currentId), "a folder outside the destination")
        XCTAssertFalse(AutoBackupService.isOwnBackupFolder(fx.dest, destination: fx.dest, installId: currentId), "the chosen folder itself")
        XCTAssertFalse(AutoBackupService.isOwnBackupFolder(fx.dest, destination: fx.dest.deletingLastPathComponent(), installId: currentId))
        for name in own { XCTAssertTrue(AutoBackupService.isOwnBackupFolder(fx.dest.appendingPathComponent(name), destination: fx.dest,
                                                                            installId: currentId), name) }

        let before = Dictionary(uniqueKeysWithValues: keep.map { ($0, tree(fx.dest.appendingPathComponent($0))) })
        let linkTarget = try fm.destinationOfSymbolicLink(atPath: fx.dest.appendingPathComponent(linkName).path)
        let outsideTree = tree(outside)
        let fileBytes = try Data(contentsOf: fx.dest.appendingPathComponent(fileName))
        // Runs on 4 days: they prune (5 a day at most) — never any of those.
        for d in 1...4 { try goodRun(day: Double(d)) }
        XCTAssertGreaterThanOrEqual(own.filter { !exists($0) }.count, 10, "own deletable folders went")
        for name in keep where name != linkName && name != fileName {
            XCTAssertEqual(tree(fx.dest.appendingPathComponent(name)), before[name], "\(name) byte-identical")
            XCTAssertTrue(exists(name), name)
        }
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: fx.dest.appendingPathComponent(linkName).path), linkTarget, "the link")
        XCTAssertEqual(tree(outside), outsideTree, "the link's target, outside")
        XCTAssertEqual(try Data(contentsOf: fx.dest.appendingPathComponent(fileName)), fileBytes)
        XCTAssertTrue(AutoBackupService.isRealDirectory(fx.dest), "the chosen folder itself")
        XCTAssertGreaterThanOrEqual(ownCount(), AutoBackupRetention.floor)
    }

    /// The ownership check runs again inside the coordinated `.forDeleting` block: a folder changed
    /// between the check and the delete is kept.
    func testOwnershipRecheckedInsideCoordination() throws {
        let template = try firstBackup()
        let fm = FileManager.default
        // A file added between the check and the delete → kept, with the file.
        let a = try forge(template, sequence: 2, at: base.addingTimeInterval(60))
        let aURL = fx.dest.appendingPathComponent(a)
        XCTAssertFalse(AutoBackupService.deleteOwnFolder(aURL, destination: fx.dest, installId: currentId, beforeCoordination: { url in
            try? Data("late".utf8).write(to: url.appendingPathComponent("late.txt"))
        }))
        XCTAssertTrue(fm.fileExists(atPath: aURL.appendingPathComponent("late.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: aURL.appendingPathComponent(AutoBackupNames.backupFileName).path))
        // Replaced by a link between the check and the delete → the link and its target are kept.
        let b = try forge(template, sequence: 3, at: base.addingTimeInterval(120))
        let bURL = fx.dest.appendingPathComponent(b)
        let moved = fx.root.appendingPathComponent("Moved", isDirectory: true)
        XCTAssertFalse(AutoBackupService.deleteOwnFolder(bURL, destination: fx.dest, installId: currentId, beforeCoordination: { url in
            try? fm.moveItem(at: url, to: moved)
            try? fm.createSymbolicLink(at: url, withDestinationURL: moved)
        }))
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: bURL.path))
        XCTAssertTrue(fm.fileExists(atPath: moved.appendingPathComponent(AutoBackupNames.infoFileName).path))
        // Unchanged → deleted (the positive control).
        let c = try forge(template, sequence: 4, at: base.addingTimeInterval(180))
        XCTAssertTrue(AutoBackupService.deleteOwnFolder(fx.dest.appendingPathComponent(c), destination: fx.dest, installId: currentId))
        XCTAssertFalse(exists(c))
        // The hook through a run: a prune whose every folder changes meanwhile deletes nothing.
        for k in 5...16 { try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 300)) }
        adopt(fx.finalFolders.last!, sequence: 16)
        let foldersBefore = fx.finalFolders.count
        fx.hooks.beforeDelete = { url in try? Data("late".utf8).write(to: url.appendingPathComponent("late.txt")) }
        try goodRun(day: 1)
        let changed = fx.finalFolders.filter { fm.fileExists(atPath: fx.dest.appendingPathComponent($0).appendingPathComponent("late.txt").path) }
        XCTAssertEqual(changed.count, 1 + 5, "a, and the 5 the prune picked — each changed meanwhile")
        XCTAssertEqual(fx.finalFolders.count, foldersBefore + 1, "every one of them kept")
        XCTAssertEqual(fx.status?.retention?.deletedToday, 5, "counted before each delete: a day never exceeds 5")
    }

    // MARK: - AB-GR-7: never the wrong thing (B9)

    func testPruneOnlyAfterAVerifiedBackup() throws {
        let template = try firstBackup()
        for k in 2...15 { try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60)) }
        adopt(fx.finalFolders.sorted().last!, sequence: 15)
        let count = fx.finalFolders.count
        // Verify fails → nothing deleted.
        fx.clock = day(1)
        try touch(1)
        fx.hooks.beforeVerify = { temp in
            let url = temp.appendingPathComponent(AutoBackupNames.backupFileName)
            var data = (try? Data(contentsOf: url)) ?? Data()
            if !data.isEmpty { data[data.count / 2] ^= 0xFF; try? FileManager.default.removeItem(at: url); try? data.write(to: url) }
        }
        XCTAssertEqual(fx.run().outcome, .verifyFailed)
        XCTAssertEqual(fx.finalFolders.count, count, "verifyFailed: nothing deleted")
        fx.hooks.beforeVerify = nil
        // Interrupted (cancelled before the rename) → nothing deleted.
        let cancellation = AutoBackupCancellation()
        fx.hooks.beforeFile = { path in if path == AutoBackupNames.infoFileName { cancellation.cancel(.user) } }
        XCTAssertEqual(fx.run(cancellation: cancellation).outcome, .interrupted)
        XCTAssertEqual(fx.finalFolders.count, count, "interrupted: nothing deleted")
        fx.hooks.beforeFile = nil
        // A good run → it prunes (5).
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.finalFolders.count, count + 1 - 5)
        // Up to date (nothing new written) → nothing deleted, even with deletable folders left.
        fx.clock = day(2)
        let left = fx.finalFolders
        XCTAssertEqual(fx.run().outcome, .upToDate)
        XCTAssertEqual(fx.finalFolders, left, "upToDate: nothing deleted")
        // A before-restore backup never prunes (it is short, under the restore's gate).
        let hold = DataOperationGate.shared.begin()
        XCTAssertEqual(AutoBackupService.run(container: fx.container, reason: .beforeRestore, env: fx.env, hold: hold).outcome, .success)
        hold.end()
        XCTAssertEqual(fx.finalFolders.count, left.count + 1, "before restore: written, nothing deleted")
        // The clock looks wrong (the newest dated > 1 day after the device clock) → suspended, the line.
        fx.clock = day(3)
        try touch(3)
        XCTAssertEqual(fx.run().outcome, .success)
        let afterGood = fx.finalFolders
        _ = template   // pruned by now: forge from the last good one
        try forge(fx.status!.lastGood!.folderName, sequence: 40, at: day(10))   // a backup dated a week ahead
        adopt(fx.finalFolders.first { fx.info($0)?.sequence == 40 }!, sequence: 40)
        fx.clock = day(4)
        try touch(4)
        XCTAssertEqual(fx.run().outcome, .success)
        XCTAssertEqual(fx.status?.retention?.suspended, true)
        XCTAssertEqual(fx.finalFolders.count, afterGood.count + 2, "suspended: nothing deleted (+ the forged one + this run's)")
        XCTAssertEqual(AutoBackupText.pruningSuspended, "Old backups aren't being removed: the date looks wrong.")
    }

    func testDailyDeleteCap() throws {
        let template = try firstBackup()
        for k in 2...21 { try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60)) }
        adopt(fx.finalFolders.first { fx.info($0)?.sequence == 21 }!, sequence: 21)
        let start = fx.finalFolders.count
        try goodRun(day: 1)
        XCTAssertEqual(fx.finalFolders.count, start + 1 - 5, "5 per run")
        XCTAssertEqual(fx.status?.retention?.deletedToday, 5)
        // The same local day again ("Back up now" after a change): the day's 5 are used up.
        fx.clock = day(1.1)
        try touch(77)
        XCTAssertEqual(fx.run(.manual).outcome, .success)
        XCTAssertEqual(fx.finalFolders.count, start + 2 - 5, "5 per local day, across runs")
        // The next day: 5 more.
        try goodRun(day: 2)
        XCTAssertEqual(fx.finalFolders.count, start + 3 - 10)
        XCTAssertEqual(fx.status?.retention?.deletedToday, 5)
        XCTAssertEqual(fx.status?.retention?.day, AutoBackupNames.dayKey(day(2), timeZone: tz))
    }

    // MARK: - AB-GR-13: other installs and newer versions

    func testOtherInstallsFoldersAreKeptAndListed() throws {
        let template = try firstBackup()
        for k in 2...15 { try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60)) }
        // Another phone's and an older lineage's: older, plenty of them.
        var others: [String] = []
        for k in 1...8 {
            others.append(try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 61), installId: otherId))
            others.append(try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 62), installId: olderId))
        }
        adopt(fx.finalFolders.first { fx.info($0)?.sequence == 15 && fx.info($0)?.installId == currentId }!, sequence: 15)
        let before = Dictionary(uniqueKeysWithValues: others.map { ($0, tree(fx.dest.appendingPathComponent($0))) })
        for d in 1...3 { try goodRun(day: Double(d)) }
        for name in others { XCTAssertEqual(tree(fx.dest.appendingPathComponent(name)), before[name], name) }
        XCTAssertEqual(try fx.ids.current(), currentId, "no lineage change")
        let list = try XCTUnwrap(AutoBackupListing.list(env: fx.env))
        for name in others { XCTAssertEqual(list.first { $0.folderName == name }?.kind, .otherInstall, name) }
        XCTAssertEqual(list.first?.kind, .automatic, "newest first: today's own backup")
        XCTAssertEqual(AutoBackupText(now: fx.clock).label(.otherInstall), "From another iPhone or an earlier setup")
    }

    func testNewerSchemaBackupIsListedNotCounted() throws {
        let template = try firstBackup()
        for k in 2...8 { try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60)) }
        let v2 = try forge(template, sequence: 3, at: base.addingTimeInterval(30))
        let url = fx.dest.appendingPathComponent(v2).appendingPathComponent(AutoBackupNames.infoFileName)
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        try FileManager.default.removeItem(at: url)
        try Data(text.utf8).write(to: url)
        let v2Tree = tree(fx.dest.appendingPathComponent(v2))
        adopt(fx.finalFolders.first { fx.info($0)?.sequence == 8 }!, sequence: 8)
        // 8 own + this run = 9 own: the floor allows 2 deletions. Counted as own, the newer one would allow 3.
        try goodRun(day: 1)
        XCTAssertEqual(ownCount(), 7)
        XCTAssertEqual(tree(fx.dest.appendingPathComponent(v2)), v2Tree, "never deleted")
        XCTAssertNotEqual(fx.status?.lastGood?.folderName, v2, "never counted good")
        let list = try XCTUnwrap(AutoBackupListing.list(env: fx.env))
        XCTAssertEqual(list.first { $0.folderName == v2 }?.kind, .newerVersion)
    }

    // MARK: - AB-25 / AB-26: the list writes nothing

    func testBackupsListShowsEveryKindAndWritesNothing() throws {
        let template = try firstBackup()
        let fm = FileManager.default
        let manual = "FinanceTrackerBackup-2026-10-28"
        try fm.copyItem(at: fx.dest.appendingPathComponent(template), to: fx.dest.appendingPathComponent(manual))
        try fm.removeItem(at: fx.dest.appendingPathComponent(manual).appendingPathComponent(AutoBackupNames.infoFileName))
        try fm.removeItem(at: fx.dest.appendingPathComponent(manual).appendingPathComponent(AutoBackupNames.claimFileName))
        let foreign = try forge(template, sequence: 1, at: base.addingTimeInterval(60), installId: otherId)
        let incomplete = try forge(template, sequence: 1, at: base.addingTimeInterval(120))
        try fm.removeItem(at: fx.dest.appendingPathComponent(incomplete).appendingPathComponent(AutoBackupNames.backupFileName))
        let temp = AutoBackupNames.tempName(runId: UUID().uuidString)
        try fm.createDirectory(at: fx.dest.appendingPathComponent(temp), withIntermediateDirectories: false)
        try fm.createDirectory(at: fx.dest.appendingPathComponent("Unrelated photos"), withIntermediateDirectories: false)
        fx.clock = day(1)
        let hold = DataOperationGate.shared.begin()
        XCTAssertEqual(AutoBackupService.run(container: fx.container, reason: .beforeRestore, env: fx.env, hold: hold).outcome, .success)
        hold.end()
        let pinned = try XCTUnwrap(fx.status?.lastGood?.folderName)
        let destBefore = fx.destTree
        let statusBefore = fx.defaults.data(forKey: AutoBackupService.statusKey)
        let list = try XCTUnwrap(AutoBackupListing.list(env: fx.env))
        func kind(_ name: String) -> AutoBackupListKind? { list.first { $0.folderName == name }?.kind }
        XCTAssertEqual(kind(template), .automatic)
        XCTAssertEqual(kind(pinned), .beforeRestore)
        XCTAssertEqual(kind(manual), .savedByYou)
        XCTAssertEqual(kind(foreign), .otherInstall)
        XCTAssertEqual(kind(incomplete), .incomplete)
        XCTAssertEqual(kind(temp), .incomplete)
        XCTAssertNil(kind("Unrelated photos"), "not a backup: not listed")
        XCTAssertEqual(list.first?.folderName, pinned, "newest first")
        XCTAssertEqual(list.first { $0.folderName == template }?.transactions, fx.info(template)?.counts.transactions)
        // Opening one in the Restore preview reads; the folder and the status stay byte-identical.
        _ = try BackupService.readBackup(at: fx.dest.appendingPathComponent(template))
        XCTAssertThrowsError(try BackupService.readBackup(at: fx.dest.appendingPathComponent(incomplete)))
        XCTAssertEqual(fx.destTree, destBefore, "browsing writes nothing")
        XCTAssertEqual(fx.defaults.data(forKey: AutoBackupService.statusKey), statusBefore)
        XCTAssertEqual(try fx.ids.current(), currentId)
        // A shrink-pinned one says until when (AB-26).
        var status = try XCTUnwrap(fx.status)
        status.retention = .init(shrinkPins: [template: day(60)])
        let entries = AutoBackupListing.entries(in: fx.dest, status: status, installId: currentId, env: fx.env)
        XCTAssertEqual(entries.first { $0.folderName == template }?.kind, .keptUntil(day(60)))
    }

    // MARK: - AB-GR-14: before restore / erase (B8, N7)

    private func otherPackage() throws -> BackupService.BackupPackage {
        let other = try AutoBackupFixture()
        extra.append(other)
        let names = try other.populate(receiptCount: 1)
        let document = try BackupService.makeDocument(context: other.context, now: AutoBackupFixture.start)
        return BackupService.BackupPackage(document: document,
                                           receipts: [names[0]: try Data(contentsOf: other.receipts.appendingPathComponent(names[0]))],
                                           missingReceipts: [])
    }

    private func pinnedFolders(_ reason: AutoBackupReason) -> [String] {
        fx.finalFolders.filter { fx.info($0)?.reason == reason.rawValue }
    }

    /// The pinned backup is written and holds the pre-restore records BEFORE the data changes; the
    /// change runs under the same gate hold; a failure changes nothing.
    func testBeforeRestoreBackupPrecedesTheReplace() async throws {
        try firstBackup()
        let model = AutoBackupModel(env: fx.env, backgroundTasks: AutoBackupModelTests.FakeTasks())
        let package = try otherPackage()
        let before = try AutoBackupFixture.canonical(BackupService.makeDocument(context: fx.context))
        var sawPinnedFirst = false
        let outcome = await model.protect(.beforeRestore, container: fx.container) { [self] hold in
            // At the moment of the replace the pinned backup is there, with the current records.
            let pinned = self.pinnedFolders(.beforeRestore)
            XCTAssertEqual(pinned.count, 1)
            if let name = pinned.first,
               let data = try? Data(contentsOf: self.fx.dest.appendingPathComponent(name).appendingPathComponent(AutoBackupNames.backupFileName)),
               let document = try? BackupCodec.decode(data) {
                sawPinnedFirst = (try? AutoBackupFixture.canonical(document)) == before
            }
            XCTAssertNotNil(hold, "under the operation's gate hold")
            XCTAssertTrue(DataOperationGate.shared.isHeld)
            XCTAssertNil(AutoBackupService.runIfDue(container: self.fx.container, env: self.fx.env), "nothing else starts meanwhile")
            try? BackupService.restore(package, context: self.fx.context, receiptsDirectory: self.fx.receipts, hold: hold)
        }
        guard case .saved = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(sawPinnedFirst, "the backup preceded the replace and holds the pre-restore data")
        XCTAssertFalse(DataOperationGate.shared.isHeld, "released after the change")
        XCTAssertEqual(try AutoBackupFixture.canonical(BackupService.makeDocument(context: ModelContext(fx.container))),
                       try AutoBackupFixture.canonical(package.document), "restored")

        // Failure (the folder can't be reached) → the change never runs, nothing changed.
        let afterRestore = try StoreSnapshot.take(fx.context)
        try FileManager.default.moveItem(at: fx.dest, to: fx.root.appendingPathComponent("Gone"))
        var changed = false
        let failed = await model.protect(.beforeErase, container: fx.container) { _ in changed = true }
        XCTAssertEqual(failed, .failed(reason: "Can't reach the backup folder."))
        XCTAssertFalse(changed)
        XCTAssertEqual(try StoreSnapshot.take(fx.context), afterRestore)
        XCTAssertEqual(AutoBackupText.beforeChangeFailed("Can't reach the backup folder.", erase: true),
                       "Couldn't back up your current data first: Can't reach the backup folder. Erase anyway?")
        // Off → not protected: the change runs at once (the confirmation offered the manual save sheet).
        AutoBackupService.setEnabled(false, env: fx.env)
        model.reload()
        let off = await model.protect(.beforeRestore, container: fx.container) { hold in XCTAssertNil(hold); changed = true }
        XCTAssertEqual(off, .notProtected)
        XCTAssertTrue(changed)
    }

    /// Written even when nothing changed since the last backup (never "up to date"), pinned, under
    /// its operation's hold — and refused while ANOTHER operation holds the gate.
    func testBeforeRestoreBackupIsWrittenWhenUnchanged() throws {
        try firstBackup()
        XCTAssertEqual(fx.run().outcome, .upToDate, "control: a daily run with no change writes nothing")
        let hold = DataOperationGate.shared.begin()
        let result = AutoBackupService.run(container: fx.container, reason: .beforeRestore, env: fx.env, hold: hold)
        XCTAssertEqual(result.outcome, .success)
        XCTAssertEqual(pinnedFolders(.beforeRestore).count, 1)
        XCTAssertEqual(fx.finalFolders.count, 2)
        // Without the token (a daily run during the restore) → nothing starts.
        XCTAssertNil(fx.run().outcome)
        // Another operation also holding the gate → refused even with the token.
        let other = DataOperationGate.shared.begin()
        XCTAssertNil(AutoBackupService.run(container: fx.container, reason: .beforeErase, env: fx.env, hold: hold).outcome)
        other.end()
        hold.end()
        // The erase one too, unchanged.
        let erase = DataOperationGate.shared.begin()
        XCTAssertEqual(AutoBackupService.run(container: fx.container, reason: .beforeErase, env: fx.env, hold: erase).outcome, .success)
        erase.end()
        XCTAssertEqual(pinnedFolders(.beforeErase).count, 1)
        // Pinned: the retention plan keeps both whatever their age.
        let backups = fx.finalFolders.compactMap(fx.info).map(AutoBackupRetention.Backup.init)
        let plan = AutoBackupRetention.plan(backups: backups, lastGood: nil, thisRunVerified: true, now: day(400),
                                            calendar: fx.env.retentionCalendar, deletedToday: 0)
        for name in pinnedFolders(.beforeRestore) + pinnedFolders(.beforeErase) {
            XCTAssertTrue(plan.keep[name] == .pinned || plan.keep[name] == .newest, name)
        }
    }

    /// AB-27: after a restore of older data the next daily backup is a normal one; the before-restore
    /// one stays pinned; no lineage change.
    func testAfterARestoreTheNextDailyIsNormal() throws {
        try firstBackup()
        let package = try otherPackage()
        let hold = DataOperationGate.shared.begin()
        XCTAssertEqual(AutoBackupService.run(container: fx.container, reason: .beforeRestore, env: fx.env, hold: hold).outcome, .success)
        try BackupService.restore(package, context: fx.context, receiptsDirectory: fx.receipts, hold: hold)
        hold.end()
        let pinned = try XCTUnwrap(pinnedFolders(.beforeRestore).first)
        fx.clock = day(1)
        let result = fx.run()
        XCTAssertEqual(result.outcome, .success)
        let daily = try XCTUnwrap(result.folderName)
        XCTAssertEqual(fx.info(daily)?.reason, "daily")
        XCTAssertEqual(fx.info(daily)?.installId, currentId, "the same lineage")
        XCTAssertTrue(exists(pinned))
        XCTAssertEqual(fx.info(daily)?.shrinkPin?.folderName, pinned, "the restored data is much smaller: the last full one pinned too")
        XCTAssertTrue(AutoBackupRetention.isPinnedReason(fx.info(pinned)!.reason))
        // The restored data restores from the daily backup.
        let read = try BackupService.readBackup(at: fx.dest.appendingPathComponent(daily))
        XCTAssertEqual(Set(read.document.transactions.map(\.id)), Set(package.document.transactions.map(\.id)))
    }

    // MARK: - AB-37: shrink pins (B7)

    func testShrinkPinIsWrittenAndKept() throws {
        let a = try firstBackup()
        // A third of the transactions removed → B pins A for 60 days.
        fx.clock = day(1)
        let transactions = try fx.context.fetch(FetchDescriptor<TransactionRecord>())
        fx.context.delete(transactions[0])
        try fx.context.save()
        let b = try XCTUnwrap(fx.run().folderName)
        let pin = try XCTUnwrap(fx.info(b)?.shrinkPin)
        XCTAssertEqual(pin.folderName, a)
        XCTAssertEqual(pin.until, day(1).addingTimeInterval(60 * 86_400))
        XCTAssertEqual(fx.status?.retention?.shrinkPins[a], pin.until, "kept in the status too")
        let list = try XCTUnwrap(AutoBackupListing.list(env: fx.env))
        XCTAssertEqual(list.first { $0.folderName == a }?.kind, .keptUntil(pin.until))
        // A small change → no pin.
        try goodRun(day: 2)
        XCTAssertNil(fx.info(fx.status!.lastGood!.folderName)?.shrinkPin)
        // The previous backup can't be read → pin (always).
        let previous = fx.status!.lastGood!.folderName
        let json = fx.dest.appendingPathComponent(previous).appendingPathComponent(AutoBackupNames.backupFileName)
        try FileManager.default.removeItem(at: json)
        try Data("{".utf8).write(to: json)
        try goodRun(day: 3)
        XCTAssertEqual(fx.info(fx.status!.lastGood!.folderName)?.shrinkPin?.folderName, previous)
    }

    /// GR-19 N-5: a clock jumped forward past a pin's date doesn't drop the pin from the status (only
    /// the plan ignores it then); a stored pin goes only when its folder is gone.
    func testShrinkPinSurvivesAForwardClockJump() throws {
        let a = try firstBackup()
        fx.clock = day(1)
        let transactions = try fx.context.fetch(FetchDescriptor<TransactionRecord>())
        fx.context.delete(transactions[0])
        try fx.context.save()
        _ = try XCTUnwrap(fx.run().folderName)
        let until = try XCTUnwrap(fx.status?.retention?.shrinkPins[a])
        XCTAssertEqual(until, day(61))
        // The clock jumps 100 days ahead: a good run prunes, the pin is past — still stored.
        try goodRun(day: 100)
        XCTAssertEqual(fx.status?.retention?.shrinkPins[a], until, "kept through a forward jump")
        XCTAssertTrue(exists(a))
        // Its folder gone (the user deleted it) → the next pruning run drops the stored pin.
        try FileManager.default.removeItem(at: fx.dest.appendingPathComponent(a))
        try goodRun(day: 101)
        XCTAssertNil(fx.status?.retention?.shrinkPins[a], "dropped once the folder is gone")
    }

    /// GR-19 N-4: Finder's `.DS_Store` (a Mac browsing the folder) in an own backup or an own finished
    /// temp folder — top level or in `receipts/` — doesn't make it "the user's": pruning and the temp
    /// cleanup still work. Exactly that name as a regular file: `Icon\r`, `._backup.json`, `.ds_store`,
    /// a `.DS_Store` folder or link still keep the folder.
    func testFinderMetadataDoesNotBlockPruningOrCleanup() throws {
        let template = try firstBackup()
        let fm = FileManager.default
        var own: [String] = []
        for k in 2...15 {
            let name = try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60))
            let url = fx.dest.appendingPathComponent(name)
            try Data("finder".utf8).write(to: url.appendingPathComponent(".DS_Store"))
            if k % 2 == 0 { try Data("finder".utf8).write(to: url.appendingPathComponent("receipts/.DS_Store")) }
            XCTAssertTrue(AutoBackupService.isOwnBackupFolder(url, destination: fx.dest, installId: currentId), name)
            own.append(name)
        }
        var keep: [String] = []
        for (k, extra) in ["Icon\r", "._backup.json", ".ds_store", "dir", "link"].enumerated() {
            let name = try forge(template, sequence: 2, at: base.addingTimeInterval(Double(30 + k) * 60))
            let url = fx.dest.appendingPathComponent(name)
            switch extra {
            case "dir": try fm.createDirectory(at: url.appendingPathComponent(".DS_Store"), withIntermediateDirectories: false)
            case "link": try fm.createSymbolicLink(at: url.appendingPathComponent(".DS_Store"),
                                                   withDestinationURL: url.appendingPathComponent("backup.json"))
            default: try Data("x".utf8).write(to: url.appendingPathComponent(extra))
            }
            XCTAssertFalse(AutoBackupService.isOwnBackupFolder(url, destination: fx.dest, installId: currentId), extra)
            keep.append(name)
        }
        try Data("finder".utf8).write(to: fx.dest.appendingPathComponent(template).appendingPathComponent(".DS_Store"))
        own.append(template)
        adopt(own[own.count - 2], sequence: 15)
        let before = Dictionary(uniqueKeysWithValues: keep.map { ($0, tree(fx.dest.appendingPathComponent($0))) })
        try goodRun(day: 1)
        XCTAssertEqual(own.filter { !exists($0) }.count, 5, "folders with Finder's .DS_Store still prune")
        for name in keep { XCTAssertEqual(tree(fx.dest.appendingPathComponent(name)), before[name], "\(name) kept") }

        // Temp folders: an own finished one with .DS_Store goes; one with Icon\r stays.
        let claimedAt = Date()
        let later = claimedAt.addingTimeInterval(3 * 3600)
        func temp(_ extra: String) throws -> URL {
            let runId = UUID().uuidString
            let url = fx.dest.appendingPathComponent(AutoBackupNames.tempName(runId: runId), isDirectory: true)
            try fm.createDirectory(at: url.appendingPathComponent("receipts"), withIntermediateDirectories: true)
            try AutoBackupClaim(installId: currentId, runId: runId, createdAt: claimedAt).encoded()
                .write(to: url.appendingPathComponent(AutoBackupNames.claimFileName))
            try Data("{}".utf8).write(to: url.appendingPathComponent(AutoBackupNames.backupFileName))
            try Data([1]).write(to: url.appendingPathComponent("receipts/a.jpg"))
            try Data("x".utf8).write(to: url.appendingPathComponent(extra))
            return url
        }
        let finder = try temp(".DS_Store")
        try Data("x".utf8).write(to: finder.appendingPathComponent("receipts/.DS_Store"))
        let icon = try temp("Icon\r")
        XCTAssertTrue(AutoBackupService.removeOwnTempFolder(finder, destination: fx.dest, installId: currentId, currentRunIds: [], now: later))
        XCTAssertFalse(fm.fileExists(atPath: finder.path))
        XCTAssertFalse(AutoBackupService.removeOwnTempFolder(icon, destination: fx.dest, installId: currentId, currentRunIds: [], now: later))
        XCTAssertTrue(fm.fileExists(atPath: icon.appendingPathComponent("Icon\r").path))
    }

    // MARK: - GR-19 B-1: never a backup that was in the folder before it was picked

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(AutoBackupNames.isFinalName).sorted()
    }

    /// The user moved 12 of this install's own automatic backups into folder B "to keep forever",
    /// then picks B. They pass the ownership check by content, but were created before B was chosen:
    /// ~40 days of good daily runs never touch them, while the backups written after the pick prune.
    func testFoldersFromBeforeTheFolderWasChosenAreNeverDeleted() throws {
        let template = try firstBackup()
        adopt(template, sequence: 20)   // the moved ones carry older sequences of this lineage
        let keepForever = fx.root.appendingPathComponent("Kept forever", isDirectory: true)
        try FileManager.default.createDirectory(at: keepForever, withIntermediateDirectories: true)
        var moved: [String] = []
        for k in 2...13 {
            moved.append(try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60), into: keepForever))
        }
        for name in moved {
            XCTAssertTrue(AutoBackupService.isOwnBackupFolder(keepForever.appendingPathComponent(name), destination: keepForever,
                                                              installId: currentId), "\(name) is own by content")
        }
        let before = Dictionary(uniqueKeysWithValues: moved.map { ($0, tree(keepForever.appendingPathComponent($0))) })
        fx.clock = base.addingTimeInterval(3600)
        try fx.turnOn(keepForever)
        XCTAssertEqual(fx.status?.folder?.chosenAt, fx.clock, "the pick's time is stored")

        var written: [String] = []
        for d in 1...40 {
            guard let name = try goodRun(day: Double(d)) else { continue }
            written.append(name)
        }
        for name in moved {
            XCTAssertEqual(tree(keepForever.appendingPathComponent(name)), before[name], "\(name) byte-identical")
        }
        let left = Set(names(in: keepForever))
        XCTAssertEqual(written.count, 40)
        XCTAssertGreaterThan(written.filter { !left.contains($0) }.count, 10, "backups written after the pick still prune")
        XCTAssertGreaterThanOrEqual(written.filter { left.contains($0) }.count, AutoBackupRetention.floor)
        XCTAssertEqual(left, Set(moved).union(written.filter { left.contains($0) }), "nothing else appeared or went")
    }

    /// A status from before `chosenAt` (an older build): its first good run stores the time and prunes
    /// nothing; afterwards only backups created from then on are candidates.
    func testStatusWithoutChosenAtPrunesNothingThenOnlyNewer() throws {
        let template = try firstBackup()
        var forged: [String] = []
        for k in 2...15 { forged.append(try forge(template, sequence: k, at: base.addingTimeInterval(Double(k) * 60))) }
        adopt(forged.last!, sequence: 15)
        fx.env.settings.update { $0.folder?.chosenAt = nil }
        XCTAssertNil(fx.status?.folder?.chosenAt)
        let before = Dictionary(uniqueKeysWithValues: (forged + [template]).map { ($0, tree(fx.dest.appendingPathComponent($0))) })
        let count = fx.finalFolders.count
        let first = try XCTUnwrap(try goodRun(day: 1))
        XCTAssertEqual(fx.status?.folder?.chosenAt, day(1), "set at the first good run")
        XCTAssertEqual(fx.finalFolders.count, count + 1, "that run deleted nothing")
        for d in 2...6 { try goodRun(day: Double(d)) }
        for (name, files) in before { XCTAssertEqual(tree(fx.dest.appendingPathComponent(name)), files, "\(name) kept") }
        XCTAssertTrue(exists(first))
    }
}
