import Foundation
import FinanceCore

/// "Show backups" (AUTO_BACKUP.md §5.6, AB-25, AB-26, B11): what is in the chosen folder, newest
/// first, from metadata only. READS ONLY — it never writes, moves or deletes anything, never adds a
/// Keychain item and never writes the status (verify.sh: no file-changing call in this file).
/// Each direct child that is a real folder (links are never followed) and looks like a backup is
/// listed with its kind (`AutoBackupFolderFacts.kind`), time, counts, size and upload state.
enum AutoBackupListing {
    /// The list for the chosen folder; nil = no folder chosen or it can't be reached.
    static func list(env: AutoBackupService.Environment) -> [AutoBackupListEntry]? {
        guard case let .readable(status)? = env.settings.status,
              let folder = AutoBackupService.resolveFolder(env: env, status: status) else { return nil }
        defer { folder.stop() }
        return entries(in: folder.url, status: status, installId: (try? env.installIds.current()) ?? nil, env: env)
    }

    static func entries(in destination: URL, status: AutoBackupStatus, installId: String?,
                        env: AutoBackupService.Environment) -> [AutoBackupListEntry] {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: destination.path) else { return [] }
        let now = env.now()
        var facts: [(AutoBackupFolderFacts, URL)] = []
        var pins = status.retention?.shrinkPins ?? [:]
        for name in names.sorted() {
            let url = destination.appendingPathComponent(name, isDirectory: true)
            // A real folder only: a link (to a backup or anywhere) is not listed, never followed.
            guard AutoBackupService.isRealDirectory(url) else { continue }
            let hasJSON = fileManager.fileExists(atPath: url.appendingPathComponent(AutoBackupNames.backupFileName).path)
            let hasClaim = fileManager.fileExists(atPath: url.appendingPathComponent(AutoBackupNames.claimFileName).path)
            let hasInfo = fileManager.fileExists(atPath: url.appendingPathComponent(AutoBackupNames.infoFileName).path)
            guard hasJSON || hasClaim || hasInfo || AutoBackupNames.isFinalName(name) || name.hasPrefix(AutoBackupNames.tempPrefix)
            else { continue }
            let manifest: AutoBackupFolderFacts.Manifest
            switch AutoBackupService.readInfo(url) {
            case let .readable(info)?:
                manifest = .readable(info)
                if let pin = info.shrinkPin, info.installId == installId {
                    pins[pin.folderName] = max(pins[pin.folderName] ?? pin.until, pin.until)
                }
            case .newerVersion?: manifest = .newerVersion
            case .unreadable?: manifest = .unreadable
            case nil: manifest = hasInfo ? .unreadable : .none
            }
            let complete = (try? BackupService.checkComplete(url)) != nil
            let owned = installId.map { AutoBackupService.isOwnBackupFolder(url, destination: destination, installId: $0) } ?? false
            facts.append((AutoBackupFolderFacts(name: name, hasBackupJSON: hasJSON, hasClaim: hasClaim, manifest: manifest,
                                                complete: complete, ownedByThisInstall: owned), url))
        }
        var entries: [AutoBackupListEntry] = []
        for (fact, url) in facts {
            guard let kind = fact.kind(currentInstallId: installId, pins: pins, now: now) else { continue }
            var entry = AutoBackupListEntry(folderName: fact.name, kind: kind, createdAt: nil)
            if case let .readable(info) = fact.manifest {
                entry.createdAt = info.createdAt
                entry.sequence = info.sequence
                entry.transactions = info.counts.transactions
                entry.receipts = info.counts.receipts
                entry.sizeBytes = info.files.reduce(0) { $0 + $1.size }
                if kind != .incomplete { entry.upload = AutoBackupService.uploadState(of: url, env: env) }
            } else {
                let attributes = try? fileManager.attributesOfItem(atPath: url.path)
                entry.createdAt = (attributes?[.creationDate] as? Date) ?? (attributes?[.modificationDate] as? Date)
            }
            entries.append(entry)
        }
        return AutoBackupListEntry.sorted(entries)
    }

    /// The folder of one listed backup for the Restore preview, with the chosen folder's access held
    /// until `stop` (the preview stages photos from it later). Only a direct child by name.
    static func folder(named name: String, env: AutoBackupService.Environment) -> (url: URL, stop: () -> Void)? {
        guard AutoBackupNames.isSafeReceiptName(name), case let .readable(status)? = env.settings.status,
              let folder = AutoBackupService.resolveFolder(env: env, status: status) else { return nil }
        return (folder.url.appendingPathComponent(name, isDirectory: true), folder.stop)
    }
}
