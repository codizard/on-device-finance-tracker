import Foundation

/// The automatic backup's decisions that need no file system (AUTO_BACKUP.md §5): the due rule (D-2,
/// B12), the background estimate (N2), lineage (B6, D-14), the space floor (B10), the upload state
/// (B10), the folder location (§5.5), references (B2) and the Dashboard line (§5.6).
public enum AutoBackupRules {
    // MARK: Due (D-2, §5.1)

    /// True when a run should start now. `status` nil = none yet. A newer build's status never runs
    /// (the caller doesn't call this then).
    public static func isDue(enabled: Bool, storeOpened: Bool, gateHeld: Bool, protectedDataAvailable: Bool,
                             running: Bool, status: AutoBackupStatus?, now: Date, timeZone: TimeZone) -> Bool {
        guard enabled, storeOpened, !gateHeld, protectedDataAvailable, !running else { return false }
        return !hasResultToday(status, now: now, timeZone: timeZone) && !inBackOff(status, now: now)
    }

    /// After a run that didn't check out or didn't finish, the next automatic try waits 3 hours
    /// (Back up now doesn't wait; a folder that can't be reached or a full phone is tried again at once,
    /// those checks write nothing).
    public static let backOffSeconds: TimeInterval = 3 * 3600

    public static func inBackOff(_ status: AutoBackupStatus?, now: Date) -> Bool {
        guard let attempt = status?.lastAttempt, attempt.outcome == .verifyFailed || attempt.outcome == .interrupted else { return false }
        let since = now.timeIntervalSince(attempt.at)
        return since >= 0 && since < backOffSeconds
    }

    /// A good or up-to-date result was recorded today for the folder chosen now.
    public static func hasResultToday(_ status: AutoBackupStatus?, now: Date, timeZone: TimeZone) -> Bool {
        guard let status, let day = status.lastResultDay, let folder = status.folder else { return false }
        return day == AutoBackupNames.dayKey(now, timeZone: timeZone) && status.lastResultFolderId == folder.choiceId
    }

    /// "Up to date": the data's content hash is the last good backup's, in the same chosen folder, and
    /// that folder is still there and passes its manifest size check (`lastFolderPasses`, B12).
    public static func isUpToDate(contentHash: String, status: AutoBackupStatus?, lastFolderPasses: Bool) -> Bool {
        guard let status, let good = status.lastGood, let folder = status.folder else { return false }
        return good.contentHash == contentHash && good.folderId == folder.choiceId && lastFolderPasses
    }

    // MARK: Background estimate (N2)

    /// The first run's throughput guess (conservative: a slow phone writing to a busy File Provider).
    public static let defaultThroughput: Double = 4 * 1024 * 1024
    /// Fixed margin for the snapshot, verify's decode and the rename.
    public static let marginSeconds: Double = 5

    /// Estimated seconds for a run of `bytes` (written, then read back once by verify).
    public static func estimatedSeconds(bytes: Int64, throughput: Double?) -> Double {
        let rate = max(throughput ?? defaultThroughput, 64 * 1024)
        return Double(bytes) * 2 / rate + marginSeconds
    }

    /// Start in the background only if the estimate fits the time iOS gave (N2).
    public static func fitsInBackground(bytes: Int64, throughput: Double?, remaining: Double) -> Bool {
        remaining.isFinite && estimatedSeconds(bytes: bytes, throughput: throughput) <= remaining
    }

    // MARK: Space floor (B10, AB-18)

    public static let minimumFreeBytes: Int64 = 1_000_000_000

    public struct Space: Equatable, Sendable {
        public var fits: Bool
        /// The backup's estimated size × 1.2.
        public var neededBytes: Int64
        /// What must stay free after the write: max(1 GB, 10 % of the volume).
        public var floorBytes: Int64
    }

    /// The estimated size × 1.2 must fit, AND after the write at least max(1 GB, 10 % of capacity)
    /// must stay free.
    public static func space(estimatedBytes: Int64, availableBytes: Int64, capacityBytes: Int64) -> Space {
        let needed = estimatedBytes + (estimatedBytes + 4) / 5
        let floor = max(minimumFreeBytes, capacityBytes / 10)
        let fits = availableBytes >= needed && availableBytes - estimatedBytes >= floor
        return Space(fits: fits, neededBytes: needed, floorBytes: floor)
    }

    // MARK: Lineage (B6, D-14)

