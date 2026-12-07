import Foundation
import SwiftData
import Security
import UIKit
import FinanceCore

/// Automatic backup (docs/requirements/AUTO_BACKUP.md, AB1 "A verified backup every day").
///
/// One run (§5.2): resolve the chosen folder from its bookmark → lineage check (B6) → snapshot on a
/// background context that is never saved (B2, N1; retried when the store saved meanwhile) → space
/// floor (B10) → write into a fresh temp folder `.FinanceTrackerBackup-inprogress-<runId>` whose FIRST
/// file is the claim `inprogress.json` and whose LAST is the manifest `backup-info.json` (B1) →
/// verify at real size by streaming (D-7, B3) → rename to `FinanceTrackerBackup-yyyy-MM-dd-HHmm-<4 hex>`
/// (never over anything, AB-GR-2) → record `lastGood` → clean up this install's own finished temp
/// folders → read the upload state (B10). Any failure keeps `lastGood` and every earlier backup.
///
/// Data safety (GUARDRAILS.md GR-19, AB-GR-*):
/// - reads only: the snapshot context has autosave off and is never saved, the document build is
///   insert-free; the only defaults written are this file's three keys; nothing is staged in the
///   app's sandbox (receipts stream from `ReceiptStore`'s folder straight into the destination);
/// - writes only inside its own new temp folder, every file created new (`BackupService.createNewFile`,
///   O_EXCL); the rename is a coordinated `.forMoving` move that fails if the target exists;
/// - its ONE delete (`removeOwnTempFolder`, G5 allow-list + verify.sh seatbelt) removes only a temp
///   folder this install claimed, whose run is over (not the current run, older than 1 hour) and that
///   holds only files a run writes — re-checked inside the coordinated `.forDeleting` block. Nothing
///   else is ever deleted, moved or overwritten (retention is AB2);
/// - the install id lives in the Keychain (this device only, never synchronised) and is only ever
///   ADDED (`SecItemAdd`); verify.sh bans `SecItemDelete` / `SecItemUpdate` in App/Sources;
/// - it never runs without an opened store (GR-13) and never during a data operation (the gate).
///
/// Not actor-isolated (Swift 5 mode): `run` is synchronous and runs on a utility-priority background
/// thread (`AutoBackupModel`); tests call it directly.
enum AutoBackupService {
    // MARK: Pinned locations (GR-9, AB-GR-9) — only this file names them

    static let enabledKey = "autoBackupEnabled"
    static let bookmarkKey = "autoBackupFolderBookmark"
    static let statusKey = "autoBackupStatus"
    static let keychainService = "com.codizard.financetracker.autobackup"
    static let keychainAccountPrefix = "installId."

    /// A temp folder is "over" only after this long (B1, AB-23).
    static let tempFolderMinimumAge: TimeInterval = 3600
    /// Snapshot attempts per run when the store saved during one (B2).
    static let maxSnapshotAttempts = 3

    // MARK: - Settings storage (UserDefaults)

    /// The three keys, read and written only here. A newer build's status is never rewritten.
    struct Settings {
        let defaults: UserDefaults

        var enabled: Bool { defaults.bool(forKey: AutoBackupService.enabledKey) }
        func setEnabled(_ on: Bool) {
            guard !statusIsNewer else { return }
            defaults.set(on, forKey: AutoBackupService.enabledKey)
        }

        var bookmark: Data? { defaults.data(forKey: AutoBackupService.bookmarkKey) }
        func setBookmark(_ data: Data) {
            guard !statusIsNewer else { return }
            defaults.set(data, forKey: AutoBackupService.bookmarkKey)
        }

        /// nil = none yet.
        var status: AutoBackupRead<AutoBackupStatus>? { AutoBackupStatus.read(defaults.data(forKey: AutoBackupService.statusKey)) }

        var statusIsNewer: Bool {
            if case .newerVersion? = status { return true }
            return false
        }

        /// The readable status, or a fresh one (none yet, or a damaged one — replaced by this run).
        var statusOrNew: AutoBackupStatus {
            if case let .readable(status)? = status { return status }
            return AutoBackupStatus()
        }

        /// Serialises every read-modify-write of the status in this process (a run on its thread, a
        /// folder pick or an upload refresh on the main thread).
        private static let statusLock = NSRecursiveLock()

        /// Reads the stored status, applies `change` and writes it — all under one lock, so a writer
        /// never puts back fields another writer changed meanwhile. Never a newer build's (AB-GR-9).
        @discardableResult
        func update(_ change: (inout AutoBackupStatus) -> Void) -> AutoBackupStatus? {
            Self.statusLock.lock()
            defer { Self.statusLock.unlock() }
            guard !statusIsNewer else { return nil }
            var status = statusOrNew
            change(&status)
            guard let data = try? status.encoded() else { return nil }
            defaults.set(data, forKey: AutoBackupService.statusKey)
            return status
        }

        #if DEBUG
        /// `-UITestAutoBackupOutcome newerSettings`: a newer build's status, in the throwaway suite only.
        func writeRawStatusForUITests(_ data: Data) {
            guard LaunchOptions.inMemoryStore, defaults !== UserDefaults.standard else { return }
            defaults.set(data, forKey: AutoBackupService.statusKey)
        }

        /// UI tests (in-memory runs) start from nothing — in the throwaway suite only.
        func resetForUITests() {
            for key in [AutoBackupService.enabledKey, AutoBackupService.bookmarkKey, AutoBackupService.statusKey] {
                defaults.removeObject(forKey: key)
            }
        }
        #endif
    }

    // MARK: - Install id (Keychain, add-only; D-13, N4)

    protocol InstallIdStore {
        /// The current id = the item with the highest n; nil when there is none.
        func current() throws -> String?
        /// Adds `installId.<n+1>` (a new lineage) and returns its id. Never updates or deletes.
        func addNext() throws -> String
    }

    struct InstallIdError: Error { let status: OSStatus }

    /// Generic-password items `installId.<n>` in `keychainService`: this device only, not
    /// synchronisable, written with `SecItemAdd` only.
    struct KeychainInstallIds: InstallIdStore {
        var service = AutoBackupService.keychainService

        /// The attributes every item is added with (pinned by `PinnedLocationsTests`).
        static func addQuery(service: String, index: Int, id: String) -> [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrService as String: service,
             kSecAttrAccount as String: AutoBackupService.keychainAccountPrefix + String(index),
             kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
             kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
             kSecValueData as String: Data(id.utf8)]
        }

