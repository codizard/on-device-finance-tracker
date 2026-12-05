import Foundation

// Automatic backup AB2 "Keep it tidy, safely" (docs/requirements/AUTO_BACKUP.md §5.4, §5.6, AB-21,
// AB-26, AB-37, AB-GR-7): which of this install's own verified backup folders a run may delete, the
// shrink guard that pins the previous backup after a big change, and the words of the backups list.
// Pure: the app decides ownership by content (`AutoBackupService.isOwnBackupFolder`), hands the
// owned folders' manifest facts in here, and deletes only what `plan` returns — re-checking
// ownership inside the coordinated delete.

/// Retention (§5.4): keep the newest, the newest of each of the 7 most recent local days that have
/// one, the newest of each of the 4 most recent calendar weeks that have one among the rest, every
/// before-restore / before-erase backup, every shrink-pinned one until its date; never fewer than 7;
/// at most 5 deletions per run and per local day; nothing when this run didn't verify a new backup;
/// nothing at all when any backup (the newest by date) is dated more than a day after the device clock.
public enum AutoBackupRetention {
    public static let dailyDays = 7
    public static let weeklyWeeks = 4
    /// Never fewer own verified folders than this after pruning (B9).
    public static let floor = 7
    public static let maxDeletionsPerRun = 5
    public static let maxDeletionsPerDay = 5
    /// The newest backup dated more than this after the device clock → pruning suspended (B9).
    public static let clockTolerance: TimeInterval = 86_400

    /// One of this install's own backup folders that passed the ownership check (metadata only).
    public struct Backup: Equatable, Sendable {
        public var folderName: String
        public var sequence: Int
        public var createdAt: Date
        /// The manifest's `reason` raw text.
        public var reason: String
        /// The previous backup this one pins (B7), from its manifest.
        public var shrinkPin: AutoBackupInfo.ShrinkPin?

        public init(folderName: String, sequence: Int, createdAt: Date, reason: String, shrinkPin: AutoBackupInfo.ShrinkPin? = nil) {
            self.folderName = folderName
            self.sequence = sequence
            self.createdAt = createdAt
            self.reason = reason
            self.shrinkPin = shrinkPin
        }

        public init(_ info: AutoBackupInfo) {
            self.init(folderName: info.folderName, sequence: info.sequence, createdAt: info.createdAt, reason: info.reason,
                      shrinkPin: info.shrinkPin)
        }
    }

    public enum Keep: Equatable, Sendable {
        case newest
        /// The last good backup the status records (kept whatever its date says).
        case lastGood
        case daily
        case weekly
        /// `beforeRestore` / `beforeErase` (or a reason this build doesn't know): until the user deletes it.
        case pinned
        /// A shrink pin (B7) until this date.
        case shrinkPinned(until: Date)
        /// Kept by the floor of 7.
        case floor
        /// Would go, but the per-run / per-day cap was reached.
        case cap
        /// Nothing is deleted in this run (no new verified backup, or the clock looks wrong).
        case notPruning
    }

    public struct Plan: Equatable, Sendable {
        /// Folder name → why it stays.
        public var keep: [String: Keep]
        /// Folder names to delete, oldest first (lowest sequence first).
        public var deletions: [String]
        /// The newest backup is dated more than a day after the device clock: nothing is deleted,
        /// Settings says so.
        public var suspended: Bool
    }

    /// Reasons a backup is kept until the user deletes it. An unknown reason is treated the same
    /// (never delete what this build can't explain).
    public static func isPinnedReason(_ reason: String) -> Bool {
        switch AutoBackupReason(rawValue: reason) {
        case .daily?, .manual?: return false
        case .beforeRestore?, .beforeErase?, nil: return true
        }
    }

    /// Every active shrink pin: the folders' own (`Backup.shrinkPin`) and `extraPins` (the status's
    /// copy, so a pin outlives the backup that recorded it). Folder name → the latest `until`.
    public static func activePins(_ backups: [Backup], extraPins: [String: Date], now: Date) -> [String: Date] {
        var pins: [String: Date] = [:]
        for (name, until) in extraPins { pins[name] = max(pins[name] ?? until, until) }
        for pin in backups.compactMap(\.shrinkPin) { pins[pin.folderName] = max(pins[pin.folderName] ?? pin.until, pin.until) }
        return pins.filter { $0.value > now }
    }

