import Foundation
import SwiftData
import FinanceCore

/// DESKTOP1: the desktop page's data. Reads use a fresh `ModelContext` per request that is never
/// saved (autosave off, fetches only — `DesktopGuardrailTests.testReadEndpointsWriteNothing`). The
/// ONE write is `DesktopAddService.add`: one new transaction through `TransactionEditing.addNew`,
/// exactly like the phone's entry form. No edit, delete, export, backup, restore or receipts (v1).
/// DESKTOP1.1 adds read-only reports (`DesktopReports`, the phone's FinanceCore functions) on the
/// same fresh never-saved context; the device settings they need are read, never written.
/// Used on the main thread only (the server hands every request to the main queue).
final class DesktopDataProvider: DesktopDataSource {
    private let container: ModelContainer
    private let isLocked: () -> Bool
    private let gate: DataOperationGate
    private let now: () -> Date
    private let calendar: Calendar
    /// A fixed code (tests); nil = the phone's own currency: the Settings row's code, read with a
    /// plain fetch (never `fetchOrCreate`), else `Money.defaultCurrencyCode` — what every phone screen shows.
    private let currencyOverride: (() -> String)?
    /// The phone's device settings the reports read (Cash ahead floor, hidden subscriptions). Read only.
    private let defaults: UserDefaults
    /// DESKTOP2: hands ONE uploaded file to the phone's import preview. nil → uploads are refused.
    /// Set by the app; the preview and the import write live in the app's import flow (outside the
    /// Desktop folder), so this provider never imports or writes anything itself.
    private let importSink: ((DesktopUpload.Request) -> DesktopImportOutcome)?

    init(container: ModelContainer, isLocked: @escaping () -> Bool, gate: DataOperationGate = .shared,
         now: @escaping () -> Date = Date.init, calendar: Calendar = DashboardSnapshot.calendar,
         currencyCode: (() -> String)? = nil, defaults: UserDefaults = .standard,
         importSink: ((DesktopUpload.Request) -> DesktopImportOutcome)? = nil) {
        self.container = container
        self.defaults = defaults
        self.isLocked = isLocked
        self.gate = gate
        self.now = now
        self.calendar = calendar
        self.currencyOverride = currencyCode
        self.importSink = importSink
    }

    /// The app's display currency, as the phone reads it (`settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode`).
    /// Read only: a store without a settings row stays without one.
    static func appCurrencyCode(in context: ModelContext) -> String {
        var descriptor = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)])
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.currencyCode ?? Money.defaultCurrencyCode
    }

    private func currencyCode(in context: ModelContext) -> String {
        currencyOverride?() ?? Self.appCurrencyCode(in: context)
    }

    private func readContext() -> ModelContext {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private func input() throws -> DesktopViews.Input {
        let context = readContext()
        let code = currencyCode(in: context)
        return DesktopViews.Input(
            transactions: try context.fetch(FetchDescriptor<TransactionRecord>()).toDomain(),
            accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
            categories: try context.fetch(FetchDescriptor<CategoryRecord>()).toDomain(),
            budgets: try context.fetch(FetchDescriptor<BudgetRecord>()).map { $0.toDomain() },
            valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
            hasSampleData: SampleDataService.hasSampleData(context: context),
            now: now(), calendar: calendar, currencyCode: code,
            format: { Money.format($0, currencyCode: code) })
    }

    func dashboard() throws -> DesktopDashboard { DesktopViews.dashboard(try input()) }

    func transactions(query: [String: String]) throws -> DesktopTransactionList {
        let input = try input()
        return DesktopViews.transactions(input, filter: .from(query: query, now: input.now, calendar: calendar))
    }

    func accounts() throws -> DesktopAccountList { DesktopViews.accounts(try input()) }

    func budgets(query: [String: String]) throws -> DesktopBudgetList {
        let input = try input()
        let month = query["month"].flatMap { DesktopViews.parseMonth($0, calendar: calendar) } ?? input.now
        return DesktopViews.budgets(input, month: month)
    }

    func formOptions() throws -> DesktopFormOptions { DesktopViews.formOptions(try input()) }

    // MARK: DESKTOP1.1 reports (read only: the same fresh, never-saved context; UserDefaults read, never set)

    private func reportInput() throws -> DesktopReportInput {
        let base = try input()
        let context = readContext()
        // fetch, never fetchOrCreate: a store without a settings row stays without one.
        let partner = try context.fetch(FetchDescriptor<AppSettingsRecord>()).first?.partnerName
        return DesktopReportInput(
            base: base,
            rules: try context.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap { $0.toDomain() },
            holdings: try context.fetch(FetchDescriptor<HoldingRecord>()).toDomain(),
            hiddenSubscriptions: SubscriptionsHidden.decode(defaults.string(forKey: SubscriptionsHidden.key)),
            cashFloor: CashAheadFloor.decode(defaults.string(forKey: CashAheadFloor.key)),
            partnerName: Household.partnerNameIfSet(partner),
            frequencyLabel: { $0.uiLabel })
    }

    func reportIndex() throws -> DesktopReportIndex { DesktopReports.index(try reportInput()) }

    func report(_ kind: DesktopReports.Kind, query: [String: String]) throws -> DesktopReport? {
        DesktopReports.report(kind, input: try reportInput(), query: query)
    }

    func addTransaction(_ request: DesktopAddTransaction) -> DesktopAddOutcome {
        DesktopAddService.add(request, container: container, isLocked: isLocked(), gate: gate, now: now(), calendar: calendar,
                              currencyCode: currencyCode(in: readContext()))
    }

    /// DESKTOP2: hand the uploaded file to the phone's import preview. Refused with a definite result,
    /// decided now and never queued: App Lock → locked (423); a restore / import / erase holding the
    /// gate → busy (503); an import already open → alreadyOpen (409, decided by the sink). Writes
    /// nothing here — the sink drives the preview and only the user's confirm writes, through the one
    /// existing import write path.
    func importUpload(_ request: DesktopUpload.Request) -> DesktopImportOutcome {
        guard !isLocked() else { return .locked }
        guard !gate.isHeld else { return .busy }
        guard let importSink else { return .refused(message: "Can't open the file on this iPhone right now.") }
        return importSink(request)
    }
}

