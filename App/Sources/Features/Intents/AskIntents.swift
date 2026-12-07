import AppIntents
import Foundation
import SwiftData
import FinanceCore

// ASK1 "Ask My Private Tally": read-only questions for Siri, Shortcuts and Spotlight. Every intent runs
// on this iPhone without opening the app (`openAppWhenRun = false`) and needs an unlocked device
// (`.requiresAuthentication`). The answers are FinanceCore `AskAnswers` sentences built from the same
// functions the screens use. Nothing here writes: the store is read through a fresh context that is
// never saved (verify.sh fails on any writer in this file). App Lock on → "Open My Private Tally to see
// that." (no numbers); a restore / erase / import in progress → "Try again in a moment".

// MARK: - Intents

struct AskSpentThisMonthIntent: AppIntent {
    static var title: LocalizedStringResource = "How Much Have I Spent This Month"
    static var description = IntentDescription(
        "Says how much you've spent so far this month and how that compares with this time last month. Optionally for one category or one person. Answered on this device."
    )
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Category", description: "Only this category (and its subcategories).")
    var category: AskCategoryEntity?

    @Parameter(title: "Person", description: "Me, your partner or everyone (default: everyone).")
    var person: AskPersonEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Spent this month on \(\.$category) by \(\.$person)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let answer = Self.answer(category: category, person: person)
        return .result(value: answer, dialog: "\(answer)")
    }

    @MainActor
    static func answer(category: AskCategoryEntity?, person: AskPersonEntity?, gate: DataOperationGate = .shared,
                       now: Date = Date(), opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> String {
        AskService.answer(gate: gate, now: now, opening: open) { input in
            AskAnswers.spentSentence(input, categoryId: category?.id, person: person?.filter ?? .everyone)
        }
    }
}

struct AskBudgetLeftIntent: AppIntent {
    static var title: LocalizedStringResource = "How Much Is Left in My Budget"
    static var description = IntentDescription(
        "Says how much is left in a category's budget this month. Answered on this device."
    )
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Category", requestValueDialog: IntentDialog("Which budget?"))
    var category: AskCategoryEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Budget left for \(\.$category)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let answer = Self.answer(category: category)
        return .result(value: answer, dialog: "\(answer)")
    }

    @MainActor
    static func answer(category: AskCategoryEntity, gate: DataOperationGate = .shared, now: Date = Date(),
                       opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> String {
        AskService.answer(gate: gate, now: now, opening: open) { input in
            AskAnswers.budgetSentence(input, categoryId: category.id)
        }
    }
}

struct AskNetWorthIntent: AppIntent {
    static var title: LocalizedStringResource = "What's My Net Worth"
    static var description = IntentDescription("Says your net worth (every account). Answered on this device.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let answer = Self.answer()
        return .result(value: answer, dialog: "\(answer)")
    }

    @MainActor
    static func answer(gate: DataOperationGate = .shared, now: Date = Date(),
                       opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> String {
        AskService.answer(gate: gate, now: now, opening: open) { input in AskAnswers.netWorthSentence(input) }
    }
}

struct AskAccountBalanceIntent: AppIntent {
    static var title: LocalizedStringResource = "What's My Balance"
    static var description = IntentDescription("Says the balance of one account. Answered on this device.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Account", requestValueDialog: IntentDialog("Which account?"))
    var account: AskAccountEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Balance in \(\.$account)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let answer = Self.answer(account: account)
        return .result(value: answer, dialog: "\(answer)")
    }

    @MainActor
    static func answer(account: AskAccountEntity, gate: DataOperationGate = .shared, now: Date = Date(),
                       opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> String {
        AskService.answer(gate: gate, now: now, opening: open) { input in
            AskAnswers.balanceSentence(input, accountId: account.id)
        }
    }
}

struct AskBillsThisWeekIntent: AppIntent {
    static var title: LocalizedStringResource = "What Bills Are Due This Week"
    static var description = IntentDescription(
        "Says which bills are due now or in the next 7 days. Answered on this device."
    )
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let answer = Self.answer()
        return .result(value: answer, dialog: "\(answer)")
    }