    /// The plan for one run. `backups` = this install's current lineage's own verified folders
    /// (ownership by content); `thisRunVerified` = this run wrote, verified and renamed a new
    /// backup; `deletedToday` = deletions already done on this local day. `calendar` carries the
    /// user's time zone and locale (the week's first day).
    public static func plan(backups: [Backup], extraPins: [String: Date] = [:], lastGood: String?, thisRunVerified: Bool,
                            now: Date, calendar: Calendar, deletedToday: Int) -> Plan {
        let bySequence = backups.sorted { ($0.sequence, $0.folderName) > ($1.sequence, $1.folderName) }   // newest first
        guard let newest = bySequence.first else { return Plan(keep: [:], deletions: [], suspended: false) }
        // "The newest backup" by DATE: after the clock was set back, this run's own backup carries the
        // wrong (earlier) date and is the newest by sequence — the older ones are the ones ahead.
        let latestDate = bySequence.map(\.createdAt).max() ?? newest.createdAt
        let suspended = latestDate.timeIntervalSince(now) > clockTolerance
        guard thisRunVerified, !suspended else {
            return Plan(keep: Dictionary(bySequence.map { ($0.folderName, Keep.notPruning) }, uniquingKeysWith: { a, _ in a }),
                        deletions: [], suspended: suspended)
        }

        var keep: [String: Keep] = [:]
        func hold(_ name: String, _ why: Keep) { if keep[name] == nil { keep[name] = why } }
        hold(newest.folderName, .newest)
        if let lastGood, bySequence.contains(where: { $0.folderName == lastGood }) { hold(lastGood, .lastGood) }

        // 4. Pins (labelled first: the reason the list shows).
        let pins = activePins(backups, extraPins: extraPins, now: now)
        for backup in bySequence {
            if isPinnedReason(backup.reason) { hold(backup.folderName, .pinned) }
            if let until = pins[backup.folderName] { hold(backup.folderName, .shrinkPinned(until: until)) }
        }
        // 2. Daily: the newest (highest sequence) of each of the 7 most recent local days that have one.
        var days: [Date] = []
        var dailyKept = Set<String>()
        for backup in bySequence {
            let day = calendar.startOfDay(for: backup.createdAt)
            if days.contains(day) { continue }
            guard days.count < dailyDays else { continue }
            days.append(day)
            dailyKept.insert(backup.folderName)
            hold(backup.folderName, .daily)
        }
        // Days are taken in sequence order (the clock may have been wrong; the sequence never is).
        // 3. Weekly: among the backups not kept by 2, the newest of each of the 4 most recent weeks.
        var weeks: [Date] = []
        for backup in bySequence where !dailyKept.contains(backup.folderName) {
            let week = calendar.dateInterval(of: .weekOfYear, for: backup.createdAt)?.start ?? calendar.startOfDay(for: backup.createdAt)
            if weeks.contains(week) { continue }
            guard weeks.count < weeklyWeeks else { continue }
            weeks.append(week)
            hold(backup.folderName, .weekly)
        }

        // The rest may go — oldest first, never below the floor, at most 5 per run and per day.
        let deletable = bySequence.filter { keep[$0.folderName] == nil }.reversed().map(\.folderName)
        let allowedByFloor = max(0, bySequence.count - floor)
        let allowedByCap = max(0, min(maxDeletionsPerRun, maxDeletionsPerDay - max(0, deletedToday)))
        let allowed = min(allowedByFloor, allowedByCap, deletable.count)
        let deletions = Array(deletable.prefix(allowed))
        // The rest of the deletable ones stay this time: by the floor, or by the cap.
        for name in deletable.dropFirst(allowed) { hold(name, allowedByFloor <= allowedByCap ? .floor : .cap) }
        return Plan(keep: keep, deletions: deletions, suspended: false)
    }
}

/// The shrink guard (B7, AB-37): decided when backup B is written, against A = the previous good
/// backup. Pin A for 60 days when, for any record type, the ids in A missing from B are ≥ 10 % of A's
/// count of that type, or (transactions) ≥ 20, or the type goes from > 0 to 0 — or A can't be read.
/// By ids, never by counts: equal counts with different ids still pin.
public enum AutoBackupShrinkGuard {
    public static let pinDays = 60
    public static let transactionsThreshold = 20

    /// The ids of every record type (receipt photos by file name), keyed by type.
    public static func ids(of document: BackupDocument) -> [String: Set<String>] {
        [
            "accounts": Set(document.accounts.map(\.id.uuidString)),
            "categories": Set(document.categories.map(\.id.uuidString)),
            "transactions": Set(document.transactions.map(\.id.uuidString)),
            "recurringRules": Set(document.recurringRules.map(\.id.uuidString)),
            "budgets": Set(document.budgets.map(\.id.uuidString)),
            "valuations": Set(document.valuations.map(\.id.uuidString)),
            "holdings": Set(document.holdings.map(\.id.uuidString)),
            "receipts": Set(document.transactions.compactMap { $0.receipt?.fileName }),
        ]
    }

    /// The types that shrank enough to pin A (empty = no pin). `previous` nil = A couldn't be read
    /// or decoded → `["unreadable"]` (always pin).
    public static func reasons(previous: BackupDocument?, current: BackupDocument) -> [String] {
        guard let previous else { return ["unreadable"] }
        let before = ids(of: previous)
        let after = ids(of: current)
        var out: [String] = []
        for (type, old) in before.sorted(by: { $0.key < $1.key }) where !old.isEmpty {
            let new = after[type] ?? []
            let missing = old.subtracting(new).count
            if new.isEmpty || missing * 10 >= old.count && missing > 0 || type == "transactions" && missing >= transactionsThreshold {
                out.append(type)
            }
        }
        return out
    }

