import Foundation

/// Every sentence the automatic backup shows (AUTO_BACKUP.md §5.5, §5.6 — "says what is safe first").
/// Views only render these. Dates: "today 9:14 AM", "yesterday 9:14 AM", "Oct 30, 9:14 AM" (another
/// year: "Oct 30, 2025, 9:14 AM"), in the given locale and time zone.
public struct AutoBackupText: Sendable {
    public var now: Date
    public var locale: Locale
    public var timeZone: TimeZone

    public init(now: Date, locale: Locale = .current, timeZone: TimeZone = .current) {
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        return calendar
    }

    private func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.calendar = calendar
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    private func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// "Oct 30" (this year) or "Oct 30, 2025".
    public func day(_ date: Date) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatter(sameYear ? "MMMd" : "yMMMd").string(from: date)
    }

    /// "today 9:14 AM", "yesterday 9:14 AM", "Oct 30, 9:14 AM".
    public func when(_ date: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today \(time(date))" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday \(time(date))"
        }
        return "\(day(date)), \(time(date))"
    }

    /// "today", "yesterday", "on Oct 30" — for short lines.
    public func dayWords(_ date: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        return day(date)
    }

    public static func size(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }

    public static func count(_ n: Int, _ one: String, _ many: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return "\(formatter.string(from: NSNumber(value: n)) ?? "\(n)") \(n == 1 ? one : many)"
    }

    // MARK: Settings (§5.6)

    public static let sectionTitle = "Automatic Backup"
    public static let toggleTitle = "Back up every day"
    public static let offFooter = "A full backup and spreadsheets, saved once a day to a folder you choose. "
        + "Excel and Numbers open the spreadsheets."
    /// N11 / AB-36.
    public static let keepForever = "To keep a backup forever, rename it or move it out of this folder."
    public static let newerSettings = "Automatic backup was set up by a newer version of My Private Tally."

    /// The turn-on sheet (§5.5).
    public static let chooseTitle = "Choose where to keep your backups"
    public static let chooseBody = "My Private Tally will save a full backup and spreadsheets there once a day, when you "
        + "leave the app. Pick a folder in iCloud Drive so a copy can leave this iPhone: it protects you if the phone "
        + "is lost or broken. A folder on this iPhone only protects you from problems with the app."
    public static let chooseButton = "Choose Folder…"

    /// The footer under the folder row (§5.5); nil = unknown location (folder name only).
    public static func locationFooter(_ location: AutoBackupLocation?) -> String? {
        switch location {
        case .iCloudDrive?: return "iOS uploads this folder to iCloud. Until a backup is uploaded, it is only on this iPhone."
        case .onThisPhone?: return "This folder is on this iPhone. It protects you from app problems, not from losing the "
            + "phone. Choose a folder in iCloud Drive for that."
        case .removableOrServer?: return "Backups are saved only while this drive or server is connected."
        case .sharedFolder?: return "This folder is shared. People you shared it with can see your backups."
        case nil: return nil
        }
    }

    public static func locationName(_ location: AutoBackupLocation?) -> String? {
        switch location {
        case .iCloudDrive?: return "iCloud Drive"
        case .onThisPhone?: return "On My iPhone"
        case .removableOrServer?: return "Drive or server"
        case .sharedFolder?: return "Shared folder in iCloud Drive"
        case nil: return nil
        }
    }

    /// The upload line under "Last backup" (B10): nil = no upload words at all.
    public static func uploadLine(_ state: AutoBackupUploadState?) -> String? {
        switch state {
        case .uploaded?: return "Uploaded to iCloud"
        case .waiting?: return "Saved on this iPhone, waiting to upload"
        case .unknown?, nil: return nil
        }
    }

    public static let uploadWarning = "Your latest backups haven't reached iCloud yet. iCloud storage may be full."

    /// The "Last backup" row for the last attempt (§5.6 outcome copy).
    public func lastBackupLine(_ status: AutoBackupStatus) -> String {
        let folder = status.folder?.displayName ?? "your backup folder"
        guard let attempt = status.lastAttempt else {
            if let good = status.lastGood { return "Last backup: \(when(good.at)) · \(folder)" }
            return "No backup yet."
        }
        switch attempt.outcome {
        case .success:
            let at = status.lastGood?.at ?? attempt.at
            return "Last backup: \(when(at)) · \(folder)"
        case .upToDate:
            let at = status.lastGood?.at ?? attempt.at
            return "Up to date · last backup \(when(at)). Nothing changed since."
        case .folderUnreachable:
            return "Can't reach the backup folder. Your earlier backups are kept. Choose the folder again."
        case .noSpace:
            let needed = Self.size(attempt.neededBytes ?? 0)
            let floor = Self.size(attempt.floorBytes ?? AutoBackupRules.minimumFreeBytes)
            return "Not enough space on this iPhone for today's backup (it needs \(needed) and \(floor) left free). "
                + "Your earlier backups are kept."
        case .verifyFailed:
            return "Today's backup didn't check out, so it isn't counted. Your earlier backups are kept. The app will try again."
        case .interrupted:
            return "The last backup didn't finish. The app will try again next time you use it."
        }
    }

    /// The last good backup, shown under a problem line ("Last good backup: Oct 30, 9:14 AM").
    public func lastGoodLine(_ status: AutoBackupStatus) -> String? {
        guard let attempt = status.lastAttempt, !attempt.outcome.isGood, let good = status.lastGood else { return nil }
        return "Last good backup: \(when(good.at))"
    }

    /// "Backing up… 120 of 412 receipt photos" (AB-1 Running).
    public static func running(done: Int, total: Int) -> String {
        total > 0 ? "Backing up… \(done) of \(count(total, "receipt photo", "receipt photos"))" : "Backing up…"
    }

    /// "Backed up · 1,204 transactions, 37 receipt photos" (AB-12).
    public static func backedUp(transactions: Int, receipts: Int) -> String {
        "Backed up · \(count(transactions, "transaction", "transactions")), \(count(receipts, "receipt photo", "receipt photos"))"
    }

    /// "A newer backup from Nov 2 is in this folder." (B6)
    public func newerBackupLine(_ newer: AutoBackupStatus.Newer) -> String {
        "A newer backup from \(day(newer.createdAt)) is in this folder."
    }

    /// B4: "1 receipt photo couldn't be read and isn't in the backup: Oct 12 · Costco." — each by the
    /// transaction's date and payee, up to 5, then "and 3 more".
    public func unreadableLine(_ receipts: [(date: Date, payee: String)]) -> String? {
        guard !receipts.isEmpty else { return nil }
        let shown = receipts.prefix(5).map { "\(day($0.date)) · \($0.payee.isEmpty ? "No payee" : $0.payee)" }
        var list = shown.joined(separator: ", ")
        if receipts.count > 5 { list += " and \(receipts.count - 5) more" }
        let head = receipts.count == 1
            ? "1 receipt photo couldn't be read and isn't in the backup"
            : "\(receipts.count) receipt photos couldn't be read and aren't in the backup"
        return "\(head): \(list)."
    }

    // MARK: AB2: retention, the backups list, before restore / erase (§5.4, §5.6, §5.7)

    /// B9: the newest backup is dated more than a day after the device clock.
    public static let pruningSuspended = "Old backups aren't being removed: the date looks wrong."

    /// The Settings row that opens the list (AB-26): "Show backups (9)".
    public static func showBackups(_ count: Int) -> String { "Show backups (\(count))" }

    /// Settings' one calm line under "Show backups (N)" about backups kept longer than the usual 7 days
    /// and 4 weeks: shrink pins ("kept until Jan 5 because your data shrank" — the latest date when there
    /// are several) and before-restore / before-erase backups (kept until the user deletes them). nil
    /// when there are none.
    public func keptLongerLine(_ entries: [AutoBackupListEntry]) -> String? {
        let untils = entries.compactMap { entry -> Date? in
            if case let .keptUntil(until) = entry.kind { return until }
            return nil
        }
        let restores = entries.filter { $0.kind == .beforeRestore }.count
        let erases = entries.filter { $0.kind == .beforeErase }.count
        let changes = restores + erases
        let change = restores > 0 && erases > 0 ? "before a restore or an erase" : restores > 0 ? "before a restore" : "before an erase"
        func backups(_ n: Int) -> String { Self.count(n, "backup", "backups") }
        switch (untils.max(), changes) {
        case (nil, 0):
            return nil
        case let (until?, 0):
            return "\(backups(untils.count)) \(untils.count == 1 ? "is" : "are") kept until \(day(until)) because your data shrank."
        case (nil, _):
            return "\(backups(changes)) from \(change) \(changes == 1 ? "is" : "are") kept until you delete \(changes == 1 ? "it" : "them")."
        case let (until?, _):
            return "\(backups(untils.count + changes)) are kept longer: \(untils.count) until \(day(until)) because your data "
                + "shrank, \(changes) from \(change)."
        }
    }

    public static let backupsTitle = "Backups"
    /// The list's footer (AB-36, N11).
    public static let backupsFooter = keepForever
    public static let backupsEmpty = "No backups in this folder yet."

    /// The list's label for each kind (§5.6).
    public func label(_ kind: AutoBackupListKind) -> String {
        switch kind {
        case .automatic: return "Automatic"
        case .beforeRestore: return "Before restore"
        case .beforeErase: return "Before erase"
        case let .keptUntil(until): return "Kept until \(day(until)) (before a big change)"
        case .savedByYou: return "Saved by you"
        case .otherInstall: return "From another iPhone or an earlier setup"
        case .newerVersion: return "From a newer version of My Private Tally"
        case .incomplete: return "Incomplete"
        }
    }

    /// One row's detail line: "1,204 transactions · 37 receipt photos · 5 MB · Uploaded to iCloud".
    public static func listDetail(_ entry: AutoBackupListEntry) -> String? {
        var parts: [String] = []
        if let t = entry.transactions { parts.append(count(t, "transaction", "transactions")) }
        if let r = entry.receipts { parts.append(count(r, "receipt photo", "receipt photos")) }
        if let size = entry.sizeBytes { parts.append(Self.size(size)) }
        if let line = uploadLine(entry.upload) { parts.append(line) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The row's title: the backup's date and time, or the folder name when it has none.
    public func listTitle(_ entry: AutoBackupListEntry) -> String {
        guard let at = entry.createdAt else { return entry.folderName }
        return "\(day(at)), \(time(at))"
    }

    /// §5.7: while the pinned backup is written before a Restore / an Erase.
    public static let savingFirst = "Saving a backup of your current data first…"
    /// The manual save sheet offered when automatic backup is off (N7).
    public static let backUpFirstButton = "Back up everything… first"

    /// Why the before-restore / before-erase backup failed, in words (says what is safe first).
    public static func beforeChangeReason(_ outcome: AutoBackupOutcome?) -> String {
        switch outcome {
        case .folderUnreachable?: return "Can't reach the backup folder."
        case .noSpace?: return "Not enough space on this iPhone."
        case .verifyFailed?: return "The backup didn't check out."
        case .interrupted?, .success?, .upToDate?, nil: return "The backup didn't finish."
        }
    }

    /// "Couldn't back up your current data first: Can't reach the backup folder. Restore anyway?"
    public static func beforeChangeFailed(_ reason: String, erase: Bool) -> String {
        "Couldn't back up your current data first: \(reason) \(erase ? "Erase anyway?" : "Restore anyway?")"
    }

    // MARK: Dashboard, Import / Export, Privacy

    /// The Dashboard's calm line (AB-14).
    public func dashboardLine(_ status: AutoBackupStatus) -> String {
        if let good = status.lastGood { return "No backup since \(day(good.at)). Tap to see why." }
        return "No backup yet. Tap to see why."
    }

    /// After a backup of a store with sample data in it (S-N7).
    public static let sampleDataNotBackedUp = "Sample data isn't backed up."

    public static let dashboardUploadLine = "Your latest backup hasn't reached iCloud yet. Tap to see why."

    /// Import / Export → Backup footer line (D-16).
    public func importExportLine(enabled: Bool, status: AutoBackupStatus?) -> String {
        guard enabled else { return "Automatic backup is off — turn it on in Settings." }
        guard let good = status?.lastGood else { return "Automatic backup: no backup yet." }
        return "Automatic backup: last \(when(good.at))."
    }

    /// Settings → Privacy "Stays on this iPhone" detail (N8).
    public static func privacyStaysDetail(enabled: Bool) -> String {
        enabled ? "Stored on this iPhone, and backed up to the folder you chose."
            : "Your data and receipts are stored only on this device."
    }

    /// Settings → Privacy "No network" detail: + the iCloud Drive sentence with an iCloud Drive folder.
    public static func privacyNetworkDetail(enabled: Bool, location: AutoBackupLocation?) -> String {
        let base = "The app never connects to the internet."
        guard enabled, location == .iCloudDrive || location == .sharedFolder else { return base }
        return base + " iOS uploads the files you keep in iCloud Drive."
    }
}