        /// (n, id) of every item, by reading the attributes and then each item's data.
        private func items() throws -> [(Int, String)] {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service,
                                        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
                                        kSecMatchLimit as String: kSecMatchLimitAll,
                                        kSecReturnAttributes as String: true]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return [] }
            guard status == errSecSuccess, let rows = result as? [[String: Any]] else { throw InstallIdError(status: status) }
            var out: [(Int, String)] = []
            for row in rows {
                guard let account = row[kSecAttrAccount as String] as? String,
                      account.hasPrefix(AutoBackupService.keychainAccountPrefix),
                      let index = Int(account.dropFirst(AutoBackupService.keychainAccountPrefix.count)) else { continue }
                let one: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                          kSecAttrService as String: service,
                                          kSecAttrAccount as String: account,
                                          kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
                                          kSecMatchLimit as String: kSecMatchLimitOne,
                                          kSecReturnData as String: true]
                var data: CFTypeRef?
                guard SecItemCopyMatching(one as CFDictionary, &data) == errSecSuccess, let bytes = data as? Data,
                      let id = String(data: bytes, encoding: .utf8), UUID(uuidString: id) != nil else { continue }
                out.append((index, id))
            }
            return out
        }

        func current() throws -> String? { try items().max { $0.0 < $1.0 }?.1 }

        func addNext() throws -> String {
            var index = (try items().map(\.0).max() ?? 0) + 1
            for _ in 0..<20 {
                let id = UUID().uuidString
                let status = SecItemAdd(Self.addQuery(service: service, index: index, id: id) as CFDictionary, nil)
                if status == errSecSuccess { return id }
                guard status == errSecDuplicateItem else { throw InstallIdError(status: status) }
                index += 1   // someone added it meanwhile: never overwrite, take the next
            }
            throw InstallIdError(status: errSecDuplicateItem)
        }
    }

    /// In memory (tests, UI tests): the same add-only contract.
    final class MemoryInstallIds: InstallIdStore {
        private(set) var ids: [String]
        init(_ ids: [String] = []) { self.ids = ids }
        func current() throws -> String? { ids.last }
        func addNext() throws -> String {
            let id = UUID().uuidString
            ids.append(id)
            return id
        }
    }

    // MARK: - Environment (injectable for tests)

    struct Hooks {
        /// After the snapshot's fetch, before anything is written (a test saves here: B2).
        var afterSnapshot: (() -> Void)?
        /// Before each file is written (relative path); a test cancels or locks here.
        var beforeFile: ((String) -> Void)?
        /// A read error for this receipt (injected damage, B4).
        var receiptReadError: ((String) -> Error?)?
        /// A failure writing this receipt into the destination (full, a provider error: S-N3).
        var receiptWriteError: ((String) -> Error?)?
        /// A fault on the write path: the bytes written instead of the bytes read (B3 test).
        var writeTransform: ((String, Data) -> Data)?
        /// Between the write and the verify (a test changes a written byte: AB-9).
        var beforeVerify: ((URL) -> Void)?
        /// After the rename, before the status is recorded: return false to stop there ("killed").
        var afterRename: (() -> Bool)?
        /// AB2: between the ownership check and the coordinated delete (a test changes the folder here).
        var beforeDelete: ((URL) -> Void)?
    }

    struct Environment {
        var defaults: UserDefaults = AutoBackupService.liveDefaults
        var installIds: InstallIdStore = AutoBackupService.liveInstallIds
        var now: () -> Date = Date.init
        var timeZone: TimeZone = .current
        /// The user's locale: the first day of the week for weekly retention (§5.4).
        var locale: Locale = .current
        var receiptsDirectory: () -> URL = { ReceiptStore.directoryURL }
        var protectedDataAvailable: () -> Bool = { ProtectedData.isAvailable }
        /// (available for important usage, total) of the destination's volume; nil = can't tell.
        var capacity: (URL) -> (available: Int64, total: Int64)? = AutoBackupService.liveCapacity
        /// The app's own volume (the fallback for a destination that doesn't report its capacity).
        var appVolume = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        var uploadReport: (URL) -> AutoBackupRules.UploadReport = AutoBackupService.liveUploadReport
        var locationFacts: (URL) -> AutoBackupRules.LocationFacts = AutoBackupService.liveLocationFacts
        var appVersion: String = AutoBackupService.liveAppVersion
        var gate: DataOperationGate = .shared
        var saveCount: () -> Int = { StoreSaveCounter.shared.value }
        var hooks = Hooks()

        var settings: Settings { Settings(defaults: defaults) }
        var calendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return calendar
        }
        /// Local days and the user's calendar weeks (retention, §5.4).
        var retentionCalendar: Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            calendar.locale = locale
            return calendar
        }
    }

    // MARK: - The chosen folder (bookmark, AB-4)

    /// A path for comparing "the same place": standardised, without the `/private` firmlink prefix.
    static func comparablePath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    static func makeBookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Stores a newly picked folder (turn on / Change Folder…): its bookmark, a new choice id (B12),
    /// the display name and the location class. The old folder is forgotten, untouched (AB-15).
    /// Call within the folder's security scope.
    @discardableResult
    static func choose(folder url: URL, env: Environment) throws -> AutoBackupStatus {
        let settings = env.settings
        guard !settings.statusIsNewer else { return settings.statusOrNew }
        let bookmark = try makeBookmark(url)
        let now = env.now()
        let folder = AutoBackupStatus.Folder(choiceId: UUID().uuidString, displayName: url.lastPathComponent,
                                             path: comparablePath(url),
                                             location: AutoBackupRules.location(env.locationFacts(url))?.rawValue,
                                             chosenAt: now)
        settings.setBookmark(bookmark)
        return settings.update { status in
            status.folder = folder
            status.newerBackup = nil
            status.upload = nil
            if status.enabledAt == nil { status.enabledAt = now }
        } ?? settings.statusOrNew
    }

    /// Turns the feature on or off. Off keeps the bookmark (on again reuses it after a confirmation).
    static func setEnabled(_ on: Bool, env: Environment) {
        let settings = env.settings
        guard !settings.statusIsNewer else { return }
        settings.setEnabled(on)
        if on {
            let now = env.now()
            settings.update { status in
                if status.enabledAt == nil || status.lastGood == nil { status.enabledAt = now }
            }
        }
    }

    /// The bookmarked folder, inside its security scope (call `stop` when done); nil = can't reach it:
    /// no bookmark, it doesn't resolve, it resolves to another place than the one picked (moved,
    /// e.g. into Recently Deleted — never followed), or it is not a real folder. A stale bookmark of
    /// the same place is replaced.
    static func resolveFolder(env: Environment, status: AutoBackupStatus) -> (url: URL, stop: () -> Void)? {
        let settings = env.settings
        guard let bookmark = settings.bookmark, let picked = status.folder else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        let didAccess = url.startAccessingSecurityScopedResource()
        let stop = { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard comparablePath(url) == picked.path,
              (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
        else { stop(); return nil }
        if stale, let fresh = try? makeBookmark(url) { settings.setBookmark(fresh) }
        return (url, stop)
    }

    // MARK: - Run

    struct RunResult: Equatable {
        /// nil: nothing ran (a data operation holds the gate, or the status is a newer build's).
        var outcome: AutoBackupOutcome?
        var newerSettings = false
        var folderName: String?
        var transactions = 0
        var receipts = 0
        /// Why an interrupted run stopped (diagnostics only; never shown as the outcome copy).
        var detail: String?
    }

    /// Runs when due (§5.1): never without an opened store (GR-13, AB-GR-10), never while a data
    /// operation holds the gate, never while the device is locked, once a day per folder.
    static func runIfDue(container: ModelContainer?, reason: AutoBackupReason = .daily, env: Environment,
                         cancellation: AutoBackupCancellation = AutoBackupCancellation(),
                         progress: @escaping (Int, Int) -> Void = { _, _ in }) -> RunResult? {
        let settings = env.settings
        guard let container, !settings.statusIsNewer else { return nil }
        let status: AutoBackupStatus? = { if case let .readable(s)? = settings.status { return s }; return nil }()
        guard AutoBackupRules.isDue(enabled: settings.enabled, storeOpened: true, gateHeld: env.gate.isHeld,
                                    protectedDataAvailable: env.protectedDataAvailable(), running: false,
                                    status: status, now: env.now(), timeZone: env.timeZone) else { return nil }
        return run(container: container, reason: reason, env: env, cancellation: cancellation, progress: progress)
    }

    /// One run at a time in this process: a before-restore backup waits for a cancelled run to end
    /// (its status merge never lands after the new run's).
    private static let runLock = NSLock()

    /// One run, now (Back up now ignores the due rule, never the gate or the checks). `hold`: the
    /// data operation's own gate token — the before-restore / before-erase backup runs under it (N7);
    /// any OTHER operation holding the gate still stops it.
    static func run(container: ModelContainer, reason: AutoBackupReason, env: Environment,
                    cancellation: AutoBackupCancellation = AutoBackupCancellation(),
                    hold: DataOperationGate.Hold? = nil,
                    progress: @escaping (Int, Int) -> Void = { _, _ in }) -> RunResult {
        let settings = env.settings
        if settings.statusIsNewer { return RunResult(outcome: nil, newerSettings: true) }
        guard env.gate.register(cancellation, under: hold) else { return RunResult(outcome: nil) }
        defer { env.gate.unregister(cancellation) }
        runLock.lock()
        defer { runLock.unlock() }
        var runner = Runner(container: container, reason: reason, env: env, cancellation: cancellation, progress: progress)
        runner.hold = hold
        return runner.run()
    }

    // MARK: - Folder checks

    /// The manifest of a folder, by a coordinated read of that one small file (no download of the
    /// rest, N3). nil when it can't be read.
    static func readInfo(_ folder: URL) -> AutoBackupRead<AutoBackupInfo>? {
        let url = folder.appendingPathComponent(AutoBackupNames.infoFileName)
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
        return data.map(AutoBackupInfo.read)
    }

    /// GR-19 N-4: `name` in `folder` is Finder's `.DS_Store` and a regular file (not a folder, not a link):
    /// ignored by the "only run files" checks below. Exactly that name — never anything else.
    static func isFinderMetadata(_ name: String, in folder: URL) -> Bool {
        guard name == AutoBackupNames.finderMetadataName,
              let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
        else { return false }
        return attributes[.type] as? FileAttributeType == .typeRegular
    }

    static func isRealDirectory(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }

    /// The last good folder is still there and every listed file has its listed size (B12).
    static func passesSizeCheck(_ folder: URL) -> Bool {
        guard isRealDirectory(folder), case .readable? = readInfo(folder) else { return false }
        return (try? BackupService.checkComplete(folder)) != nil
    }

    /// B1 / AB-GR-21: `url` is a temp folder this install claimed and whose run is over: a real
    /// folder (no link), a direct child of `destination`, named `.FinanceTrackerBackup-inprogress-
    /// <runId>`, its claim readable (known version) with this `installId` and the same `runId`, not a
    /// run of this process (`currentRunIds`), claimed more than 1 hour ago with nothing in it changed
    /// in the last hour, and holding only files a run writes. Links are never followed.
    static func isOwnFinishedTempFolder(_ url: URL, destination: URL, installId: String,
                                        currentRunIds: Set<String>, now: Date) -> Bool {
        let fileManager = FileManager.default
        guard comparablePath(url.deletingLastPathComponent()) == comparablePath(destination),
              let runId = AutoBackupNames.runId(fromTempName: url.lastPathComponent),
              !currentRunIds.contains(runId),
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let claimData = try? Data(contentsOf: url.appendingPathComponent(AutoBackupNames.claimFileName)),
              case let .readable(claim) = AutoBackupClaim.read(claimData),
              claim.installId == installId, claim.runId == runId,
              now.timeIntervalSince(claim.createdAt) > tempFolderMinimumAge
        else { return false }
        func recent(_ attributes: [FileAttributeKey: Any]) -> Bool {
            guard let modified = attributes[.modificationDate] as? Date else { return true }
            return now.timeIntervalSince(modified) <= tempFolderMinimumAge
        }
        guard let top = try? fileManager.contentsOfDirectory(atPath: url.path) else { return false }
        for name in top where !isFinderMetadata(name, in: url) {
            guard let item = try? fileManager.attributesOfItem(atPath: url.appendingPathComponent(name).path),
                  !recent(item) else { return false }
            let type = item[.type] as? FileAttributeType
            if name == AutoBackupNames.receiptsFolderName {
                guard type == .typeDirectory,
                      let receipts = try? fileManager.contentsOfDirectory(atPath: url.appendingPathComponent(name).path)
                else { return false }
                for receipt in receipts where !isFinderMetadata(receipt, in: url.appendingPathComponent(name)) {
                    guard AutoBackupNames.isSafeReceiptName(receipt),
                          let file = try? fileManager.attributesOfItem(
                            atPath: url.appendingPathComponent(name).appendingPathComponent(receipt).path),
                          file[.type] as? FileAttributeType == .typeRegular, !recent(file) else { return false }
                }
            } else {
                guard AutoBackupNames.isRunFileName(name), type == .typeRegular else { return false }
            }
        }
        return true
    }

    /// AB1's ONLY delete (AB-23, AB-GR-21; verify.sh: the one removeItem of this file, here, after
    /// the guard). The ownership check runs again on the coordinated URL inside `.forDeleting`.
    @discardableResult
    static func removeOwnTempFolder(_ url: URL, destination: URL, installId: String, currentRunIds: Set<String>, now: Date) -> Bool {
        guard isOwnFinishedTempFolder(url, destination: destination, installId: installId, currentRunIds: currentRunIds, now: now)
        else { return false }
        var removed = false
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { coordinated in
            guard isOwnFinishedTempFolder(coordinated, destination: destination, installId: installId,
                                          currentRunIds: currentRunIds, now: now) else { return }
            removed = (try? FileManager.default.removeItem(at: coordinated)) != nil
        }
        return removed
    }

    /// Step 9: every own finished temp folder in the destination (direct children only).
    static func cleanUpOwnTempFolders(destination: URL, installId: String, currentRunIds: Set<String>, now: Date) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: destination.path) else { return }
        for name in names where name.hasPrefix(AutoBackupNames.tempPrefix) {
            removeOwnTempFolder(destination.appendingPathComponent(name), destination: destination, installId: installId,
                                currentRunIds: currentRunIds, now: now)
        }
    }

    // MARK: - Retention's delete (AB2, AB-22, AB-GR-6)

    /// D-5 / B5 / AB-GR-6: the manifest of `url` when it is one of THIS install's own finished
    /// automatic backups, by identity AND content; nil otherwise (never deleted). Metadata only (N3):
    /// - a direct child of the resolved `destination`, not the destination itself;
    /// - a real directory (`isSymbolicLinkKey` false; links are never resolved or followed);
    /// - named `FinanceTrackerBackup-yyyy-MM-dd-HHmm-<4 hex>(-n)` with the current install id's tag;
    /// - `backup-info.json` readable WITHOUT a download (an uncoordinated read: an evicted manifest is
    ///   not a candidate), of the known version, with the current `installId` and `folderName` = name;
    /// - every listed file present, a regular file, of the listed size, modified no later than
    ///   `createdAt` + 1 hour (the manifest too); nothing else in the folder (but Finder's `.DS_Store`, N-4).
    static func ownBackupInfo(_ url: URL, destination: URL, installId: String) -> AutoBackupInfo? {
        let fileManager = FileManager.default
        let name = url.lastPathComponent
        guard comparablePath(url.deletingLastPathComponent()) == comparablePath(destination),
              comparablePath(url) != comparablePath(destination),
              AutoBackupNames.tagInFinalName(name) == AutoBackupNames.tag(of: installId),
              AutoBackupNames.tag(of: installId).count == 4
        else { return nil }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        guard let values = try? fresh.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == false,
              let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let data = try? Data(contentsOf: url.appendingPathComponent(AutoBackupNames.infoFileName)),
              case let .readable(info) = AutoBackupInfo.read(data),
              info.installId == installId, info.folderName == name
        else { return nil }
        let latest = info.createdAt.addingTimeInterval(3600)
        func regular(_ path: String, size: Int64?) -> Bool {
            guard let file = try? fileManager.attributesOfItem(atPath: url.appendingPathComponent(path).path),
                  file[.type] as? FileAttributeType == .typeRegular,
                  let modified = file[.modificationDate] as? Date, modified <= latest else { return false }
            guard let size else { return true }
            return (file[.size] as? NSNumber)?.int64Value == size
        }
        var listed: Set<String> = [AutoBackupNames.infoFileName]
        for file in info.files {
            let parts = file.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.allSatisfy(AutoBackupNames.isSafeReceiptName),
                  parts.count == 1 || (parts.count == 2 && parts[0] == AutoBackupNames.receiptsFolderName),
                  !listed.contains(file.path), regular(file.path, size: file.size) else { return nil }
            listed.insert(file.path)
        }
        guard regular(AutoBackupNames.infoFileName, size: Int64(data.count)) else { return nil }
        // Nothing else: a folder the user added to is theirs now.
        guard let top = try? fileManager.contentsOfDirectory(atPath: url.path) else { return nil }
        for item in top where !isFinderMetadata(item, in: url) {
            if item == AutoBackupNames.receiptsFolderName {
                let receipts = url.appendingPathComponent(item, isDirectory: true)
                guard (try? fileManager.attributesOfItem(atPath: receipts.path))?[.type] as? FileAttributeType == .typeDirectory,
                      let inside = try? fileManager.contentsOfDirectory(atPath: receipts.path) else { return nil }
                for receipt in inside where !listed.contains("\(item)/\(receipt)") && !isFinderMetadata(receipt, in: receipts) {
                    return nil
                }
            } else if !listed.contains(item) {
                return nil
            }
        }
        return info
    }

    static func isOwnBackupFolder(_ url: URL, destination: URL, installId: String) -> Bool {
        ownBackupInfo(url, destination: destination, installId: installId) != nil
    }

    /// AB2's ONLY delete (AB-GR-6; verify.sh: the one `trashItem` and its one fallback `removeItem`,
    /// here, after the guard). The ownership check runs again on the coordinated URL inside
    /// `.forDeleting`; Trash where the provider has one, else remove.
    /// `createdNotBefore` (the folder's `chosenAt`, GR-19 B-1): a manifest dated earlier is never deleted —
    /// also re-checked inside the coordinated block.
    @discardableResult
    static func deleteOwnFolder(_ url: URL, destination: URL, installId: String, createdNotBefore: Date? = nil,
                                beforeCoordination: ((URL) -> Void)? = nil) -> Bool {
        func createdInTime(_ url: URL) -> Bool {
            guard let createdNotBefore else { return true }
            guard let info = ownBackupInfo(url, destination: destination, installId: installId) else { return false }
            return info.createdAt >= createdNotBefore
        }
        guard isOwnBackupFolder(url, destination: destination, installId: installId), createdInTime(url) else { return false }
        beforeCoordination?(url)
        var deleted = false
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { coordinated in
            guard isOwnBackupFolder(coordinated, destination: destination, installId: installId), createdInTime(coordinated) else { return }
            do {
                try FileManager.default.trashItem(at: coordinated, resultingItemURL: nil)
                deleted = true
            } catch {
                deleted = (try? FileManager.default.removeItem(at: coordinated)) != nil
            }
        }
        return deleted
    }

    /// B10: the newest backup's upload state from every file's `ubiquitousItemIsUploadedKey`.
    static func uploadState(of folder: URL, env: Environment) -> AutoBackupUploadState {
        guard case let .readable(info)? = readInfo(folder) else { return .unknown }
        let paths = info.files.map(\.path) + [AutoBackupNames.infoFileName]
        let reports = paths.map { path in
            env.uploadReport(path.split(separator: "/").reduce(folder) { $0.appendingPathComponent(String($1)) })
        }
        return AutoBackupRules.uploadState(reports)
    }

    /// Settings opened: the newest backup's upload state again (B10). Writes only the status.
    static func refreshUpload(env: Environment) {
        let settings = env.settings
        guard case let .readable(status)? = settings.status, let good = status.lastGood,
              let folder = resolveFolder(env: env, status: status) else { return }
        defer { folder.stop() }
        let state = uploadState(of: folder.url.appendingPathComponent(good.folderName), env: env)
        let upload = AutoBackupStatus.Upload(state: state, checkedAt: env.now(), folderName: good.folderName)
        settings.update { current in
            // Only for the backup it read (a run may have recorded a newer one meanwhile).
            if current.lastGood?.folderName == good.folderName, current.folder?.choiceId == status.folder?.choiceId {
                current.upload = upload
            }
        }
    }

    // MARK: - Live environment

    static var liveDefaults: UserDefaults {
        #if DEBUG
        if LaunchOptions.inMemoryStore, let suite = UserDefaults(suiteName: "com.codizard.financetracker.UITestAutoBackup") {
            return suite
        }
        #endif
        return .standard
    }

    static let liveInstallIds: InstallIdStore = {
        #if DEBUG
        if LaunchOptions.inMemoryStore { return MemoryInstallIds() }
        #endif
        return KeychainInstallIds()
    }()

    static func liveCapacity(_ url: URL) -> (available: Int64, total: Int64)? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let available = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity
        else { return nil }
        return (available, Int64(total))
    }

    static func liveUploadReport(_ url: URL) -> AutoBackupRules.UploadReport {
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey])
        return .init(isUploaded: values?.ubiquitousItemIsUploaded, isUploading: values?.ubiquitousItemIsUploading)
    }

    static func liveLocationFacts(_ url: URL) -> AutoBackupRules.LocationFacts {
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsSharedKey,
                                                       .volumeIsRemovableKey, .volumeIsLocalKey])
        return .init(isUbiquitous: values?.isUbiquitousItem, isShared: values?.ubiquitousItemIsShared,
                     volumeIsRemovable: values?.volumeIsRemovable, volumeIsLocal: values?.volumeIsLocal,
                     path: comparablePath(url))
    }

    static var liveAppVersion: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}