    /// B's manifest `shrinkPin` for A (`previousFolder`), or nil.
    public static func pin(previousFolder: String, previous: BackupDocument?, current: BackupDocument, createdAt: Date) -> AutoBackupInfo.ShrinkPin? {
        guard !reasons(previous: previous, current: current).isEmpty else { return nil }
        return .init(folderName: previousFolder, until: createdAt.addingTimeInterval(TimeInterval(pinDays) * 86_400))
    }
}

/// The "Show backups" list (§5.6, AB-25, AB-26, B11): what each folder in the chosen folder is, from
/// metadata only. The app gathers the facts; this decides the label.
public enum AutoBackupListKind: Equatable, Sendable {
    /// This install's own automatic backup (reason daily / manual).
    case automatic
    case beforeRestore
    case beforeErase
    /// Own, kept by a shrink pin until this date.
    case keptUntil(Date)
    /// A manual backup, or an automatic one the user renamed or added to (not the app's any more).
    case savedByYou
    /// Another install id: another iPhone, or this one before a restore / reinstall.
    case otherInstall
    /// A manifest of a newer version: listed, never counted, never deleted.
    case newerVersion
    /// A run's temp folder, a claim without a manifest, or listed files missing / of another size.
    case incomplete
}

public struct AutoBackupListEntry: Equatable, Sendable {
    public var folderName: String
    public var kind: AutoBackupListKind
    /// The manifest's time; else the folder's (manual backups).
    public var createdAt: Date?
    public var sequence: Int?
    public var transactions: Int?
    public var receipts: Int?
    public var sizeBytes: Int64?
    public var upload: AutoBackupUploadState?

    public init(folderName: String, kind: AutoBackupListKind, createdAt: Date?, sequence: Int? = nil, transactions: Int? = nil,
                receipts: Int? = nil, sizeBytes: Int64? = nil, upload: AutoBackupUploadState? = nil) {
        self.folderName = folderName
        self.kind = kind
        self.createdAt = createdAt
        self.sequence = sequence
        self.transactions = transactions
        self.receipts = receipts
        self.sizeBytes = sizeBytes
        self.upload = upload
    }

    /// Newest first: by time, then by sequence, then by name (stable).
    public static func sorted(_ entries: [AutoBackupListEntry]) -> [AutoBackupListEntry] {
        entries.sorted {
            let a = $0.createdAt ?? .distantPast, b = $1.createdAt ?? .distantPast
            if a != b { return a > b }
            if ($0.sequence ?? 0) != ($1.sequence ?? 0) { return ($0.sequence ?? 0) > ($1.sequence ?? 0) }
            return $0.folderName > $1.folderName
        }
    }
}

/// The facts the app reads about one folder in the chosen folder (no download, no write).
public struct AutoBackupFolderFacts: Equatable, Sendable {
    public enum Manifest: Equatable, Sendable {
        case none
        case readable(AutoBackupInfo)
        case newerVersion
        case unreadable
    }
    public var name: String
    public var hasBackupJSON: Bool
    public var hasClaim: Bool
    public var manifest: Manifest
    /// Every listed file is there with its listed size (B11) — only meaningful with a manifest.
    public var complete: Bool
    /// The full ownership check (D-5) passed for the current install id.
    public var ownedByThisInstall: Bool

    public init(name: String, hasBackupJSON: Bool, hasClaim: Bool, manifest: Manifest, complete: Bool, ownedByThisInstall: Bool) {
        self.name = name
        self.hasBackupJSON = hasBackupJSON
        self.hasClaim = hasClaim
        self.manifest = manifest
        self.complete = complete
        self.ownedByThisInstall = ownedByThisInstall
    }

    /// nil = not a backup folder at all (not listed).
    public func kind(currentInstallId: String?, pins: [String: Date], now: Date) -> AutoBackupListKind? {
        if name.hasPrefix(AutoBackupNames.tempPrefix) { return .incomplete }
        switch manifest {
        case .newerVersion:
            return .newerVersion
        case .unreadable:
            return .incomplete
        case .none:
            if hasClaim { return .incomplete }
            return hasBackupJSON ? .savedByYou : nil
        case let .readable(info):
            guard complete else { return .incomplete }
            guard info.installId == currentInstallId else { return .otherInstall }
            guard ownedByThisInstall, info.folderName == name else { return .savedByYou }
            switch AutoBackupReason(rawValue: info.reason) {
            case .beforeRestore?: return .beforeRestore
            case .beforeErase?: return .beforeErase
            default:
                if let until = pins[name], until > now { return .keptUntil(until) }
                return .automatic
            }
        }
    }
}