    /// One of this install's own folders in the destination (its manifest's facts).
    public struct OwnFolder: Equatable, Sendable {
        public var sequence: Int
        public var runId: String
        public init(sequence: Int, runId: String) { self.sequence = sequence; self.runId = runId }
    }

    public struct Lineage: Equatable, Sendable {
        /// Start a new install id (the old lineage is kept, never pruned).
        public var conflict: Bool
        /// The next backup's sequence in the current lineage (after a conflict: of the NEW lineage).
        public var nextSequence: Int
    }

    /// `own` = folders whose manifest holds the current install id. A conflict: own folders but no
    /// status (a reinstall, a copied id), or an own folder newer than the last good one that is not
    /// this device's pending run (another phone with a cloned id, a lost status).
    public static func lineage(own: [OwnFolder], status: AutoBackupStatus?, installId: String) -> Lineage {
        let statusOfThisLineage = status.flatMap { $0.installId == installId ? $0 : nil }
        if !own.isEmpty, statusOfThisLineage == nil { return Lineage(conflict: true, nextSequence: 1) }
        let lastGoodSequence = statusOfThisLineage?.lastGood?.sequence ?? 0
        let pending = statusOfThisLineage?.pendingRun?.runId
        // This device's own runs: the pending rename, and killed runs whose folder failed the re-check.
        let mine = Set([pending].compactMap { $0 } + (statusOfThisLineage?.rejectedRunIds ?? []))
        if own.contains(where: { $0.sequence > lastGoodSequence && !mine.contains($0.runId) }) {
            return Lineage(conflict: true, nextSequence: 1)
        }
        let stored = statusOfThisLineage?.lastSequence ?? 0
        return Lineage(conflict: false, nextSequence: max(own.map(\.sequence).max() ?? 0, stored) + 1)
    }

    /// The newest backup in the folder newer than this install's data (`reference` = the last good
    /// backup's time, or the newest change in the store when there is none) — any lineage, any device.
    public static func newerBackup(candidates: [AutoBackupStatus.Newer], reference: Date?) -> AutoBackupStatus.Newer? {
        guard let newest = candidates.max(by: { $0.createdAt < $1.createdAt }) else { return nil }
        guard let reference else { return newest }
        return newest.createdAt > reference ? newest : nil
    }

    // MARK: Upload (B10, D-17)

    /// What iOS reported for one file: `isUploaded` (`ubiquitousItemIsUploadedKey`) — nil when the
    /// key doesn't report. `isUploading` is never evidence of anything.
    public struct UploadReport: Equatable, Sendable {
        public var isUploaded: Bool?
        public var isUploading: Bool?
        public init(isUploaded: Bool?, isUploading: Bool?) { self.isUploaded = isUploaded; self.isUploading = isUploading }
    }

    public static func uploadState(_ reports: [UploadReport]) -> AutoBackupUploadState {
        guard !reports.isEmpty, reports.allSatisfy({ $0.isUploaded != nil }) else { return .unknown }
        return reports.allSatisfy { $0.isUploaded == true } ? .uploaded : .waiting
    }

    // MARK: Location (§5.5)

    public struct LocationFacts: Equatable, Sendable {
        public var isUbiquitous: Bool?
        public var isShared: Bool?
        public var volumeIsRemovable: Bool?
        public var volumeIsLocal: Bool?
        public var path: String
        public init(isUbiquitous: Bool?, isShared: Bool?, volumeIsRemovable: Bool?, volumeIsLocal: Bool?, path: String) {
            self.isUbiquitous = isUbiquitous
            self.isShared = isShared
            self.volumeIsRemovable = volumeIsRemovable
            self.volumeIsLocal = volumeIsLocal
            self.path = path
        }
    }

    /// nil = unknown (the folder name only, no location words).
    public static func location(_ facts: LocationFacts) -> AutoBackupLocation? {
        if facts.isShared == true { return .sharedFolder }
        if facts.isUbiquitous == true || facts.path.contains("/Library/Mobile Documents/") { return .iCloudDrive }
        if facts.volumeIsRemovable == true || facts.volumeIsLocal == false { return .removableOrServer }
        // "On My iPhone" is the Files app's local File Provider storage (the app group of Files).
        if facts.path.contains("/File Provider Storage/") { return .onThisPhone }
        return nil
    }

    // MARK: References (B2, AB-GR-16)