// MARK: - One run

extension AutoBackupService {
    /// Everything read from the store for one backup, in one consistent state.
    struct Snapshot {
        var document: BackupDocument
        var json: Data
        var contentHash: String
        var csvs: [(name: String, data: Data)]
        /// Receipts to copy (referenced, present in the app) with their sizes.
        var receipts: [(name: String, size: Int64)]
        /// Referenced but missing in the app already (counted, B4).
        var alreadyMissing: [String]
        var storeIds: AutoBackupRules.StoreIds
        /// Store counts minus the backup's scope exclusions (N9), computed apart from the build.
        var expected: AutoBackupInfo.Counts
        /// The newest change in the backed-up data (the newer-backup notice's reference without a
        /// last good backup).
        var latestChange: Date?
        var estimatedBytes: Int64
    }

    enum Stop: Error {
        case outcome(AutoBackupOutcome, needed: Int64? = nil, floor: Int64? = nil)
        case interrupted(String)
        case retry
    }

    struct Runner {
        let container: ModelContainer
        let reason: AutoBackupReason
        let env: Environment
        let cancellation: AutoBackupCancellation
        let progress: (Int, Int) -> Void
        var settings: Settings { env.settings }
        var status = AutoBackupStatus()
        var runIds: Set<String> = []
        var result = RunResult()
        /// The data operation this run is part of (before restore / erase), nil for daily / manual runs.
        var hold: DataOperationGate.Hold?
        /// The folder choice this run started with.
        var runFolderId: String?

