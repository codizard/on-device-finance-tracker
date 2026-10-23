import Foundation

/// IMP-3 / IMP-GR-8: files iOS hands to the app ("Open in…", the share sheet, AirDrop, Mail) arrive
/// either in place (a file in Files, read through its security scope and never copied, never
/// deleted) or as a COPY in the app's `Documents/Inbox/`, which the app must delete itself. This is
/// the ONLY code that deletes those copies (G5 allow-list in `scripts/verify.sh`), and it deletes
/// only **regular files that are direct children** of the standardised `Documents/Inbox` folder:
/// no recursion, a symlink is never followed (nor deleted), a folder is never touched, a `..` path
/// never leaves the folder, and nothing outside it — receipts, backups, a file in `Documents/` —
/// is ever deleted.
///
/// - `deleteCopy`: right after a file has been read (also when reading failed; a Cancel later reads
///   nothing again).
/// - `cleanLeftovers`: once at launch, BEFORE any import flow starts, for copies a killed run left
///   behind; never one that is waiting to be imported (`keeping`), never one iOS put there for this
///   launch (younger than `olderThan`).
enum ImportInbox {
    /// Tests point this at a temp folder (never the app's own Documents).
    static var documentsOverride: URL?

    /// `Documents/Inbox` of this app (or of `documents` / `documentsOverride`).
    static func folder(documents: URL? = nil) -> URL? {
        let base = documents ?? documentsOverride ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        return base?.appendingPathComponent("Inbox", isDirectory: true)
    }

    /// True only for a regular file (not a symlink, not a folder) whose parent IS the Inbox folder.
    /// Paths are standardised (`..` resolved); the parent folders are compared after resolving the
    /// system's own `/private` prefix, the file itself is never resolved.
    static func isCopy(_ url: URL, inbox: URL) -> Bool {
        guard url.isFileURL, inbox.isFileURL else { return false }
        let file = url.standardizedFileURL
        let parent = file.deletingLastPathComponent()
        guard canonicalFolder(parent) == canonicalFolder(inbox.standardizedFileURL) else { return false }
        // The Inbox itself must be a real folder (not a link to somewhere else).
        guard let inboxType = try? FileManager.default.attributesOfItem(atPath: inbox.standardizedFileURL.path)[.type] as? FileAttributeType,
              inboxType == .typeDirectory else { return false }
        // `attributesOfItem` does not follow a symlink: a link reads as `.typeSymbolicLink`.
        guard let type = try? FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType else { return false }
        return type == .typeRegular
    }

    /// Deletes `url` if — and only if — it is a copy in the Inbox (`isCopy`). Returns whether it did.
    @discardableResult
    static func deleteCopy(_ url: URL, documents: URL? = nil) -> Bool {
        guard let inbox = folder(documents: documents), isCopy(url, inbox: inbox) else { return false }
        do {
            try FileManager.default.removeItem(at: url.standardizedFileURL)
            return true
        } catch {
            return false
        }
    }

    /// Launch cleanup: deletes the Inbox's direct regular-file children except those in `keeping`
    /// (files waiting to be imported) and those created OR modified at or after `olderThan` (a copy
    /// iOS made for the file this launch is opening, delivered a moment later — AirDrop and Mail
    /// copies may keep the original's old modification date, so the creation date counts too).
    /// Returns the names it deleted.
    @discardableResult
    static func cleanLeftovers(documents: URL? = nil, keeping: Set<URL> = [], olderThan: Date) -> [String] {
        guard let inbox = folder(documents: documents),
              let names = try? FileManager.default.contentsOfDirectory(atPath: inbox.standardizedFileURL.path) else { return [] }
        let kept = Set(keeping.map { $0.standardizedFileURL.lastPathComponent })
        var deleted: [String] = []
        for name in names.sorted() where !kept.contains(name) {
            let url = inbox.appendingPathComponent(name, isDirectory: false)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.standardizedFileURL.path),
                  let modified = attributes[.modificationDate] as? Date, modified < olderThan,
                  let created = attributes[.creationDate] as? Date, created < olderThan else { continue }
            if deleteCopy(url, documents: documents) { deleted.append(name) }
        }
        return deleted
    }

    /// The folder with the system's `/private` alias removed (iOS hands out `/private/var/…` URLs for
    /// `/var/…` folders), so equal folders compare equal. The last component is never resolved.
    private static func canonicalFolder(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        for prefix in ["/private/var/", "/private/tmp/"] where path.hasPrefix(prefix) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }
}
