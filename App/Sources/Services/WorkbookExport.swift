import Foundation
import SwiftData
import FinanceCore

/// XLSX1 "One Excel workbook": Import / Export → "Export everything (Excel workbook)" and the
/// automatic backup folder's `finance-yyyy-MM-dd.xlsx`. Reads only (never saves, never inserts): the
/// backup's document (sample data left out, AB-8) as `FinanceCore.FinanceWorkbook`'s seven sheets.
/// Never a restore source — Restore reads `backup.json` only.
enum WorkbookExport {
    /// The workbook of `document` (built by `BackupService.makeDocument` from `context`). Holdings are
    /// dated by every stored value, exactly as the holdings CSV does, so the Holdings sheet is that CSV.
    static func data(document: BackupDocument, context: ModelContext, calendar: Calendar, now: Date) throws -> Data {
        let valuations = try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain()
        return FinanceWorkbook.data(document: document, holdingValuations: valuations, calendar: calendar, asOf: now)
    }

    /// The Import / Export file: the backup's document now, then its workbook.
    static func make(context: ModelContext, calendar: Calendar, now: Date = Date()) throws -> Data {
        try data(document: try BackupService.makeDocument(context: context, now: now), context: context,
                 calendar: calendar, now: now)
    }

    /// `finance-yyyy-MM-dd.xlsx` (the local day, like the CSVs' names).
    static func fileName(_ date: Date = Date()) -> String { FinanceWorkbook.fileName(day: BackupService.dayStamp(date)) }
}