        init(container: ModelContainer, reason: AutoBackupReason, env: Environment, cancellation: AutoBackupCancellation,
             progress: @escaping (Int, Int) -> Void) {
            self.container = container
            self.reason = reason
            self.env = env
            self.cancellation = cancellation
            self.progress = progress
        }

        mutating func run() -> RunResult {
            let read = settings.status
            status = settings.statusOrNew
            runFolderId = status.folder?.choiceId
            let hadStatus: Bool = { if case .readable? = read { return true }; return false }()
            let start = env.now()
            guard env.protectedDataAvailable() else { result.detail = "locked"; return finish(.interrupted) }
            guard let folder = resolveFolder(env: env, status: status) else { return finish(.folderUnreachable) }
            defer { folder.stop() }
            do {
                var installId = try env.installIds.current() ?? env.installIds.addNext()
                if status.installId != installId {
                    // Another lineage's numbers (a restored phone, a new id): they aren't this one's.
                    status.lastGood = nil
                    status.pendingRun = nil
                    status.lastSequence = 0
                }
                var scan = Scan(folder: folder.url, installId: installId)
                // This device's own killed run is never a lineage conflict, accepted or not.
                let pending = status.pendingRun
                acceptPendingRun(scan: scan, folder: folder.url, installId: installId)
                var lineageStatus = status
                lineageStatus.pendingRun = pending
                let lineage = AutoBackupRules.lineage(own: scan.own.map { .init(sequence: $0.info.sequence, runId: $0.info.runId) },
                                                      status: hadStatus && status.installId == installId ? lineageStatus : nil,
                                                      installId: installId)
                if lineage.conflict {
                    // B6: never out-rank or merge with that history: a new lineage, the old one kept.
                    installId = try env.installIds.addNext()
                    status.lastGood = nil
                    status.pendingRun = nil
                    status.lastSequence = 0
                    scan = Scan(folder: folder.url, installId: installId)
                }
                status.installId = installId
                defer {
                    let current = runIds
                    cleanUpOwnTempFolders(destination: folder.url, installId: installId, currentRunIds: current, now: env.now())
                }
                for _ in 0..<maxSnapshotAttempts {
                    do {
                        try attempt(folder: folder.url, installId: installId, sequence: lineage.conflict ? 1 : lineage.nextSequence,
                                    scan: scan, start: start)
                        return finish(result.outcome ?? .success)
                    } catch Stop.retry {
                        continue   // the store saved during the snapshot: a fresh one (B2)
                    }
                }
                result.detail = "the store saved during every snapshot"
                return finish(.interrupted)
            } catch let Stop.outcome(outcome, needed, floor) {
                return finish(outcome, needed: needed, floor: floor)
            } catch let Stop.interrupted(why) {
                result.detail = why
                return finish(.interrupted)
            } catch is KilledAfterRename {
                return result   // as if the process ended here: nothing more is recorded
            } catch {
                result.detail = "\(error)"
                return finish(.interrupted)
            }
        }