    @MainActor
    static func answer(gate: DataOperationGate = .shared, now: Date = Date(),
                       opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> String {
        AskService.answer(gate: gate, now: now, opening: open) { input in AskAnswers.billsSentence(input) }
    }
}

struct AskToReviewIntent: AppIntent {
    static var title: LocalizedStringResource = "How Many Transactions Are to Review"
    static var description = IntentDescription("Says how many transactions are waiting in To review.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let answer = Self.answer()
        return .result(value: answer, dialog: "\(answer)")
    }

    @MainActor
    static func answer(gate: DataOperationGate = .shared, now: Date = Date(),
                       opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> String {
        AskService.answer(gate: gate, now: now, opening: open) { input in AskAnswers.reviewSentence(input) }
    }
}

// MARK: - Entities

/// A category to ask about: the user's non-archived categories. With App Lock on, no names are offered.
struct AskCategoryEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Category"
    static var defaultQuery = AskCategoryQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AskCategoryQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [AskCategoryEntity] {
        let wanted = Set(identifiers)
        return AskService.categories(includeWhenLocked: true).filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [AskCategoryEntity] {
        AskService.matching(string, in: AskService.categories(includeWhenLocked: false), name: \.name)
    }

    @MainActor
    func suggestedEntities() async throws -> [AskCategoryEntity] {
        AskService.categories(includeWhenLocked: false)
    }
}

/// An account to ask about: the user's accounts, archived excluded. With App Lock on, no names are offered.
struct AskAccountEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
    static var defaultQuery = AskAccountQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AskAccountQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [AskAccountEntity] {
        let wanted = Set(identifiers)
        return AskService.accounts(includeWhenLocked: true).filter { wanted.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [AskAccountEntity] {
        AskService.matching(string, in: AskService.accounts(includeWhenLocked: false), name: \.name)
    }

    @MainActor
    func suggestedEntities() async throws -> [AskAccountEntity] {
        AskService.accounts(includeWhenLocked: false)
    }
}

/// Whose spending: Everyone, Me, or the partner by name (offered only in a household).
struct AskPersonEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Person"
    static var defaultQuery = AskPersonQuery()

    /// `PersonFilter` raw value.
    var id: String
    var name: String

    var filter: PersonFilter { PersonFilter(rawValue: id) ?? .everyone }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct AskPersonQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [AskPersonEntity] {
        let all = AskService.people(householdOnly: false)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    @MainActor
    func entities(matching string: String) async throws -> [AskPersonEntity] {
        AskService.matching(string, in: AskService.people(householdOnly: true), name: \.name)
    }

    @MainActor
    func suggestedEntities() async throws -> [AskPersonEntity] {
        AskService.people(householdOnly: true)
    }
}

// MARK: - Reading

/// The intents' reading path, separated from App Intents types so it can be unit tested with an
/// in-memory container. Reads only: fetches through a fresh `ModelContext` that is never saved.
@MainActor
enum AskService {
    static let newerStoreAnswer = "My Private Tally can't open its data: it was saved by a newer version of the app. "
        + "Install that version to see your numbers."
    static let unreadableAnswer = "My Private Tally couldn't read its data on this iPhone. Open the app and try again."

    /// The whole path of an intent: refuse while a data operation holds the gate (never read a
    /// half-restored store), open the store with `open` (the app passes `PersistenceController.shared`,
    /// which runs the GR-13 generation check), read, and build the answer.
    static func answer(gate: DataOperationGate = .shared, now: Date = Date(),
                       calendar: Calendar = DashboardSnapshot.calendar,
                       opening open: () throws -> ModelContainer = { try PersistenceController.shared },
                       _ build: (AskAnswers.Input) -> String) -> String {
        guard !gate.isHeld else { return AskAnswers.busyAnswer }
        let container: ModelContainer
        do {
            container = try open()
        } catch StoreOpenError.writtenByNewerVersion {
            return newerStoreAnswer
        } catch {
            return unreadableAnswer
        }
        guard let input = try? input(context: ModelContext(container), now: now, calendar: calendar) else {
            return unreadableAnswer
        }
        // The gate may have been taken while reading: don't answer from a store being replaced.
        guard !gate.isHeld else { return AskAnswers.busyAnswer }
        return build(input)
    }

    /// Everything the answers read, from the SAVED store (fetches only). Sample data counts, as on the
    /// Dashboard; the currency is the app's setting.
    static func input(context: ModelContext, now: Date, calendar: Calendar) throws -> AskAnswers.Input {
        let settings = try firstSettings(context)
        let currencyCode = settings?.currencyCode ?? Money.defaultCurrencyCode
        return AskAnswers.Input(
            transactions: try context.fetch(FetchDescriptor<TransactionRecord>()).toDomain(),
            accounts: try context.fetch(FetchDescriptor<AccountRecord>()).toDomain(),
            categories: try context.fetch(FetchDescriptor<CategoryRecord>()).toDomain(),
            budgets: try context.fetch(FetchDescriptor<BudgetRecord>()).map { $0.toDomain() },
            rules: try context.fetch(FetchDescriptor<RecurringRuleRecord>()).compactMap { $0.toDomain() },
            valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
            appLockEnabled: settings?.appLockEnabled ?? false,
            hasSampleData: SampleDataService.hasSampleData(context: context),
            partnerName: settings?.partnerName,
            now: now,
            calendar: calendar,
            format: { Money.format($0, currencyCode: currencyCode) })
    }

    private static func firstSettings(_ context: ModelContext) throws -> AppSettingsRecord? {
        var descriptor = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)])
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// A fresh read-only context on the shared store, or nil when it can't be opened or is busy.
    private static func readingContext(opening open: () throws -> ModelContainer) -> ModelContext? {
        guard !DataOperationGate.shared.isHeld, let container = try? open() else { return nil }
        return ModelContext(container)
    }

