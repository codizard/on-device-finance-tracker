import AppIntents
import Foundation
import SwiftData
import FinanceCore

/// Siri / Shortcuts / Action Button quick add: "Log an expense in My Private Tally".
///
/// Runs fully on device without opening the app (`openAppWhenRun = false`). The intent lives in the
/// app target, so it runs in the app's process and writes through the SAME container the app's
/// scene uses (`PersistenceController.shared.mainContext`, on the main actor). If the app is already
/// running, its `@Query` views therefore show the new expense immediately. The new expense is
/// flagged `needsReview`, so the user confirms category/account later in the review queue.
struct LogExpenseIntent: AppIntent {
    static var title: LocalizedStringResource = "Log Expense"
    static var description = IntentDescription(
        "Quickly log an expense. It is saved on this device only and marked for review in My Private Tally."
    )
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "Amount",
        description: "How much you spent.",
        requestValueDialog: IntentDialog("How much did you spend?")
    )
    var amount: Double

    @Parameter(
        title: "Merchant",
        description: "Where you spent it (optional).",
        requestValueDialog: IntentDialog("Where did you spend it?")
    )
    var merchant: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$amount) at \(\.$merchant)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = QuickExpenseLogger.log(amount: amount, merchant: merchant) { try PersistenceController.shared }
        return .result(dialog: "\(message)")
    }
}

/// The intent's work, separated from App Intents types so it can be unit tested with an in-memory
/// container. Returns the user-facing dialog text for every outcome (never throws).
@MainActor
enum QuickExpenseLogger {
    /// Shown when the store was written by a newer build (GR-13): it was not opened, nothing was written.
    static let newerStoreMessage = "My Private Tally can't open its data: it was saved by a newer version of the app. "
        + "Install that version to log expenses. Nothing has been changed."

    /// The intent's whole path: open the store with `open` (the app passes `PersistenceController.shared`,
    /// which runs the GR-13 generation check), then log. A store that can't be opened writes nothing.
    static func log(amount: Double, merchant: String?, opening open: () throws -> ModelContainer) -> String {
        let container: ModelContainer
        do {
            container = try open()
        } catch StoreOpenError.writtenByNewerVersion {
            return newerStoreMessage
        } catch {
            return "My Private Tally couldn't open its data on this iPhone. Open the app and try again."
        }
        return log(amount: amount, merchant: merchant, in: container.mainContext)
    }

    static func log(amount rawAmount: Double, merchant rawMerchant: String?, in context: ModelContext) -> String {
        guard let amount = decimalAmount(from: rawAmount), amount > 0 else {
            return "Enter an amount greater than zero to log an expense."
        }

        let accounts = (try? context.fetch(FetchDescriptor<AccountRecord>(
            sortBy: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.createdAt)]
        ))) ?? []
        let activeAccounts = accounts.filter { !$0.isGone && !$0.isArchived }
        guard !activeAccounts.isEmpty else {
            return "Add an account in My Private Tally first, then try logging the expense again."
        }
        let activeAccountIds = Set(activeAccounts.map(\.id))

        let categories = (try? context.fetch(FetchDescriptor<CategoryRecord>())) ?? []
        let activeCategoryIds = Set(categories.filter { !$0.isArchived }.map(\.id))

        let settings = AppSettingsRecord.fetchOrCreate(in: context)
        let merchant = (rawMerchant ?? "")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        // Remembered choice for this merchant (category + account), if it is still active.
        var categoryId: UUID?
        var accountId: UUID?
        let now = Date()
        // "Already saved" (like the entry form): looked up BEFORE the insert, so it never finds itself.
        var duplicate: FinanceCore.Transaction?
        if !merchant.isEmpty {
            let history = ((try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []).toDomain()
            duplicate = DuplicateFinder.matches(amount: amount, merchant: merchant, date: now, type: .expense,
                                                in: history, calendar: .current).first
            if let choice = MerchantSuggester.lastChoice(for: merchant, transactions: history) {
                if let c = choice.categoryId, activeCategoryIds.contains(c) { categoryId = c }
                if let a = choice.accountId, activeAccountIds.contains(a) { accountId = a }
            }
        }
        // Else the entry form's default: last-used account if still active, else the first active one.
        if accountId == nil {
            if let last = settings.lastUsedAccountId, activeAccountIds.contains(last) {
                accountId = last
            } else {
                accountId = activeAccounts.first?.id
            }
        }
        guard let accountId else {
            return "Add an account in My Private Tally first, then try logging the expense again."
        }

        guard Validation.errors(amount: amount, type: .expense, categoryId: categoryId,
                                accountId: accountId, toAccountId: nil).isEmpty else {
            return "That expense couldn't be logged. Open My Private Tally to add it."
        }

        let record = TransactionRecord(
            date: now,
            amount: amount,
            typeRaw: TransactionType.expense.rawValue,
            categoryId: categoryId,
            merchant: merchant,
            accountId: accountId,
            needsReview: true,
            createdAt: now,
            updatedAt: now
        )
        context.insert(record)
        do {
            try context.save()
        } catch {
            // Remove only this expense: a full rollback would also discard any unsaved change the
            // app's screens have pending on the same (shared main) context.
            context.delete(record)
            return "My Private Tally couldn't save the expense. Open the app and try again."
        }

        let formatted = Money.format(amount, currencyCode: settings.currencyCode)
        if merchant.isEmpty {
            return "Logged \(formatted) -- review it in My Private Tally"
        }
        let logged = "Logged \(formatted) at \(merchant) -- review it in My Private Tally"
        guard let duplicate else { return logged }
        // It is saved either way (calm, like the form); the dialog says where the other one is.
        return logged + ". " + DuplicateWarning.sentence(duplicate, accounts: accounts, now: now)
            + " Delete one there if it's the same."
    }

    /// Double -> Decimal rounded to cents through a fixed-format string, so 24.82 stays 24.82
    /// (no binary floating-point drift like 24.8199999...). nil for NaN / infinity.
    static func decimalAmount(from value: Double) -> Decimal? {
        guard value.isFinite else { return nil }
        let text = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }
}
