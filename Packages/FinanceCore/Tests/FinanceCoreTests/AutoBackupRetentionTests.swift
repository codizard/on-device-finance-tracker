import XCTest
@testable import FinanceCore

/// Automatic backup AB2 (AUTO_BACKUP.md §5.4, AB-21, AB-GR-7): retention table tests. Fixed time
/// zone (with DST), fixed locale and clock — nothing depends on today's date.
final class AutoBackupRetentionTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Los_Angeles")!
    /// 2026-01-05 09:14 local (a Monday).
    private let base = Date(timeIntervalSince1970: 1_767_633_240)

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        c.locale = Locale(identifier: "en_US")   // weeks start on Sunday
        return c
    }

    private func day(_ n: Int, hour: Double = 0) -> Date {
        calendar.date(byAdding: .day, value: n, to: base)!.addingTimeInterval(hour * 3600)
    }

    private func backup(_ seq: Int, _ at: Date, reason: AutoBackupReason = .daily, pin: AutoBackupInfo.ShrinkPin? = nil) -> AutoBackupRetention.Backup {
        .init(folderName: "B\(seq)", sequence: seq, createdAt: at, reason: reason.rawValue, shrinkPin: pin)
    }

    /// Daily runs (one backup per listed day offset), each pruning with the per-day cap carried over.
    /// Returns the backups left.
    private func simulate(days: [Int], perDay: Int = 1, now: ((Date) -> Date)? = nil) -> [AutoBackupRetention.Backup] {
        var kept: [AutoBackupRetention.Backup] = []
        var seq = 0
        var deletedOn: [Date: Int] = [:]
        for d in days {
            for k in 0..<perDay {
                seq += 1
                let at = day(d, hour: Double(k))
                kept.append(backup(seq, at))
                let clock = now?(at) ?? at
                let today = calendar.startOfDay(for: clock)
                let plan = AutoBackupRetention.plan(backups: kept, lastGood: "B\(seq)", thisRunVerified: true, now: clock,
                                                    calendar: calendar, deletedToday: deletedOn[today] ?? 0)
                XCTAssertLessThanOrEqual(plan.deletions.count, AutoBackupRetention.maxDeletionsPerRun)
                XCTAssertFalse(plan.deletions.contains("B\(seq)"), "never the newest")
                XCTAssertGreaterThanOrEqual(kept.count - plan.deletions.count, min(kept.count, AutoBackupRetention.floor), "floor")
                deletedOn[today, default: 0] += plan.deletions.count
                XCTAssertLessThanOrEqual(deletedOn[today]!, AutoBackupRetention.maxDeletionsPerDay, "per local day")
                kept.removeAll { plan.deletions.contains($0.folderName) }
            }
        }
        return kept
    }

    /// The 7 most recent days that have one + 4 weeks among the rest = 11 (§3.9).
    private func assertSteadyState(_ kept: [AutoBackupRetention.Backup], file: StaticString = #filePath, line: UInt = #line) {
        let sorted = kept.sorted { $0.sequence > $1.sequence }
        let days = sorted.map { calendar.startOfDay(for: $0.createdAt) }
        XCTAssertEqual(Set(days.prefix(7)).count, 7, "7 distinct most recent days", file: file, line: line)
        let older = sorted.dropFirst(7)
        let weeks = older.map { calendar.dateInterval(of: .weekOfYear, for: $0.createdAt)!.start }
        XCTAssertEqual(Set(weeks).count, older.count, "one per week beyond the daily ones", file: file, line: line)
        XCTAssertEqual(kept.count, 11, "\(kept.map(\.folderName))", file: file, line: line)
    }

    func testThirtySixtyAndFourHundredDaysKeepSevenDaysAndFourWeeks() {
        for n in [30, 60, 400] {
            let kept = simulate(days: Array(0..<n))
            assertSteadyState(kept)
            XCTAssertTrue(kept.contains { $0.folderName == "B\(n)" }, "the newest (\(n))")
            // The 4 weekly ones are the newest of their week among the non-daily ones: the weeks before
            // the daily window, newest first.
            let older = kept.sorted { $0.sequence > $1.sequence }.dropFirst(7)
            for b in older {
                let week = calendar.dateInterval(of: .weekOfYear, for: b.createdAt)!
                let newerSameWeek = (0..<n).map { day($0) }.filter { week.contains($0) && $0 > b.createdAt
                    && calendar.startOfDay(for: $0) < calendar.startOfDay(for: day(n - 7)) }
                XCTAssertTrue(newerSameWeek.isEmpty, "\(b.folderName) is the newest non-daily of its week")
            }
        }
    }

    func testGapsCountOnlyDaysThatHaveABackup() {
        // Backups on 12 scattered days over ~3 months: the 7 most recent days WITH a backup stay.
        let offsets = [0, 1, 2, 9, 20, 33, 47, 60, 61, 75, 88, 90]
        let kept = simulate(days: offsets)
        let keptDays = Set(kept.map { calendar.startOfDay(for: $0.createdAt) })
        for d in offsets.suffix(7) { XCTAssertTrue(keptDays.contains(calendar.startOfDay(for: day(d))), "day \(d) kept") }
        // The rest: at most one per week, at most 4 of them.
        XCTAssertLessThanOrEqual(kept.count, 11)
        XCTAssertGreaterThanOrEqual(kept.count, AutoBackupRetention.floor)
    }

    func testTwoPerDayKeepsTheNewestOfEachDay() {
        let kept = simulate(days: Array(0..<20), perDay: 2)
        // Each of the 7 most recent days keeps its newest (the second run of the day).
        let byDay = Dictionary(grouping: kept) { calendar.startOfDay(for: $0.createdAt) }
        let recent = byDay.keys.sorted(by: >).prefix(7)
        XCTAssertEqual(recent.count, 7)
        for d in recent {
            let newest = byDay[d]!.max { $0.sequence < $1.sequence }!
            XCTAssertEqual(newest.sequence % 2, 0, "\(newest.folderName) is the day's second backup")
        }
        // The day's first one waited for the cap (5 per local day); the next day it is its week's
        // newest backup outside the daily ones (B40 is daily), so the weekly rule keeps it.
        let next = AutoBackupRetention.plan(backups: kept + [backup(41, day(20))], lastGood: "B41", thisRunVerified: true,
                                            now: day(20), calendar: calendar, deletedToday: 0)
        XCTAssertEqual(next.keep["B39"], .weekly)
        XCTAssertEqual(next.keep["B28"], nil, "an older one of that week may go")
    }

    func testDSTDaysAreLocalDays() {
        // 2026-11-01: Pacific falls back (a 25-hour day). 00:30 and 23:30 that day are ONE day;
        // 23:30 on Oct 31 is another.
        var c = DateComponents(); c.year = 2026; c.month = 10; c.day = 31; c.hour = 23; c.minute = 30
        let oct31 = calendar.date(from: c)!
        c.month = 11; c.day = 1; c.hour = 0; c.minute = 30
        let nov1early = calendar.date(from: c)!
        c.hour = 23
        let nov1late = calendar.date(from: c)!
        XCTAssertEqual(nov1late.timeIntervalSince(nov1early), 24 * 3600, "23 wall-clock hours on the 25-hour day")
        // Fill with older days so the floor doesn't decide: 8 older days.
        var backups = (1...8).map { backup($0, oct31.addingTimeInterval(TimeInterval(-$0 * 86_400 * 8))) }
        backups.append(backup(20, oct31))
        backups.append(backup(21, nov1early))
        backups.append(backup(22, nov1late))
        let plan = AutoBackupRetention.plan(backups: backups, lastGood: "B22", thisRunVerified: true, now: nov1late,
                                            calendar: calendar, deletedToday: 0)
        XCTAssertEqual(plan.keep["B22"], .newest)
        XCTAssertEqual(plan.keep["B20"], .daily, "Oct 31 is its own day")
        XCTAssertNotEqual(plan.keep["B21"], .daily, "00:30 and 23:30 on Nov 1 are the same local day")
    }

    func testClockLooksWrongSuspendsPruning() {
        let backups = (1...20).map { backup($0, day($0)) }
        // The newest is dated more than a day after the device clock (clock set back): nothing goes.
        let past = AutoBackupRetention.plan(backups: backups, lastGood: "B20", thisRunVerified: true,
                                            now: day(20).addingTimeInterval(-86_401), calendar: calendar, deletedToday: 0)
        XCTAssertTrue(past.suspended)
        XCTAssertTrue(past.deletions.isEmpty)
        // The clock set back a month: THIS run's backup (highest sequence) carries the wrong, earlier
        // date; the older ones are ahead of the clock → suspended too.
        let setBack = AutoBackupRetention.plan(backups: backups + [backup(21, day(-10))], lastGood: "B21", thisRunVerified: true,
                                               now: day(-10), calendar: calendar, deletedToday: 0)
        XCTAssertTrue(setBack.suspended)
        XCTAssertTrue(setBack.deletions.isEmpty)
        // Exactly a day ahead is still believed.
        let edge = AutoBackupRetention.plan(backups: backups, lastGood: "B20", thisRunVerified: true,
                                            now: day(20).addingTimeInterval(-86_400), calendar: calendar, deletedToday: 0)
        XCTAssertFalse(edge.suspended)
        XCTAssertFalse(edge.deletions.isEmpty)
        // A clock in the future (newest in the past) prunes normally, and never more than the caps.
        let future = AutoBackupRetention.plan(backups: backups, lastGood: "B20", thisRunVerified: true,
                                              now: day(400), calendar: calendar, deletedToday: 0)
        XCTAssertFalse(future.suspended)
        XCTAssertEqual(future.deletions.count, 5)
        // Daily runs with the clock jumping a year ahead halfway: the newest, the floor and the caps still hold.
        let kept = simulate(days: Array(0..<15) + Array(380..<395))
        XCTAssertTrue(kept.contains { $0.folderName == "B30" })
        XCTAssertGreaterThanOrEqual(kept.count, AutoBackupRetention.floor)
    }

    func testFloorOfSeven() {
        // All old, none daily-protected beyond the newest 7 days … the floor keeps 7 own folders.
        for count in [1, 6, 7, 8, 9, 12] {
            // One backup a week apart, 1 per week → daily keeps 7, weekly 4 → craft same-day duplicates
            // instead: every backup on the same day except the newest → only 1 daily + floor.
            let backups = (1...count).map { backup($0, day(0, hour: Double($0) * 0.01)) }
            let plan = AutoBackupRetention.plan(backups: backups, lastGood: "B\(count)", thisRunVerified: true, now: day(0, hour: 1),
                                                calendar: calendar, deletedToday: 0)
            XCTAssertEqual(plan.deletions.count, max(0, min(count - 7, 5)), "\(count) backups")
            XCTAssertEqual(plan.deletions, (1...max(1, count)).prefix(max(0, min(count - 7, 5))).map { "B\($0)" }, "oldest first")
            if count > 7 { XCTAssertTrue(plan.keep.values.contains(.floor) || plan.deletions.count == count - 7) }
        }
    }

    func testDailyCapAcrossRuns() {
        let backups = (1...30).map { backup($0, day(0, hour: Double($0) * 0.01)) }   // 30 the same day: 23 deletable
        func plan(_ deletedToday: Int) -> AutoBackupRetention.Plan {
            AutoBackupRetention.plan(backups: backups, lastGood: "B30", thisRunVerified: true, now: day(0, hour: 2),
                                     calendar: calendar, deletedToday: deletedToday)
        }
        XCTAssertEqual(plan(0).deletions.count, 5, "per run")
        XCTAssertEqual(plan(3).deletions.count, 2, "per local day, across runs")
        XCTAssertEqual(plan(5).deletions.count, 0)
        XCTAssertEqual(plan(9).deletions.count, 0)
        XCTAssertEqual(plan(0).deletions, ["B1", "B2", "B3", "B4", "B5"], "oldest first")
        XCTAssertEqual(plan(3).keep["B6"], .cap)
    }

    func testNothingWithoutANewVerifiedBackup() {
        let backups = (1...30).map { backup($0, day($0)) }
        let plan = AutoBackupRetention.plan(backups: backups, lastGood: "B30", thisRunVerified: false, now: day(31),
                                            calendar: calendar, deletedToday: 0)
        XCTAssertTrue(plan.deletions.isEmpty)
        XCTAssertFalse(plan.suspended)
        XCTAssertEqual(AutoBackupRetention.plan(backups: [], lastGood: nil, thisRunVerified: true, now: day(0), calendar: calendar,
                                                deletedToday: 0).deletions, [])
    }

    func testPinsAreKept() {
        var backups = (1...30).map { backup($0, day(0, hour: Double($0) * 0.01)) }
        backups[0] = backup(1, day(0), reason: .beforeRestore)
        backups[1] = backup(2, day(0, hour: 0.02), reason: .beforeErase)
        backups[2] = .init(folderName: "B3", sequence: 3, createdAt: day(0, hour: 0.03), reason: "someFutureReason")
        // B10 pins B4 until day 60; B5 pinned by the status's copy only; B6's pin is expired.
        backups[9] = backup(10, day(0, hour: 0.1), pin: .init(folderName: "B4", until: day(60)))
        let plan = AutoBackupRetention.plan(backups: backups, extraPins: ["B5": day(10), "B6": day(-1)], lastGood: "B30",
                                            thisRunVerified: true, now: day(0, hour: 2), calendar: calendar, deletedToday: 0)
        XCTAssertEqual(plan.keep["B1"], .pinned)
        XCTAssertEqual(plan.keep["B2"], .pinned)
        XCTAssertEqual(plan.keep["B3"], .pinned, "an unknown reason is never deleted")
        XCTAssertEqual(plan.keep["B4"], .shrinkPinned(until: day(60)))
        XCTAssertEqual(plan.keep["B5"], .shrinkPinned(until: day(10)))
        XCTAssertEqual(plan.deletions, ["B6", "B7", "B8", "B9", "B10"], "B6's pin expired; carrying a pin doesn't keep B10")
        // After the pin's date it may go.
        let later = AutoBackupRetention.plan(backups: backups, lastGood: "B30", thisRunVerified: true, now: day(61),
                                             calendar: calendar, deletedToday: 0)
        XCTAssertTrue(later.deletions.contains("B4"))
        XCTAssertFalse(later.deletions.contains("B1"))
    }

    func testTheLastGoodIsAlwaysKept() {
        // A clock that was a day behind when the last good one was written: still kept.
        let backups = (1...20).map { backup($0, day(0, hour: Double($0) * 0.01)) }
        let plan = AutoBackupRetention.plan(backups: backups, lastGood: "B2", thisRunVerified: true, now: day(0, hour: 1),
                                            calendar: calendar, deletedToday: 0)
        XCTAssertEqual(plan.keep["B2"], .lastGood)
        XCTAssertFalse(plan.deletions.contains("B2"))
        XCTAssertEqual(plan.keep["B20"], .newest)
    }

    // MARK: The list's kinds (AB-25, AB-26, AB-36, B11)

    func testListKinds() {
        let id = "A1B2C3D4-0000-4000-8000-000000000001"
        func info(_ name: String, installId: String = id, reason: AutoBackupReason = .daily) -> AutoBackupInfo {
            AutoBackupInfo(installId: installId, runId: "R", sequence: 1, folderName: name, createdAt: day(0), reason: reason,
                           appVersion: "t", backupSchemaVersion: 5, counts: .init(), unreadable: [], files: [])
        }
        let name = "FinanceTrackerBackup-2026-01-05-0914-a1b2"
        func kind(_ facts: AutoBackupFolderFacts, pins: [String: Date] = [:]) -> AutoBackupListKind? {
            facts.kind(currentInstallId: id, pins: pins, now: day(0))
        }
        func facts(_ manifest: AutoBackupFolderFacts.Manifest, name n: String = name, json: Bool = true, claim: Bool = true,
                   complete: Bool = true, owned: Bool = true) -> AutoBackupFolderFacts {
            .init(name: n, hasBackupJSON: json, hasClaim: claim, manifest: manifest, complete: complete, ownedByThisInstall: owned)
        }
        XCTAssertEqual(kind(facts(.readable(info(name)))), .automatic)
        XCTAssertEqual(kind(facts(.readable(info(name, reason: .manual)))), .automatic)
        XCTAssertEqual(kind(facts(.readable(info(name, reason: .beforeRestore)))), .beforeRestore)
        XCTAssertEqual(kind(facts(.readable(info(name, reason: .beforeErase)))), .beforeErase)
        XCTAssertEqual(kind(facts(.readable(info(name))), pins: [name: day(60)]), .keptUntil(day(60)))
        XCTAssertEqual(kind(facts(.readable(info(name))), pins: [name: day(-1)]), .automatic, "an expired pin")
        XCTAssertEqual(kind(facts(.readable(info(name)), owned: false)), .savedByYou, "the user added a file")
        XCTAssertEqual(kind(facts(.readable(info(name)), name: "My copy")), .savedByYou, "renamed (AB-36)")
        XCTAssertEqual(kind(facts(.readable(info(name, installId: "FFFF0000-0000-4000-8000-000000000009")), owned: false)),
                       .otherInstall)
        XCTAssertEqual(kind(facts(.newerVersion)), .newerVersion)
        XCTAssertEqual(kind(facts(.unreadable)), .incomplete)
        XCTAssertEqual(kind(facts(.readable(info(name)), complete: false)), .incomplete)
        XCTAssertEqual(kind(facts(.none, claim: true)), .incomplete, "a claim without a manifest")
        XCTAssertEqual(kind(facts(.none, name: AutoBackupNames.tempPrefix + UUID().uuidString, json: false)), .incomplete)
        XCTAssertEqual(kind(facts(.none, name: "FinanceTrackerBackup-2026-10-28", claim: false)), .savedByYou, "a manual backup")
        XCTAssertNil(kind(facts(.none, name: "Photos", json: false, claim: false)), "not a backup: not listed")

        let text = AutoBackupText(now: day(0), locale: Locale(identifier: "en_US"), timeZone: tz)
        XCTAssertEqual(text.label(.keptUntil(day(60))), "Kept until Mar 6 (before a big change)")
        XCTAssertEqual(text.label(.otherInstall), "From another iPhone or an earlier setup")
        XCTAssertEqual(text.label(.savedByYou), "Saved by you")
        XCTAssertEqual(AutoBackupText.showBackups(9), "Show backups (9)")
        XCTAssertEqual(AutoBackupText.listDetail(.init(folderName: name, kind: .automatic, createdAt: day(0), transactions: 1204,
                                                       receipts: 1, sizeBytes: 5_000_000, upload: .uploaded)),
                       "1,204 transactions · 1 receipt photo · 5 MB · Uploaded to iCloud")
        XCTAssertEqual(AutoBackupText.beforeChangeFailed(AutoBackupText.beforeChangeReason(.folderUnreachable), erase: false),
                       "Couldn't back up your current data first: Can't reach the backup folder. Restore anyway?")
        let sorted = AutoBackupListEntry.sorted([.init(folderName: "a", kind: .automatic, createdAt: day(0)),
                                                 .init(folderName: "b", kind: .savedByYou, createdAt: nil),
                                                 .init(folderName: "c", kind: .automatic, createdAt: day(1))])
        XCTAssertEqual(sorted.map(\.folderName), ["c", "a", "b"], "newest first")
    }

    /// Settings' one line about backups kept longer (shrink pins, before restore / erase); nil without.
    func testKeptLongerLine() {
        let text = AutoBackupText(now: day(0), locale: Locale(identifier: "en_US"), timeZone: tz)
        func entry(_ kind: AutoBackupListKind) -> AutoBackupListEntry { .init(folderName: UUID().uuidString, kind: kind, createdAt: day(0)) }
        XCTAssertNil(text.keptLongerLine([]))
        XCTAssertNil(text.keptLongerLine([entry(.automatic), entry(.savedByYou), entry(.otherInstall), entry(.incomplete)]))
        XCTAssertEqual(text.keptLongerLine([entry(.automatic), entry(.keptUntil(day(60)))]),
                       "1 backup is kept until Mar 6 because your data shrank.")
        XCTAssertEqual(text.keptLongerLine([entry(.keptUntil(day(30))), entry(.keptUntil(day(60)))]),
                       "2 backups are kept until Mar 6 because your data shrank.", "the latest date")
        XCTAssertEqual(text.keptLongerLine([entry(.beforeRestore)]), "1 backup from before a restore is kept until you delete it.")
        XCTAssertEqual(text.keptLongerLine([entry(.beforeErase), entry(.beforeErase)]),
                       "2 backups from before an erase are kept until you delete them.")
        XCTAssertEqual(text.keptLongerLine([entry(.beforeRestore), entry(.beforeErase)]),
                       "2 backups from before a restore or an erase are kept until you delete them.")
        XCTAssertEqual(text.keptLongerLine([entry(.keptUntil(day(60))), entry(.keptUntil(day(60))), entry(.beforeRestore)]),
                       "3 backups are kept longer: 2 until Mar 6 because your data shrank, 1 from before a restore.")
    }

    func testStatusRetentionRoundTrips() throws {
        var status = AutoBackupStatus(installId: "X")
        status.retention = .init(day: "2026-01-05", deletedToday: 3, suspended: true, shrinkPins: ["B4": day(60)])
        let data = try status.encoded()
        XCTAssertEqual(AutoBackupStatus.read(data), .readable(status))
        // A status without the AB2 part (an AB1 build's) reads with none.
        XCTAssertEqual(AutoBackupStatus.read(Data(#"{"version":1}"#.utf8)), .readable(AutoBackupStatus()))
        // A damaged AB2 part makes the status unreadable — never a reset deletion count.
        XCTAssertEqual(AutoBackupStatus.read(Data(#"{"version":1,"retention":{"deletedToday":"x"}}"#.utf8)), .unreadable)
    }
}

/// The shrink guard (B7, AB-37, AB-GR-7): by missing ids per type, never by counts.
final class ShrinkGuardTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_726_040)

    private func document(accounts: Int = 3, transactions: [FinanceCore.Transaction], budgets: Int = 2) -> BackupDocument {
        let accountList = (0..<accounts).map { Account(id: uuid($0), name: "A\($0)", type: .checking) }
        let budgetList = (0..<budgets).map { Budget(id: uuid(900 + $0), categoryId: uuid(800), monthlyLimit: 10) }
        return BackupDocument(accounts: accountList, transactions: transactions, budgets: budgetList)
    }

    private func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }

    private func transactions(_ range: Range<Int>, receipts: Bool = false) -> [FinanceCore.Transaction] {
        range.map { n in
            FinanceCore.Transaction(id: uuid(1000 + n), date: t0, amount: 1, type: .expense, accountId: uuid(0),
                                    receipt: receipts ? ReceiptAttachment(fileName: "\(n).jpg", createdAt: t0) : nil)
        }
    }

    func testShrinkGuardPinsByMissingIds() {
        let a = document(transactions: transactions(0..<300))
        // Nothing missing → no pin; new records only → no pin.
        XCTAssertNil(AutoBackupShrinkGuard.pin(previousFolder: "A", previous: a, current: a, createdAt: t0))
        XCTAssertNil(AutoBackupShrinkGuard.pin(previousFolder: "A", previous: a, current: document(transactions: transactions(0..<400)),
                                               createdAt: t0))
        // Transactions: 19 of 300 missing (< 10 %, < 20) → no pin; 20 → pin.
        XCTAssertTrue(AutoBackupShrinkGuard.reasons(previous: a, current: document(transactions: transactions(19..<300))).isEmpty)
        XCTAssertEqual(AutoBackupShrinkGuard.reasons(previous: a, current: document(transactions: transactions(20..<300))),
                       ["transactions"])
        // Equal counts, different ids: 30 replaced → pin (by ids, never by counts).
        XCTAssertEqual(AutoBackupShrinkGuard.reasons(previous: a, current: document(transactions: transactions(30..<330))),
                       ["transactions"])
        // 10 % of a small type: 1 of 10 accounts missing → pin; 1 of 11 → no pin.
        let ten = document(accounts: 10, transactions: [])
        XCTAssertEqual(AutoBackupShrinkGuard.reasons(previous: ten, current: document(accounts: 9, transactions: [])), ["accounts"])
        let eleven = document(accounts: 11, transactions: [])
        XCTAssertTrue(AutoBackupShrinkGuard.reasons(previous: eleven, current: document(accounts: 10, transactions: [])).isEmpty)
        // > 0 → 0, any type: always.
        XCTAssertEqual(AutoBackupShrinkGuard.reasons(previous: a, current: document(transactions: transactions(0..<300), budgets: 0)),
                       ["budgets"])
        XCTAssertEqual(Set(AutoBackupShrinkGuard.reasons(previous: a, current: BackupDocument())),
                       ["accounts", "budgets", "transactions"], "an erase")
        // Receipt photos are a type too.
        let withPhotos = document(transactions: transactions(0..<5, receipts: true))
        XCTAssertEqual(AutoBackupShrinkGuard.reasons(previous: withPhotos, current: document(transactions: transactions(0..<5))),
                       ["receipts"])
        // A unreadable → always a pin, for 60 days.
        let pin = AutoBackupShrinkGuard.pin(previousFolder: "A", previous: nil, current: a, createdAt: t0)
        XCTAssertEqual(pin, .init(folderName: "A", until: t0.addingTimeInterval(60 * 86_400)))
        XCTAssertEqual(AutoBackupShrinkGuard.reasons(previous: nil, current: a), ["unreadable"])
        // A type that was empty and stays empty never pins.
        XCTAssertTrue(AutoBackupShrinkGuard.reasons(previous: BackupDocument(), current: BackupDocument()).isEmpty)
    }
}