    /// Every reference in `document` whose target is not in the document, keyed by kind
    /// (`transaction.categoryId`, …) → the referenced ids.
    public static func danglingReferences(in document: BackupDocument) -> [String: Set<UUID>] {
        let accounts = Set(document.accounts.map(\.id))
        let categories = Set(document.categories.map(\.id))
        let rules = Set(document.recurringRules.map(\.id))
        let valuations = Set(document.valuations.map(\.id))
        var out: [String: Set<UUID>] = [:]
        func check(_ kind: String, _ id: UUID?, in set: Set<UUID>) {
            guard let id, !set.contains(id) else { return }
            out[kind, default: []].insert(id)
        }
        for t in document.transactions {
            check("transaction.accountId", t.accountId, in: accounts)
            check("transaction.toAccountId", t.toAccountId, in: accounts)
            check("transaction.categoryId", t.categoryId, in: categories)
            check("transaction.recurringRuleId", t.recurringRuleId, in: rules)
        }
        for c in document.categories { check("category.parentId", c.parentId, in: categories) }
        for r in document.recurringRules {
            check("rule.accountId", r.accountId, in: accounts)
            check("rule.toAccountId", r.toAccountId, in: accounts)
            check("rule.categoryId", r.categoryId, in: categories)
        }
        for b in document.budgets { check("budget.categoryId", b.categoryId, in: categories) }
        for v in document.valuations { check("valuation.accountId", v.accountId, in: accounts) }
        for h in document.holdings {
            check("holding.valuationId", h.valuationId, in: valuations)
            check("holding.accountId", h.accountId, in: accounts)
        }
        return out
    }

    /// The ids of every record of each referenced type in the STORE (not only the backup's scope).
    public struct StoreIds: Equatable, Sendable {
        public var accounts: Set<UUID>
        public var categories: Set<UUID>
        public var rules: Set<UUID>
        public var valuations: Set<UUID>
        public init(accounts: Set<UUID>, categories: Set<UUID>, rules: Set<UUID>, valuations: Set<UUID>) {
            self.accounts = accounts
            self.categories = categories
            self.rules = rules
            self.valuations = valuations
        }
    }

    /// References broken only in the document: their target exists in the store but not in the
    /// backup (empty = every reference resolves or was already dangling in the store, B2).
    public static func brokenReferences(in document: BackupDocument, store: StoreIds) -> [String: Set<UUID>] {
        var broken: [String: Set<UUID>] = [:]
        for (kind, ids) in danglingReferences(in: document) {
            let field = kind.split(separator: ".").last.map(String.init) ?? kind
            let targets: Set<UUID>
            switch field {
            case "accountId", "toAccountId": targets = store.accounts
            case "categoryId", "parentId": targets = store.categories
            case "recurringRuleId": targets = store.rules
            case "valuationId": targets = store.valuations
            default: targets = []
            }
            let inStore = ids.intersection(targets)
            if !inStore.isEmpty { broken[kind] = inStore }
        }
        return broken
    }

    // MARK: Dashboard line and upload warning (§5.6, AB-14, AB-28)

    public static let quietDays = 3
    public static let uploadWarningDays = 2

    /// The Dashboard's calm line: only when on, and the folder must be chosen again (at once — except
    /// a removable drive or a server, which is often simply not connected: the 3-day rule), or the last
    /// attempt failed and there has been no good result for 3 days (since it was turned on, if there
    /// never was one).
    public static func showsDashboardLine(enabled: Bool, status: AutoBackupStatus?, now: Date) -> Bool {
        guard enabled, let status, let attempt = status.lastAttempt else { return false }
        let removable = status.folder?.location == AutoBackupLocation.removableOrServer.rawValue
        if attempt.outcome == .folderUnreachable, !removable { return true }
        guard !attempt.outcome.isGood else { return false }
        guard let since = status.lastGood?.at ?? status.enabledAt else { return false }
        return now.timeIntervalSince(since) >= Double(quietDays) * 86_400
    }

    /// The newest backup hasn't reported uploaded for `days` days (Settings at 2, Dashboard at 3).
    public static func notUploaded(status: AutoBackupStatus?, now: Date, days: Int) -> Bool {
        guard let status, let good = status.lastGood, let upload = status.upload,
              upload.folderName == good.folderName, upload.state == .waiting else { return false }
        return now.timeIntervalSince(good.at) >= Double(days) * 86_400
    }
}