    private static func isLocked(_ context: ModelContext) -> Bool {
        ((try? firstSettings(context))?.appLockEnabled) ?? false
    }

    /// Non-archived categories, by sort order then name. Empty with App Lock on unless `includeWhenLocked`
    /// (resolving ids the user already chose in a shortcut).
    static func categories(includeWhenLocked: Bool,
                           opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> [AskCategoryEntity] {
        guard let context = readingContext(opening: open), includeWhenLocked || !isLocked(context) else { return [] }
        let records = (try? context.fetch(FetchDescriptor<CategoryRecord>(
            sortBy: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)]))) ?? []
        return records.filter { !$0.isArchived }.map { AskCategoryEntity(id: $0.id, name: $0.name) }
    }

    /// Accounts, archived excluded, in the app's order. Empty with App Lock on unless `includeWhenLocked`.
    static func accounts(includeWhenLocked: Bool,
                         opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> [AskAccountEntity] {
        guard let context = readingContext(opening: open), includeWhenLocked || !isLocked(context) else { return [] }
        let records = (try? context.fetch(FetchDescriptor<AccountRecord>(
            sortBy: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.createdAt)]))) ?? []
        return records.filter { !$0.isArchived }.map { AskAccountEntity(id: $0.id, name: $0.name) }
    }

    /// Everyone, Me and the partner (by name). `householdOnly`: the partner only in a household.
    static func people(householdOnly: Bool,
                       opening open: () throws -> ModelContainer = { try PersistenceController.shared }) -> [AskPersonEntity] {
        let context = readingContext(opening: open)
        let partnerName = context.flatMap { try? firstSettings($0) }?.partnerName
        let accounts = context.flatMap { try? $0.fetch(FetchDescriptor<AccountRecord>()) } ?? []
        var people = [AskPersonEntity(id: PersonFilter.everyone.rawValue, name: "Everyone"),
                      AskPersonEntity(id: PersonFilter.me.rawValue, name: "Me")]
        if !householdOnly || accounts.isHousehold {
            people.append(AskPersonEntity(id: PersonFilter.partner.rawValue,
                                          name: AskAnswers.partnerDisplayName(partnerName)))
        }
        return people
    }

    /// Case- and diacritic-insensitive "contains" on the name.
    static func matching<T>(_ text: String, in items: [T], name: KeyPath<T, String>) -> [T] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return items }
        return items.filter { $0[keyPath: name].range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
