import Foundation
import SwiftData

/// BULK1 Select → Delete: the single delete of the list, the detail and the review queue
/// (`modelContext.delete`, save, then `ReceiptStore.deleteUnreferenced` of the deleted rows' images,
/// GR-7) for many rows in ONE save. All or nothing: a failed save rolls the context back (every row
/// is back) and deletes no file. Can't be undone (like the single delete), so the confirmation says
/// so and no Undo is offered. Deletes only the given records; a receipt image another transaction
/// still uses is kept (`deleteUnreferenced`).
enum TransactionBulkDelete {
    /// Returns how many were deleted (the given rows still in the store).
    @discardableResult
    static func delete(_ records: [TransactionRecord], in context: ModelContext,
                       save: (ModelContext) throws -> Void = { try $0.save() }) throws -> Int {
        let live = records.filter { !$0.isGone }
        guard !live.isEmpty else { return 0 }
        let receiptFileNames = Set(live.compactMap(\.receiptFileName))
        for record in live { context.delete(record) }
        do {
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
        // Only once the delete is persisted, so a failed save never orphans a record (GR-7).
        ReceiptStore.deleteUnreferenced(receiptFileNames, in: context)
        return live.count
    }
}