        /// Records the attempt (and a good result's day) and writes the status — never a newer build's.
        mutating func finish(_ outcome: AutoBackupOutcome, needed: Int64? = nil, floor: Int64? = nil) -> RunResult {
            let now = env.now()
            status.lastAttempt = .init(at: now, outcome: outcome, neededBytes: needed, floorBytes: floor)
            if outcome.isGood {
                status.lastResultDay = AutoBackupNames.dayKey(now, timeZone: env.timeZone)
                status.lastResultFolderId = status.folder?.choiceId
            }
            persist()
            result.outcome = outcome
            return result
        }

        /// Merges this run's own fields into the stored status (under the status lock): a folder chosen,
        /// or the feature turned off/on, while the run went is kept. When the folder changed, the
        /// run's folder-specific results (the day's result, the notice, the upload state) don't apply
        /// to the new folder and are left as stored.
        func persist() {
            let mine = status
            let runFolder = runFolderId
            settings.update { stored in
                let sameFolder = stored.folder?.choiceId == runFolder
                stored.installId = mine.installId
                stored.lastGood = mine.lastGood
                stored.lastAttempt = mine.lastAttempt
                stored.pendingRun = mine.pendingRun
                stored.lastSequence = mine.lastSequence
                stored.unreadableRuns = mine.unreadableRuns
                stored.rejectedRunIds = mine.rejectedRunIds
                stored.throughputBytesPerSecond = mine.throughputBytesPerSecond
                stored.retention = mine.retention
                if sameFolder {
                    // B-1: a status from before `chosenAt` gets it once, at its first pruning run.
                    if stored.folder != nil, stored.folder?.chosenAt == nil { stored.folder?.chosenAt = mine.folder?.chosenAt }
                    stored.lastResultDay = mine.lastResultDay
                    stored.lastResultFolderId = mine.lastResultFolderId
                    stored.newerBackup = mine.newerBackup
                    stored.upload = mine.upload
                }
            }
        }

        // MARK: Lineage scan (B6, N3)

        struct Scan {
            var own: [(name: String, info: AutoBackupInfo)] = []
            var all: [(name: String, info: AutoBackupInfo)] = []

            init(folder: URL, installId: String) {
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
                for name in names.sorted() where AutoBackupNames.isFinalName(name) {
                    let url = folder.appendingPathComponent(name)
                    guard isRealDirectory(url), case let .readable(info)? = readInfo(url), info.folderName == name else { continue }
                    all.append((name, info))
                    if info.installId == installId { own.append((name, info)) }
                }
            }
        }

        /// N6: a run killed after its rename left `pendingRun`; its folder counts only after a full
        /// hash re-check. Either way the pending mark goes.
        mutating func acceptPendingRun(scan: Scan, folder: URL, installId: String) {
            guard let pending = status.pendingRun else { return }
            status.pendingRun = nil
            guard status.installId == installId,
                  let own = scan.own.first(where: { $0.name == pending.folderName && $0.info.runId == pending.runId }) else { return }
            guard Runner.fullyVerified(folder.appendingPathComponent(own.name), info: own.info) else {
                // Kept and listed, never counted — and never mistaken for another device's later (G-N9).
                status.rejectedRunIds = Array((status.rejectedRunIds + [pending.runId]).suffix(50))
                return
            }
            let info = own.info
            status.lastGood = .init(at: info.createdAt, folderName: own.name, folderId: status.folder?.choiceId ?? "",
                                    sequence: info.sequence, runId: info.runId, contentHash: pending.contentHash,
                                    sizeBytes: info.files.reduce(0) { $0 + $1.size }, transactions: info.counts.transactions,
                                    receipts: info.counts.receipts, unreadable: info.unreadable)
            status.lastSequence = max(status.lastSequence, info.sequence)
            status.lastResultDay = AutoBackupNames.dayKey(info.createdAt, timeZone: env.timeZone)
            status.lastResultFolderId = status.folder?.choiceId
        }

        /// Every file hashed again against the manifest, `backup.json` decoded, the Restore read (N6).
        static func fullyVerified(_ url: URL, info: AutoBackupInfo) -> Bool {
            do {
                try BackupService.checkComplete(url)
                for file in info.files {
                    let fileURL = file.path.split(separator: "/").reduce(url) { $0.appendingPathComponent(String($1)) }
                    let (sha, size) = try BackupService.sha256(of: fileURL)
                    guard sha == file.sha256, size == file.size else { return false }
                }
                _ = try BackupCodec.decode(Data(contentsOf: url.appendingPathComponent(AutoBackupNames.backupFileName)))
                let package = try BackupService.readBackupContents(folder: url)
                return package.receiptCount == info.counts.receipts
            } catch {
                return false
            }
        }

        // MARK: One snapshot attempt

        func checkCanContinue() throws {
            if let reason = cancellation.cancelled { throw Stop.interrupted("cancelled: \(reason)") }
            if env.gate.isHeld(except: hold) { throw Stop.interrupted("a data operation started") }
            if !env.protectedDataAvailable() { throw Stop.interrupted("locked") }
        }

