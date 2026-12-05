import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// XLSX1 "One Excel workbook" in the app: building the Import / Export workbook writes nothing (every
/// record field, every store file, the app's UserDefaults domain unchanged), it has the backup's scope
/// (sample data left out, AB-8), and the screen exports through exactly this path.
@MainActor
final class WorkbookExportTests: XCTestCase {
    private var folder: URL?
    private var container: ModelContainer?
    private let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }()

    override func tearDown() {
        container = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    /// An on-disk store with the sample set and the user's own records: an expense with a formula-like
    /// merchant, a balance update and a budget.
    private func makeStore() throws -> ModelContext {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("workbook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context, now: Date())
        let mine = AccountRecord(name: "My Checking", typeRaw: AccountType.checking.rawValue, openingBalance: 100)
        context.insert(mine)
        context.insert(TransactionRecord(date: calendar.startOfDay(for: Date()).addingTimeInterval(3600), amount: 42,
                                         typeRaw: TransactionType.expense.rawValue, merchant: "=cmd|' /C calc'!A0",
                                         accountId: mine.id, notes: "Grüße\r\nline 2"))
        context.insert(ValuationRecord(Valuation(accountId: mine.id, date: calendar.startOfDay(for: Date()).addingTimeInterval(-86_400),
                                                 value: Decimal(string: "58.1")!, sourceRaw: Valuation.balanceSource)))
        try context.save()
        return context
    }

    private func files() throws -> [String: Data] {
        guard let folder else { return [:] }
        var out: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            out[name] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return out
    }

    private func sheets(_ data: Data) throws -> [String: [[String]]] {
        guard case let .success(sheets) = XLSXReader.sheets(data) else { XCTFail("our own reader reads it"); return [:] }
        var out: [String: [[String]]] = [:]
        for s in sheets {
            let width = s.rows.first?.fields.count ?? 0
            out[s.name] = s.rows.map { $0.fields + Array(repeating: "", count: max(0, width - $0.fields.count)) }
        }
        return out
    }

    func testWorkbookExportWritesNothing() throws {
        let context = try makeStore()
        let domain = Bundle.main.bundleIdentifier ?? ""
        let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
        let recordsBefore = try StoreSnapshot.take(context)
        let filesBefore = try files()

        let data = try WorkbookExport.make(context: context, calendar: calendar)
        let payload = ExportPayload.workbook(WorkbookFileDocument(data: data))
        XCTAssertEqual(payload.contentType.identifier, "org.openxmlformats.spreadsheetml.sheet")

        XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed")
        XCTAssertFalse(context.hasChanges, "nothing pending either")
        XCTAssertEqual(try files(), filesBefore, "every store file byte-identical")
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                       "no UserDefaults key written")

        // The backup's scope: only the user's transaction and balance update, not the sample set's.
        let read = try sheets(data)
        // Every sheet is in the file; the reader lists those with a row (no values, holdings or budgets here).
        guard case let .success(zip) = ZipArchive.open(data) else { return XCTFail("a zip") }
        XCTAssertEqual(zip.entries.keys.filter { $0.hasPrefix("xl/worksheets/") }.count, FinanceWorkbook.sheetNames.count)
        XCTAssertEqual(Set(read.keys), ["Transactions", "Accounts", "Balances", "Categories"])
        let document = try BackupService.makeDocument(context: context)
        XCTAssertEqual(read["Transactions"], CSVCodec.decode(BackupService.transactionsCSV(document, calendar: calendar)))
        XCTAssertEqual(read["Transactions"]?.count, 2, "header + the user's one transaction")
        XCTAssertEqual(read["Transactions"]?[1][3], "=cmd|' /C calc'!A0", "formula-like text stays text")
        XCTAssertEqual(read["Transactions"]?[1][7], "Grüße\r\nline 2")
        XCTAssertEqual(read["Balances"], CSVCodec.decode(try ValuesImportService.balancesExport(context: context, calendar: calendar).csv))
        XCTAssertEqual(read["Accounts"]?.filter { $0.first == "My Checking" }, [["My Checking", "checking", "", "", "me", "16.1", "FALSE"]])
        XCTAssertEqual(WorkbookExport.fileName(Date(timeIntervalSince1970: 1_794_000_000)),
                       "finance-\(BackupService.dayStamp(Date(timeIntervalSince1970: 1_794_000_000))).xlsx")
    }

    /// The Import / Export button goes through `WorkbookExport.make` (one export path, no second scope).
    func testScreenExportsThroughWorkbookExport() throws {
        let view = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Sources/Features/ImportExport/ImportExportView.swift").standardizedFileURL, encoding: .utf8)
        XCTAssertTrue(view.contains("WorkbookExport.make(context: context"))
        XCTAssertTrue(view.contains("\"Export everything (Excel workbook)\""))
        XCTAssertFalse(view.contains("FinanceWorkbook."), "no second workbook path in the view")
    }
}
