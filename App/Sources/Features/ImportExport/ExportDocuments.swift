import SwiftUI
import UniformTypeIdentifiers

/// CSV export payload for `fileExporter`.
struct CSVFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8)
        else { throw CocoaError(.fileReadCorruptFile) }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// Backup folder payload for `fileExporter`: a DIRECTORY `FileWrapper` holding `backup.json` and a
/// `receipts/` subdirectory. A fresh wrapper tree is built on every write call.
struct BackupFolderDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.folder] }

    var backupJSON: Data
    /// fileName -> contents.
    var receipts: [String: Data]

    init(backupJSON: Data, receipts: [String: Data]) {
        self.backupJSON = backupJSON
        self.receipts = receipts
    }

    init(configuration: ReadConfiguration) throws {
        let root = configuration.file
        guard root.isDirectory,
              let json = root.fileWrappers?["backup.json"]?.regularFileContents
        else { throw CocoaError(.fileReadCorruptFile) }
        backupJSON = json
        var receipts: [String: Data] = [:]
        for (name, wrapper) in root.fileWrappers?[BackupService.receiptsFolderName]?.fileWrappers ?? [:] {
            if let data = wrapper.regularFileContents { receipts[name] = data }
        }
        self.receipts = receipts
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let json = FileWrapper(regularFileWithContents: backupJSON)
        json.preferredFilename = "backup.json"

        var receiptWrappers: [String: FileWrapper] = [:]
        for (name, data) in receipts {
            let wrapper = FileWrapper(regularFileWithContents: data)
            wrapper.preferredFilename = name
            receiptWrappers[name] = wrapper
        }
        let receiptsFolder = FileWrapper(directoryWithFileWrappers: receiptWrappers)
        receiptsFolder.preferredFilename = BackupService.receiptsFolderName

        return FileWrapper(directoryWithFileWrappers: [
            "backup.json": json,
            BackupService.receiptsFolderName: receiptsFolder,
        ])
    }
}

/// The single document type handed to the screen's one `fileExporter` (several exporters on one view
/// hierarchy are unreliable in SwiftUI, so CSV and backup share one modifier).
enum ExportPayload: FileDocument {
    case csv(CSVFileDocument)
    case backup(BackupFolderDocument)

    static var readableContentTypes: [UTType] { [.commaSeparatedText, .folder] }

    var contentType: UTType {
        switch self {
        case .csv: return .commaSeparatedText
        case .backup: return .folder
        }
    }

    init(configuration: ReadConfiguration) throws {
        if configuration.file.isDirectory {
            self = .backup(try BackupFolderDocument(configuration: configuration))
        } else {
            self = .csv(try CSVFileDocument(configuration: configuration))
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        switch self {
        case let .csv(document): return try document.fileWrapper(configuration: configuration)
        case let .backup(document): return try document.fileWrapper(configuration: configuration)
        }
    }
}