        mutating func attempt(folder: URL, installId: String, sequence: Int, scan: Scan, start: Date) throws {
            let savesBefore = env.saveCount()
            let createdAt = env.now()
            let snapshot = try takeSnapshot(createdAt: createdAt)
            env.hooks.afterSnapshot?()
            if env.saveCount() != savesBefore { throw Stop.retry }

            // B6: a backup of another install or lineage (another phone, this phone before a restore)
            // written after the newest change in this data → the notice with Restore.
            status.newerBackup = AutoBackupRules.newerBackup(
                candidates: scan.all.filter { $0.info.installId != installId }
                    .map { .init(folderName: $0.name, createdAt: $0.info.createdAt) },
                reference: snapshot.latestChange)

            // Up to date: write nothing (B12) — never before a Restore / an Erase: that backup is
            // always written, even when nothing changed (B8, AB-GR-14).
            if !reason.isBeforeChange, let good = status.lastGood,
               AutoBackupRules.isUpToDate(contentHash: snapshot.contentHash, status: status,
                                          lastFolderPasses: passesSizeCheck(folder.appendingPathComponent(good.folderName))) {
                status.upload = .init(state: uploadState(of: folder.appendingPathComponent(good.folderName), env: env),
                                      checkedAt: env.now(), folderName: good.folderName)
                result.folderName = good.folderName
                result.transactions = good.transactions
                result.receipts = good.receipts
                result.outcome = .upToDate
                return
            }

            // Space floor (B10).
            // The destination's volume; a provider that doesn't report it → this iPhone's own volume
            // (where an iCloud Drive folder's files wait to upload); neither → not written blind.
            guard let capacity = env.capacity(folder) ?? env.capacity(env.appVolume) else {
                let space = AutoBackupRules.space(estimatedBytes: snapshot.estimatedBytes, availableBytes: 0, capacityBytes: 0)
                throw Stop.outcome(.noSpace, needed: space.neededBytes, floor: space.floorBytes)
            }
            let space = AutoBackupRules.space(estimatedBytes: snapshot.estimatedBytes, availableBytes: capacity.available,
                                              capacityBytes: capacity.total)
            guard space.fits else { throw Stop.outcome(.noSpace, needed: space.neededBytes, floor: space.floorBytes) }

            try checkCanContinue()
            let runId = UUID().uuidString
            runIds.insert(runId)
            let finalName = Runner.freeName(in: folder, base: AutoBackupNames.folderName(createdAt: createdAt, timeZone: env.timeZone,
                                                                                         installId: installId))
            let temp = folder.appendingPathComponent(AutoBackupNames.tempName(runId: runId), isDirectory: true)
            // B7: the previous good backup, pinned for 60 days when this one is much smaller.
            let shrinkPin = shrinkPin(folder: folder, current: snapshot.document, createdAt: createdAt)
            let written = try write(snapshot: snapshot, temp: temp, installId: installId, runId: runId, sequence: sequence,
                                    finalName: finalName, createdAt: createdAt, shrinkPin: shrinkPin)
            // Saved while the receipts were copied → not one consistent state (B2).
            if env.saveCount() != savesBefore { throw Stop.retry }
            env.hooks.beforeVerify?(temp)
            try checkCanContinue()
            let check = { [self] in try self.checkCanContinue() }
            guard try Runner.verify(temp: temp, info: written.info, snapshot: snapshot, expectedMissing: written.expectedMissing,
                                    checkContinue: check)
            else { throw Stop.outcome(.verifyFailed) }
            if env.saveCount() != savesBefore { throw Stop.retry }
            try checkCanContinue()

            // Rename (never over anything), with the pending mark stored first (§11).
            status.pendingRun = .init(runId: runId, sequence: sequence, folderName: finalName, contentHash: snapshot.contentHash,
                                      at: createdAt)
            persist()
            let target = folder.appendingPathComponent(finalName, isDirectory: true)
            guard Runner.rename(temp, to: target) else { status.pendingRun = nil; throw Stop.interrupted("the rename failed") }
            if let afterRename = env.hooks.afterRename, !afterRename() { throw KilledAfterRename() }

            let size = written.info.files.reduce(0) { $0 + $1.size }
            status.lastGood = .init(at: createdAt, folderName: finalName, folderId: status.folder?.choiceId ?? "",
                                    sequence: sequence, runId: runId, contentHash: snapshot.contentHash, sizeBytes: size,
                                    transactions: written.info.counts.transactions, receipts: written.info.counts.receipts,
                                    unreadable: written.info.unreadable)
            status.pendingRun = nil
            status.lastSequence = max(status.lastSequence, sequence)
            let seconds = max(env.now().timeIntervalSince(start), 0.001)
            status.throughputBytesPerSecond = Double(size) * 2 / seconds
            status.upload = .init(state: uploadState(of: target, env: env), checkedAt: env.now(), folderName: finalName)
            if let shrinkPin {
                var retention = status.retention ?? .init()
                retention.shrinkPins[shrinkPin.folderName] = max(retention.shrinkPins[shrinkPin.folderName] ?? shrinkPin.until,
                                                                 shrinkPin.until)
                status.retention = retention
            }
            result.folderName = finalName
            result.transactions = written.info.counts.transactions
            result.receipts = written.info.counts.receipts
            result.outcome = .success
            // Step 10 (AB2): prune — only now that this run's backup is verified, renamed and recorded;
            // never in a before-restore / before-erase run (that one stays short, under the operation's gate).
            persist()
            if !reason.isBeforeChange { prune(folder: folder, installId: installId) }
        }

        // MARK: Shrink guard (B7) and retention (AB2, §5.4)

        /// A = the previous good backup in this chosen folder: its `backup.json` by a coordinated read.
        /// Unreadable or undecodable → pin (always). No previous good backup here → no pin.
        func shrinkPin(folder: URL, current: BackupDocument, createdAt: Date) -> AutoBackupInfo.ShrinkPin? {
            guard let good = status.lastGood, good.folderId == status.folder?.choiceId else { return nil }
            let url = folder.appendingPathComponent(good.folderName, isDirectory: true)
                .appendingPathComponent(AutoBackupNames.backupFileName)
            var data: Data?
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
            let previous = data.flatMap { try? BackupCodec.decode($0) }
            return AutoBackupShrinkGuard.pin(previousFolder: good.folderName, previous: previous, current: current, createdAt: createdAt)
        }

        /// §5.4 within this run: candidates = this install's current lineage's folders that pass the
        /// ownership check by content (never a rejected killed run) AND were created at or after the
        /// folder was picked (`chosenAt`, GR-19 B-1: a backup the user moved here to keep is never
        /// one); the plan from FinanceCore; each deletion through `deleteOwnFolder` (ownership and
        /// date re-checked inside `.forDeleting`). The day's count is stored BEFORE each delete, so a
        /// crash never lets a day exceed 5. A status without `chosenAt` (from an older build) gets it
        /// now and this run prunes nothing.
        mutating func prune(folder: URL, installId: String) {
            let now = env.now()
            guard let chosenAt = status.folder?.chosenAt else {
                if status.folder != nil {
                    status.folder?.chosenAt = now
                    persist()
                }
                return
            }
            let scan = Scan(folder: folder, installId: installId)
            let rejected = Set(status.rejectedRunIds)
            var backups: [AutoBackupRetention.Backup] = []
            for own in scan.own where !rejected.contains(own.info.runId) {
                guard let info = AutoBackupService.ownBackupInfo(folder.appendingPathComponent(own.name, isDirectory: true),
                                                                 destination: folder, installId: installId),
                      info.createdAt >= chosenAt else { continue }
                backups.append(.init(info))
            }
            let today = AutoBackupNames.dayKey(now, timeZone: env.timeZone)
            var retention = status.retention ?? .init()
            if retention.day != today {
                retention.day = today
                retention.deletedToday = 0
            }
            // GR-19 N-5: expired pins stay stored (a clock jumped forward must not lose one for good);
            // only the plan filters by `now`. A stored pin goes only once its folder is gone from here.
            retention.shrinkPins = retention.shrinkPins.filter { name, _ in
                FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
            }
            let pins = AutoBackupRetention.activePins([], extraPins: retention.shrinkPins, now: now)
            let plan = AutoBackupRetention.plan(backups: backups, extraPins: pins, lastGood: status.lastGood?.folderName,
                                                thisRunVerified: true, now: now, calendar: env.retentionCalendar,
                                                deletedToday: retention.deletedToday)
            retention.suspended = plan.suspended
            status.retention = retention
            persist()
            for name in plan.deletions {
                guard (try? checkCanContinue()) != nil, retention.deletedToday < AutoBackupRetention.maxDeletionsPerDay else { break }
                retention.deletedToday += 1
                status.retention = retention
                persist()
                AutoBackupService.deleteOwnFolder(folder.appendingPathComponent(name, isDirectory: true), destination: folder,
                                                  installId: installId, createdNotBefore: chosenAt,
                                                  beforeCoordination: env.hooks.beforeDelete)
            }
        }

        /// A test's "killed after the rename": the status is not recorded.
        struct KilledAfterRename: Error {}

        static func freeName(in folder: URL, base: String) -> String {
            for n in 1...99 {
                let name = AutoBackupNames.withSuffix(base, n)
                if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { return name }
            }
            return AutoBackupNames.withSuffix(base, 100)
        }

        /// The coordinated move; fails (false) when anything is at `target` — never replaces.
        static func rename(_ temp: URL, to target: URL) -> Bool {
            var moved = false
            var error: NSError?
            NSFileCoordinator().coordinate(writingItemAt: temp, options: .forMoving, writingItemAt: target, options: [],
                                           error: &error) { from, to in
                moved = (try? FileManager.default.moveItem(at: from, to: to)) != nil
            }
            return moved && error == nil
        }

        // MARK: Snapshot (B2, N1, N9)

