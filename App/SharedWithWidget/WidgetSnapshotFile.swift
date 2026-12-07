import Foundation
import FinanceCore

/// WIDGET1: where the widget snapshot lives — ONE file in the App Group container shared by the app
/// (the only writer, `WidgetSnapshotService`) and the widget extension (reads only). Compiled into both
/// targets. The group id and the file name are pinned (GR-9, `PinnedLocationsTests`): renaming either
/// leaves the widget reading an empty place. The SwiftData store never lives here.
enum WidgetSnapshotFile {
    static let appGroupId = "group.com.codizard.financetracker"
    static let fileName = "widget-snapshot.json"

    /// The App Group container; nil when the entitlement is missing (then nothing is written or read).
    static var directoryURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId)
    }

    static func url(in directory: URL) -> URL {
        directory.appendingPathComponent(fileName, isDirectory: false)
    }

    /// The last snapshot the app wrote; nil when there is none yet, it is damaged or from a newer build.
    static func read(from directory: URL? = WidgetSnapshotFile.directoryURL) -> WidgetSnapshot? {
        guard let directory, let data = try? Data(contentsOf: url(in: directory)) else { return nil }
        return WidgetSnapshot.decode(data)
    }
}