/// The browser's "Add transaction": the phone's entry form path for a new expense or income — the
/// same validation (`Validation`, `TransactionEditing.message`), the same "Already saved on …"
/// (`DuplicateFinder`, `DuplicateWarning`), the same insert (`TransactionEditing.addNew`). Refused
/// while App Lock is engaged or a data operation holds the gate. Writes that one record and nothing
/// else (no "recent choices", no settings row) in its own context, saved once.
enum DesktopAddService {
    static func add(_ request: DesktopAddTransaction, container: ModelContainer, isLocked: Bool, gate: DataOperationGate,
                    now: Date, calendar: Calendar, currencyCode: String) -> DesktopAddOutcome {
        guard !isLocked else { return .locked }
        guard !gate.isHeld else { return .busy }
        let context = ModelContext(container)
        context.autosaveEnabled = false

        // The day typed in the browser: now when it is today (like the phone's form), else noon.
        guard let day = calendar.date(from: DateComponents(year: request.date.year, month: request.date.month,
                                                           day: request.date.day, hour: 12)) else {
            return .invalid(message: "Enter a date.")
        }
        let date = calendar.isDate(day, inSameDayAs: now) ? now : day

        let accounts: [AccountRecord]
        let categories: [CategoryRecord]
        let history: [FinanceCore.Transaction]
        do {
            accounts = try context.fetch(FetchDescriptor<AccountRecord>())
            categories = try context.fetch(FetchDescriptor<CategoryRecord>())
            history = try context.fetch(FetchDescriptor<TransactionRecord>()).toDomain()
        } catch {
            return .failed(message: "Couldn't read your data. Try again.")
        }
        guard accounts.contains(where: { $0.id == request.accountId && !$0.isArchived }) else {
            return .invalid(message: "Choose an account.")
        }
        if let c = request.categoryId, !categories.contains(where: { $0.id == c && !$0.isArchived }) {
            return .invalid(message: "Choose a category.")
        }
        if let first = Validation.errors(amount: request.amount, type: request.type, categoryId: request.categoryId,
                                         accountId: request.accountId, toAccountId: nil).first {
            return .invalid(message: TransactionEditing.message(for: first))
        }
        if !request.confirmDuplicate,
           let duplicate = DuplicateFinder.matches(amount: request.amount, merchant: request.merchant, date: date,
                                                   type: request.type, in: history, calendar: calendar).first {
            return .duplicate(message: DuplicateWarning.sentence(duplicate, accounts: accounts, now: now))
        }

        let record = TransactionEditing.addNew(.init(amount: request.amount, type: request.type, categoryId: request.categoryId,
                                                     merchant: request.merchant, accountId: request.accountId, toAccountId: nil,
                                                     date: date, notes: request.notes, tags: [], receipt: nil),
                                               in: context, now: now)
        do {
            try context.save()
        } catch {
            context.rollback()
            return .failed(message: "Couldn't save. Try again.")
        }
        let amount = Money.format(request.amount, currencyCode: currencyCode)
        let what = request.type == .income ? "income" : "expense"
        let message = request.merchant.isEmpty ? "Saved \(amount) \(what)." : "Saved \(amount) \(what) at \(request.merchant)."
        return .saved(id: record.id, message: message)
    }
}