        func takeSnapshot(createdAt: Date) throws -> Snapshot {
            try AutoBackupService.snapshot(container: container, env: env, createdAt: createdAt)
        }
    }

    /// One consistent read of the store (B2, N1): a background context, autosave off, never saved.
    static func snapshot(container: ModelContainer, env: Environment, createdAt: Date) throws -> Snapshot {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let document = try BackupService.makeDocument(context: context, now: createdAt)
            let json = try BackupCodec.encode(document)
            var fixed = document
            fixed.exportedAt = Date(timeIntervalSince1970: 0)
            let fixedJSON = try BackupCodec.encode(fixed)

            let receiptsDir = env.receiptsDirectory()
            var receipts: [(String, Int64)] = []
            var missing: [String] = []
            for name in BackupService.referencedReceiptFileNames(document) {
                let url = receiptsDir.appendingPathComponent(ReceiptStore.safeName(name))
                guard BackupService.isSafeFileName(name),
                      let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                      attributes[.type] as? FileAttributeType == .typeRegular,
                      let size = (attributes[.size] as? NSNumber)?.int64Value
                else { missing.append(name); continue }
                receipts.append((name, size))
            }
            var hashInput = fixedJSON
            for (name, size) in receipts.sorted(by: { $0.0 < $1.0 }) { hashInput.append(Data("\n\(name):\(size)".utf8)) }

            let calendar = env.calendar
            let day = AutoBackupNames.dayKey(createdAt, timeZone: env.timeZone)
            let csvs: [(String, Data)] = [
                (AutoBackupNames.csvName("transactions", day: day), Data(BackupService.transactionsCSV(document, calendar: calendar).utf8)),
                (AutoBackupNames.csvName("values", day: day),
                 Data(try ValuesImportService.valuesExport(context: context, calendar: calendar).csv.utf8)),
                // The Import / Export "Export balances" file (BalancesCSV; every non-sample balance update).
                (AutoBackupNames.csvName("balances", day: day),
                 Data(try ValuesImportService.balancesExport(context: context, calendar: calendar).csv.utf8)),
                (AutoBackupNames.csvName("holdings", day: day),
                 Data(try ValuesImportService.holdingsCSV(context: context, calendar: calendar).utf8)),
                // XLSX1: the Import / Export "Export everything (Excel workbook)" file of the same document;
                // listed, hashed and verified like the CSVs. Restore never reads it (backup.json is the source).
                (AutoBackupNames.workbookName(day: day),
                 try WorkbookExport.data(document: document, context: context, calendar: calendar, now: createdAt)),
            ]

            // Store counts minus the scope's exclusions, counted here apart from `makeDocument` (N9).
            let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
            let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
            let transactions = try context.fetch(FetchDescriptor<TransactionRecord>())
            let rules = try context.fetch(FetchDescriptor<RecurringRuleRecord>())
            let budgets = try context.fetch(FetchDescriptor<BudgetRecord>())
            let valuations = try context.fetch(FetchDescriptor<ValuationRecord>())
            let holdings = try context.fetch(FetchDescriptor<HoldingRecord>())
            let sampleRules = Set(rules.filter(\.isSample).map(\.id))
            let userTransactions = transactions.filter { !$0.isSample && !($0.recurringRuleId.map(sampleRules.contains) ?? false) }
            let userRules = rules.filter { !$0.isSample }
            var used = Set<UUID>()
            for t in userTransactions { used.insert(t.accountId); if let to = t.toAccountId { used.insert(to) } }
            for r in userRules { used.insert(r.accountId); if let to = r.toAccountId { used.insert(to) } }
            for v in valuations where !v.isSample { used.insert(v.accountId) }
            for h in holdings where !h.isSample { used.insert(h.accountId) }
            let danglings = AutoBackupRules.danglingReferences(in: document).mapValues(\.count)
            let expected = AutoBackupInfo.Counts(
                accounts: accounts.filter { !$0.isSample || used.contains($0.id) }.count,
                categories: categories.count,
                transactions: userTransactions.count,
                // A rule whose stored frequency can't be read can't be represented (as in every backup).
                recurringRules: userRules.filter { $0.toDomain() != nil }.count,
                budgets: budgets.filter { !$0.isSample }.count,
                valuations: valuations.filter { !$0.isSample }.count,
                holdings: holdings.filter { !$0.isSample }.count,
                receipts: receipts.count, missingReceipts: missing.count, danglingReferences: danglings)
            let storeIds = AutoBackupRules.StoreIds(accounts: Set(accounts.map(\.id)), categories: Set(categories.map(\.id)),
                                                    rules: Set(rules.map(\.id)), valuations: Set(valuations.map(\.id)))
            let latest = (document.transactions.map(\.updatedAt) + document.valuations.map(\.updatedAt)
                          + document.accounts.map(\.createdAt)).max()
            let estimated = Int64(json.count) + csvs.reduce(0) { $0 + Int64($1.1.count) } + receipts.reduce(0) { $0 + $1.1 } + 64 * 1024
            return Snapshot(document: document, json: json, contentHash: BackupService.sha256(of: hashInput), csvs: csvs,
                            receipts: receipts, alreadyMissing: missing, storeIds: storeIds, expected: expected,
                            latestChange: latest, estimatedBytes: estimated)
    }
}

extension AutoBackupService.Runner {
        // MARK: Write (D-4)

        struct Written {
            var info: AutoBackupInfo
            var expectedMissing: Set<String>
        }

        mutating func write(snapshot: AutoBackupService.Snapshot, temp: URL, installId: String, runId: String, sequence: Int,
                            finalName: String, createdAt: Date, shrinkPin: AutoBackupInfo.ShrinkPin? = nil) throws -> Written {
            var outcome: Result<Written, Error> = .failure(AutoBackupService.Stop.outcome(.interrupted))
            var coordinationError: NSError?
            var this = self
            NSFileCoordinator().coordinate(writingItemAt: temp, options: [], error: &coordinationError) { url in
                outcome = Result { try this.writeContents(snapshot: snapshot, temp: url, installId: installId, runId: runId,
                                                          sequence: sequence, finalName: finalName, createdAt: createdAt,
                                                          shrinkPin: shrinkPin) }
            }
            self.status = this.status
            if let coordinationError { throw AutoBackupService.Stop.interrupted("coordination: \(coordinationError)") }
            return try outcome.get()
        }

        mutating func writeContents(snapshot: AutoBackupService.Snapshot, temp: URL, installId: String, runId: String, sequence: Int,
                                    finalName: String, createdAt: Date, shrinkPin: AutoBackupInfo.ShrinkPin? = nil) throws -> Written {
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: temp, withIntermediateDirectories: false)
            var files: [AutoBackupInfo.File] = []
            func writeSmall(_ path: String, _ data: Data) throws {
                env.hooks.beforeFile?(path)
                try checkCanContinue()
                let bytes = env.hooks.writeTransform?(path, data) ?? data
                try BackupService.writeNew(bytes, to: temp.appendingPathComponent(path))
                files.append(.init(path: path, size: Int64(data.count), sha256: BackupService.sha256(of: data)))
            }
            // B1: the claim is the first file.
            try writeSmall(AutoBackupNames.claimFileName,
                           try AutoBackupClaim(installId: installId, runId: runId, createdAt: createdAt).encoded())
            try writeSmall(AutoBackupNames.backupFileName, snapshot.json)

