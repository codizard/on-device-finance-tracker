import Foundation

/// The outcome of one automatic backup run (§5.6). Stored by raw value in `autoBackupStatus`.
public enum AutoBackupOutcome: String, Codable, CaseIterable, Sendable {
    case success, upToDate, folderUnreachable, noSpace, verifyFailed, interrupted

    /// A good result: a verified backup exists (written now, or the last one still matches the data).
    public var isGood: Bool { self == .success || self == .upToDate }
}

/// UserDefaults `autoBackupStatus` (device-only, not in backups; pinned key, golden JSON). Version 1.
/// A value with a higher `version` is a newer build's: this build never rewrites it and runs nothing
/// (AB-GR-9). A value that can't be read at all is ignored (as if there were none) and replaced by
/// the next run — a damaged status must not stop backups forever.
public struct AutoBackupStatus: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    /// The folder the user chose (the bookmark itself is the `autoBackupFolderBookmark` key).
    public struct Folder: Codable, Equatable, Sendable {
        /// New at every pick: "the same chosen folder" in the up-to-date rule (B12).
        public var choiceId: String
        public var displayName: String
        /// The standardised path at the pick: a bookmark that resolves elsewhere (the folder was
        /// moved, e.g. into Recently Deleted) is "can't reach", never followed (AB-4).
        public var path: String
        /// `AutoBackupLocation` raw value, nil = unknown (no location words).
        public var location: String?
        /// When this folder was picked (GR-19 B-1). Retention deletes only own backups created at or
        /// after it: a backup the user moved INTO this folder before picking it (e.g. "kept forever")
        /// is never a candidate. nil = a status from before this field: the first good run sets it
        /// to that run's time and prunes nothing (fail safe). Absent in JSON = nil (additive).
        public var chosenAt: Date?

        public init(choiceId: String, displayName: String, path: String, location: String?, chosenAt: Date? = nil) {
            self.choiceId = choiceId
            self.displayName = displayName
            self.path = path
            self.location = location
            self.chosenAt = chosenAt
        }
    }

    /// The last verified backup. Set only after the rename (AB-11).
    public struct Good: Codable, Equatable, Sendable {
        public var at: Date
        public var folderName: String
        /// `Folder.choiceId` of the folder it was written to (B12).
        public var folderId: String
        public var sequence: Int
        public var runId: String
        public var contentHash: String
        public var sizeBytes: Int64
        public var transactions: Int
        public var receipts: Int
        /// Receipt file names listed `unreadable` in that backup (Settings names them, B4).
        public var unreadable: [String]

        public init(at: Date, folderName: String, folderId: String, sequence: Int, runId: String, contentHash: String,
                    sizeBytes: Int64, transactions: Int, receipts: Int, unreadable: [String]) {
            self.at = at
            self.folderName = folderName
            self.folderId = folderId
            self.sequence = sequence
            self.runId = runId
            self.contentHash = contentHash
            self.sizeBytes = sizeBytes
            self.transactions = transactions
            self.receipts = receipts
            self.unreadable = unreadable
        }
    }

    public struct Attempt: Codable, Equatable, Sendable {
        public var at: Date
        /// `AutoBackupOutcome` raw value (kept as text: an unknown one reads as interrupted).
        public var outcomeRaw: String
        /// noSpace: what the backup needs and what must stay free.
        public var neededBytes: Int64?
        public var floorBytes: Int64?

        public init(at: Date, outcome: AutoBackupOutcome, neededBytes: Int64? = nil, floorBytes: Int64? = nil) {
            self.at = at
            outcomeRaw = outcome.rawValue
            self.neededBytes = neededBytes
            self.floorBytes = floorBytes
        }

        public var outcome: AutoBackupOutcome { AutoBackupOutcome(rawValue: outcomeRaw) ?? .interrupted }
    }

    /// Stored just before the rename, so a run killed after it is recognised (§11, N6).
    public struct Pending: Codable, Equatable, Sendable {
        public var runId: String
        public var sequence: Int
        public var folderName: String
        public var contentHash: String
        public var at: Date

        public init(runId: String, sequence: Int, folderName: String, contentHash: String, at: Date) {
            self.runId = runId
            self.sequence = sequence
            self.folderName = folderName
            self.contentHash = contentHash
            self.at = at
        }
    }

    /// A backup in the chosen folder newer than this install's data (B6): the Settings notice.
    public struct Newer: Codable, Equatable, Sendable {
        public var folderName: String
        public var createdAt: Date
        public init(folderName: String, createdAt: Date) { self.folderName = folderName; self.createdAt = createdAt }
    }

    /// The newest backup's upload state, as iOS reported it (B10).
    public struct Upload: Codable, Equatable, Sendable {
        /// `AutoBackupUploadState` raw value.
        public var stateRaw: String
        public var checkedAt: Date
        public var folderName: String
        public init(state: AutoBackupUploadState, checkedAt: Date, folderName: String) {
            stateRaw = state.rawValue
            self.checkedAt = checkedAt
            self.folderName = folderName
        }
        public var state: AutoBackupUploadState { AutoBackupUploadState(rawValue: stateRaw) ?? .unknown }
    }

    /// AB2 retention bookkeeping (§5.4, B7, B9). nil until the first prune (never written by AB1 builds,
    /// which ignore and drop it — the pins are in the manifests too).
    public struct Retention: Codable, Equatable, Sendable {
        /// Local day (`yyyy-MM-dd`) of `deletedToday`.
        public var day: String?
        /// Deletions done on `day` (≤ 5 per local day across runs, B9).
        public var deletedToday: Int
        /// The last prune was suspended: the newest backup is dated more than a day after the clock.
        public var suspended: Bool
        /// Shrink pins (B7) by folder name → until; a copy of the manifests' so a pin outlives the
        /// backup that recorded it. Expired ones are KEPT (a clock jumped forward must not lose one for
        /// good; only the plan filters by time); a pin goes once its folder is gone (GR-19 N-5).
        public var shrinkPins: [String: Date]

        public init(day: String? = nil, deletedToday: Int = 0, suspended: Bool = false, shrinkPins: [String: Date] = [:]) {
            self.day = day
            self.deletedToday = deletedToday
            self.suspended = suspended
            self.shrinkPins = shrinkPins
        }

        private enum CodingKeys: String, CodingKey { case day, deletedToday, suspended, shrinkPins }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            day = try c.decodeIfPresent(String.self, forKey: .day)
            deletedToday = try c.decodeIfPresent(Int.self, forKey: .deletedToday) ?? 0
            suspended = try c.decodeIfPresent(Bool.self, forKey: .suspended) ?? false
            shrinkPins = try c.decodeIfPresent([String: Date].self, forKey: .shrinkPins) ?? [:]
        }
    }

    public var version: Int
    /// The install id the sequence numbers belong to (D-13).
    public var installId: String?
    public var folder: Folder?
    public var lastGood: Good?
    public var lastAttempt: Attempt?
    public var pendingRun: Pending?
    /// Local day (`yyyy-MM-dd`) of the last good or up-to-date result, and the folder it was for.
    public var lastResultDay: String?
    public var lastResultFolderId: String?
    /// The highest sequence this install's lineage used (D-14).
    public var lastSequence: Int
    /// Receipt file name → consecutive runs it could not be read while the device was unlocked (B4).
    public var unreadableRuns: [String: Int]
    /// Run ids of this install's own folders that failed the killed-after-rename re-check (N6): kept,
    /// never counted, never a lineage conflict.
    public var rejectedRunIds: [String]
    /// Measured by the last run (N2).
    public var throughputBytesPerSecond: Double?
    /// When automatic backup was turned on (the Dashboard line's "3 days" before a first success).
    public var enabledAt: Date?
    public var newerBackup: Newer?
    public var upload: Upload?
    /// AB2: nil until the first prune.
    public var retention: Retention?

    public init(version: Int = AutoBackupStatus.currentVersion, installId: String? = nil, folder: Folder? = nil,
                lastGood: Good? = nil, lastAttempt: Attempt? = nil, pendingRun: Pending? = nil,
                lastResultDay: String? = nil, lastResultFolderId: String? = nil, lastSequence: Int = 0,
                unreadableRuns: [String: Int] = [:], rejectedRunIds: [String] = [], throughputBytesPerSecond: Double? = nil,
                enabledAt: Date? = nil,
                newerBackup: Newer? = nil, upload: Upload? = nil, retention: Retention? = nil) {
        self.version = version
        self.installId = installId
        self.folder = folder
        self.lastGood = lastGood
        self.lastAttempt = lastAttempt
        self.pendingRun = pendingRun
        self.lastResultDay = lastResultDay
        self.lastResultFolderId = lastResultFolderId
        self.lastSequence = lastSequence
        self.unreadableRuns = unreadableRuns
        self.rejectedRunIds = rejectedRunIds
        self.throughputBytesPerSecond = throughputBytesPerSecond
        self.enabledAt = enabledAt
        self.newerBackup = newerBackup
        self.upload = upload
        self.retention = retention
    }

    private enum CodingKeys: String, CodingKey {
        case version, installId, folder, lastGood, lastAttempt, pendingRun, lastResultDay, lastResultFolderId,
             lastSequence, unreadableRuns, rejectedRunIds, throughputBytesPerSecond, enabledAt, newerBackup, upload, retention
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        installId = try c.decodeIfPresent(String.self, forKey: .installId)
        folder = try c.decodeIfPresent(Folder.self, forKey: .folder)
        lastGood = try c.decodeIfPresent(Good.self, forKey: .lastGood)
        lastAttempt = try c.decodeIfPresent(Attempt.self, forKey: .lastAttempt)
        pendingRun = try c.decodeIfPresent(Pending.self, forKey: .pendingRun)
        lastResultDay = try c.decodeIfPresent(String.self, forKey: .lastResultDay)
        lastResultFolderId = try c.decodeIfPresent(String.self, forKey: .lastResultFolderId)
        lastSequence = try c.decodeIfPresent(Int.self, forKey: .lastSequence) ?? 0
        unreadableRuns = try c.decodeIfPresent([String: Int].self, forKey: .unreadableRuns) ?? [:]
        rejectedRunIds = try c.decodeIfPresent([String].self, forKey: .rejectedRunIds) ?? []
        throughputBytesPerSecond = try c.decodeIfPresent(Double.self, forKey: .throughputBytesPerSecond)
        enabledAt = try c.decodeIfPresent(Date.self, forKey: .enabledAt)
        newerBackup = try c.decodeIfPresent(Newer.self, forKey: .newerBackup)
        upload = try c.decodeIfPresent(Upload.self, forKey: .upload)
        // A damaged AB2 part makes the whole status unreadable (as any damage): the next run then
        // starts a new lineage and the old one is never pruned — never a reset deletion count.
        retention = try c.decodeIfPresent(Retention.self, forKey: .retention)
    }

    public func encoded() throws -> Data {
        let encoder = AutoBackupJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    private struct VersionProbe: Decodable { var version: Int }

    /// nil data = no status yet.
    public static func read(_ data: Data?) -> AutoBackupRead<AutoBackupStatus>? {
        guard let data else { return nil }
        guard let probe = try? JSONDecoder().decode(VersionProbe.self, from: data) else { return .unreadable }
        guard probe.version <= currentVersion else { return .newerVersion(probe.version) }
        guard probe.version == currentVersion, let value = try? AutoBackupJSON.decoder().decode(Self.self, from: data)
        else { return .unreadable }
        return .readable(value)
    }
}

/// The newest backup's upload state (B10, D-17).
public enum AutoBackupUploadState: String, Codable, Sendable {
    /// Every file reports uploaded.
    case uploaded
    /// Every file reports, and at least one is not uploaded yet.
    case waiting
    /// At least one file doesn't report (not iCloud Drive, or the keys aren't available): no upload
    /// words at all — the app never says the copy is off the phone.
    case unknown
}

/// Where the chosen folder is (§5.5). Classification from resource values; unknown → no claim.
public enum AutoBackupLocation: String, Codable, Sendable {
    case iCloudDrive, onThisPhone, removableOrServer, sharedFolder
}