            // Receipts, one file at a time, streamed from ReceiptStore's folder (B3, B4).
            let receiptsDir = temp.appendingPathComponent(AutoBackupNames.receiptsFolderName, isDirectory: true)
            try fileManager.createDirectory(at: receiptsDir, withIntermediateDirectories: false)
            let source = env.receiptsDirectory()
            var unreadable: [String] = []
            var failedNow: Set<String> = []
            for (index, receipt) in snapshot.receipts.enumerated() {
                let path = "\(AutoBackupNames.receiptsFolderName)/\(receipt.name)"
                env.hooks.beforeFile?(path)
                try checkCanContinue()
                let from = source.appendingPathComponent(ReceiptStore.safeName(receipt.name))
                let secondRun = (status.unreadableRuns[receipt.name] ?? 0) >= 1
                do {
                    if let injected = env.hooks.receiptReadError?(receipt.name) { throw injected }
                    if let injected = env.hooks.receiptWriteError?(receipt.name) { throw BackupService.WriteFailure(underlying: injected) }
                    // Failed last time: read it through first, so a damaged file leaves no partial copy.
                    if secondRun { _ = try BackupService.sha256(of: from) }
                    let copied = try BackupService.copyStreaming(
                        from: from, to: receiptsDir.appendingPathComponent(receipt.name),
                        transform: env.hooks.writeTransform.map { transform in { transform(path, $0) } })
                    files.append(.init(path: path, size: copied.size, sha256: copied.sha256))
                } catch let failure as BackupService.WriteFailure {
                    // The destination, not the photo (S-N3).
                    throw AutoBackupService.Stop.interrupted("writing \(path) failed: \(failure.underlying)")
                } catch {
                    // Locked (or stopped) → this run is over; a read error while unlocked is damage (D-8).
                    try checkCanContinue()
                    if BackupService.isPermissionError(error) { throw AutoBackupService.Stop.interrupted("locked") }
                    failedNow.insert(receipt.name)
                    if secondRun, !fileManager.fileExists(atPath: receiptsDir.appendingPathComponent(receipt.name).path) {
                        unreadable.append(receipt.name)
                    }
                }
                progress(index + 1, snapshot.receipts.count)
            }
            // Same file unreadable on 2 consecutive runs → written anyway, listed; a first failure → retry next time.
            status.unreadableRuns = Dictionary(uniqueKeysWithValues: failedNow.map { ($0, (status.unreadableRuns[$0] ?? 0) + 1) })
            persist()
            if failedNow.count > unreadable.count {
                throw AutoBackupService.Stop.interrupted("unreadable receipt photos (first time): \(failedNow.sorted())")
            }

            for csv in snapshot.csvs { try writeSmall(csv.name, csv.data) }

            var counts = snapshot.expected
            counts.receipts = snapshot.receipts.count - unreadable.count
            let info = AutoBackupInfo(installId: installId, runId: runId, sequence: sequence, folderName: finalName,
                                      createdAt: createdAt, reason: reason, shrinkPin: shrinkPin, appVersion: env.appVersion,
                                      backupSchemaVersion: snapshot.document.schemaVersion, counts: counts,
                                      unreadable: unreadable.sorted(), files: files)
            env.hooks.beforeFile?(AutoBackupNames.infoFileName)
            try checkCanContinue()
            // The manifest is the last file.
            try BackupService.writeNew(try info.encoded(), to: temp.appendingPathComponent(AutoBackupNames.infoFileName))
            return Written(info: info, expectedMissing: Set(snapshot.alreadyMissing).union(unreadable))
        }

        // MARK: Verify (D-7, B3)

        /// From the temp folder, streaming: exactly the listed files; every non-receipt file's hash;
        /// `backup.json` decodes and re-encodes to the snapshot's bytes; its counts are the store's
        /// minus the scope (N9); every reference resolves or was already dangling (B2); and the
        /// streaming Restore read of the folder succeeds — it checks every receipt's size and hash
        /// against the manifest — with the expected missing photos.
        /// `checkContinue` runs between files: a run stopped meanwhile (expired, locked, a data
        /// operation) is `interrupted`, never "didn't check out" (S-N2).
        static func verify(temp: URL, info: AutoBackupInfo, snapshot: AutoBackupService.Snapshot, expectedMissing: Set<String>,
                           checkContinue: @escaping () throws -> Void) throws -> Bool {
            var outcome: Result<Bool, Error> = .success(false)
            var error: NSError?
            NSFileCoordinator().coordinate(readingItemAt: temp, options: [], error: &error) { url in
                outcome = Result { try verifyContents(url, info: info, snapshot: snapshot, expectedMissing: expectedMissing,
                                                      checkContinue: checkContinue) }
            }
            return try outcome.get() && error == nil
        }

        static func verifyContents(_ temp: URL, info: AutoBackupInfo, snapshot: AutoBackupService.Snapshot, expectedMissing: Set<String>,
                                   checkContinue: (() throws -> Void)? = nil) throws -> Bool {
            let fileManager = FileManager.default
            do {
                // Exactly the listed files (+ the manifest), every one a regular file.
                var actual: Set<String> = []
                for name in try fileManager.contentsOfDirectory(atPath: temp.path) {
                    let type = try fileManager.attributesOfItem(atPath: temp.appendingPathComponent(name).path)[.type] as? FileAttributeType
                    if name == AutoBackupNames.receiptsFolderName, type == .typeDirectory {
                        let dir = temp.appendingPathComponent(name)
                        for receipt in try fileManager.contentsOfDirectory(atPath: dir.path) {
                            guard try fileManager.attributesOfItem(atPath: dir.appendingPathComponent(receipt).path)[.type]
                                as? FileAttributeType == .typeRegular else { return false }
                            actual.insert("\(name)/\(receipt)")
                        }
                    } else {
                        guard type == .typeRegular else { return false }
                        actual.insert(name)
                    }
                }
                guard actual == Set(info.files.map(\.path)).union([AutoBackupNames.infoFileName]) else { return false }
                for file in info.files where !file.path.hasPrefix(AutoBackupNames.receiptsFolderName + "/") {
                    try checkContinue?()
                    let (sha, size) = try BackupService.sha256(of: temp.appendingPathComponent(file.path))
                    guard sha == file.sha256, size == file.size else { return false }
                }
                // backup.json: decodes, and is exactly the snapshot (re-encoding gives its bytes).
                let decoded = try BackupCodec.decode(Data(contentsOf: temp.appendingPathComponent(AutoBackupNames.backupFileName)))
                guard try BackupCodec.encode(decoded) == snapshot.json else { return false }
                let counts = AutoBackupInfo.Counts(
                    accounts: decoded.accounts.count, categories: decoded.categories.count, transactions: decoded.transactions.count,
                    recurringRules: decoded.recurringRules.count, budgets: decoded.budgets.count, valuations: decoded.valuations.count,
                    holdings: decoded.holdings.count, receipts: info.counts.receipts, missingReceipts: info.counts.missingReceipts,
                    danglingReferences: AutoBackupRules.danglingReferences(in: decoded).mapValues(\.count))
                guard counts == info.counts, counts.receipts + info.unreadable.count == snapshot.expected.receipts else { return false }
                var expected = snapshot.expected
                expected.receipts = info.counts.receipts
                guard counts == expected else { return false }
                guard AutoBackupRules.brokenReferences(in: decoded, store: snapshot.storeIds).isEmpty else { return false }
                // The same streaming read Restore uses.
                let package = try BackupService.readBackupContents(folder: temp, checkContinue: checkContinue)
                return Set(package.missingReceipts) == expectedMissing && package.receiptCount == info.counts.receipts
            } catch let stop as AutoBackupService.Stop {
                throw stop
            } catch {
                return false
            }
        }
    }

// MARK: - Device lock (D-8)

/// Whether files with complete protection (receipts) can be read now. Updated on the main thread
/// from UIKit's notifications; read from the backup's background thread.
enum ProtectedData {
    private static let lock = NSLock()
    private static var available = true
    private static var observers: [NSObjectProtocol] = []

    static var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return available
    }

    private static func set(_ value: Bool) {
        lock.lock()
        available = value
        lock.unlock()
    }

    /// Reads UIKit's value again (main thread). At launch, before the app is active, UIKit can report
    /// unavailable without a later "did become available" notification: runs refresh first.
    @MainActor
    static func refresh() {
        set(UIApplication.shared.isProtectedDataAvailable)
    }

    @MainActor
    static func startMonitoring() {
        guard observers.isEmpty else { return }
        refresh()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                            object: nil, queue: .main) { _ in set(false) })
        observers.append(center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                            object: nil, queue: .main) { _ in set(true) })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                            object: nil, queue: .main) { _ in MainActor.assumeIsolated { refresh() } })
    }
}
