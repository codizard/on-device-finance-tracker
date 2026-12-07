import Foundation
import SwiftData
import FinanceCore

/// ALERT1 "Bank alerts → To review". iOS gives apps no way to read other apps' notifications, so the
/// alert reaches the app through the user's own Shortcuts automations (a bank's text message, a Wallet
/// transaction) or a paste. Every path ends here: the text is parsed on this iPhone
/// (`FinanceCore.BankAlertParser`), and at most ONE `TransactionRecord` is created — always with
/// `needsReview = true`, never a final transaction.
///
/// Stored outside the store (UserDefaults, no schema change):
/// - `bankAlertsEnabled`: the opt-in (written only by the Settings toggle). Off → the intents add nothing.
/// - `bankAlertLog`: one small entry per added alert — a one-way hash of the normalized text + amount +
///   day (never the text), the record id, the account chosen, and the flags the review card shows.
///   It is the duplicate-delivery guard (same hash → nothing added, even after the record was
///   discarded) and the memory for learning accounts. Capped at `logLimit` entries / `logDays` days.
/// - `bankAlertAccounts`: remembered "last 4 / card name / sender → account", learned when the user
///   changes an alert's account in To review.
/// The source shows on the record itself as a tag (`from-bank-text`, `from-wallet`, `from-bank-alert`),
/// so it survives backups and CSV; the raw alert text is never stored.
@MainActor
enum BankAlertService {
    nonisolated static let enabledKey = "bankAlertsEnabled"
    nonisolated static let logKey = "bankAlertLog"
    nonisolated static let learnedAccountsKey = "bankAlertAccounts"
    nonisolated static let logLimit = 500
    nonisolated static let logDays = 60

    enum Source: String, Codable, CaseIterable {
        case text, wallet, paste

        var tag: String {
            switch self {
            case .text: "from-bank-text"
            case .wallet: "from-wallet"
            case .paste: "from-bank-alert"
            }
        }

        /// The review card's source line.
        var label: String {
            switch self {
            case .text: "From a bank text"
            case .wallet: "From Wallet"
            case .paste: "From a pasted alert"
            }
        }

        static func of(_ tags: [String]) -> Source? {
            allCases.first { tags.contains($0.tag) }
        }
    }

    struct LogEntry: Codable, Equatable {
        var fingerprint: String
        var recordId: UUID
        var addedAt: Date
        /// "last4:1234" / "card:apple card" / "sender:chase" — what an account choice is learned for.
        var sourceKey: String?
        var lastFour: String?
        var accountId: UUID
        var accountGuessed: Bool
        var possibleTransfer: Bool
    }

    /// What would be added (the paste sheet shows it before adding; the intents add it at once).
    struct Plan {
        var alert: BankAlert
        var source: Source
        var accountId: UUID
        var accountName: String
        /// No last-4 / remembered match: the default account was taken (the card says "check it").
        var accountGuessed: Bool
        var categoryId: UUID?
        var categoryName: String?
        var duplicate: FinanceCore.Transaction?
        var fingerprint: String
        var sourceKey: String?
    }

    enum Preview {
        case add(Plan)
        case alreadyAdded
        case notATransaction(BankAlertRejection)
        case noAccount
    }

    // MARK: - Messages (the intents' spoken / shown line; never more than amount and merchant)

    static let offMessage = "Bank alerts are off in My Private Tally — nothing added. Turn them on in Settings → Bank alerts."
    static let busyMessage = "My Private Tally is busy restoring or importing. Try again in a moment — nothing added."
    static let notTransactionMessage = "Not a transaction — nothing added"
    static let noAmountMessage = "No amount in that alert — nothing added"
    static let alreadyAddedMessage = "Already added — nothing added"
    static let noAccountMessage = "Add an account in My Private Tally first — nothing added"
    static let saveFailedMessage = "My Private Tally couldn't save it. Open the app and try again — nothing added."
    static let duplicateSuffix = " It looks like one you already have."

    static func message(for preview: Preview, currencyCode: String) -> String {
        switch preview {
        case .add(let plan): return addedMessage(plan, currencyCode: currencyCode)
        case .alreadyAdded: return alreadyAddedMessage
        case .notATransaction(let reason): return reason == .noAmount ? noAmountMessage : notTransactionMessage
        case .noAccount: return noAccountMessage
        }
    }

    static func addedMessage(_ plan: Plan, currencyCode: String) -> String {
        let amount = Money.format(plan.alert.amount, currencyCode: currencyCode)
        let at = plan.alert.merchant.isEmpty ? "" : (plan.alert.type == .income ? " from " : " at ") + plan.alert.merchant
        return "Added \(amount)\(at) to To review." + (plan.duplicate != nil ? duplicateSuffix : "")
    }

    // MARK: - Intents' whole path

    static var isEnabled: Bool { isEnabled(UserDefaults.standard) }
    nonisolated static func isEnabled(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: enabledKey) }

    /// "Add Bank Alert to Review": opt-in → gate → store → parse → plan → add.
    static func receiveText(_ text: String, sender: String?, now: Date = Date(), defaults: UserDefaults = .standard,
                            gate: DataOperationGate = .shared, opening open: () throws -> ModelContainer) -> String {
        receive(defaults: defaults, gate: gate, opening: open) { context in
            preview(text: text, sender: sender, source: .text, now: now, context: context, defaults: defaults)
        } commit: { plan, context in
            commit(plan, context: context, defaults: defaults, now: now)
        }
    }

    /// "Add Wallet Transaction to Review" (Shortcuts' Wallet "Transaction" automation).
    static func receiveWallet(merchant: String?, amount: String, card: String?, name: String?, now: Date = Date(),
                              defaults: UserDefaults = .standard, gate: DataOperationGate = .shared,
                              opening open: () throws -> ModelContainer) -> String {
        receive(defaults: defaults, gate: gate, opening: open) { context in
            previewWallet(merchant: merchant, amount: amount, card: card, name: name, now: now, context: context, defaults: defaults)
        } commit: { plan, context in
            commit(plan, context: context, defaults: defaults, now: now)
        }
    }

    private static func receive(defaults: UserDefaults, gate: DataOperationGate, opening open: () throws -> ModelContainer,
                                plan: (ModelContext) -> Preview,
                                commit: (Plan, ModelContext) -> String) -> String {
        guard isEnabled(defaults) else { return offMessage }
        // A restore / erase / import holds the gate: never write into the middle of it.
        guard !gate.isHeld else { return busyMessage }
        let container: ModelContainer
        do {
            container = try open()
        } catch StoreOpenError.writtenByNewerVersion {
            return QuickExpenseLogger.newerStoreMessage
        } catch {
            return "My Private Tally couldn't open its data on this iPhone. Open the app and try again — nothing added."
        }
        // Reads only (Guardrails review): the plan never creates a settings row, and the write goes
        // through its own context in `commit`.
        let context = container.mainContext
        let currency = currencyCode(in: context)
        let result = plan(context)
        guard case .add(let p) = result else { return message(for: result, currencyCode: currency) }
        return commit(p, context)
    }

    // MARK: - Plan

    static func preview(text: String, sender: String?, source: Source, now: Date, context: ModelContext,
                        defaults: UserDefaults, calendar: Calendar = .current) -> Preview {
        let parsed = BankAlertParser.parse(text, receivedAt: now, calendar: calendar)
        guard case .transaction(var alert) = parsed else {
            if case .notATransaction(let reason) = parsed { return .notATransaction(reason) }
            return .notATransaction(.unclear)
        }
        // An explicit date on the day received keeps the time received (orders the day's list).
        if alert.dateFromText, calendar.isDate(alert.date, inSameDayAs: now) { alert.date = now }
        let fingerprint = BankAlertParser.fingerprint(text: text, alert: alert, calendar: calendar)
        let senderKey = sender.map(BankAlertParser.key).flatMap { $0.isEmpty ? nil : "sender:" + $0 }
        return plan(alert, source: source, fingerprint: fingerprint, cardName: nil, senderKey: senderKey,
                    context: context, defaults: defaults, calendar: calendar)
    }

    static func previewWallet(merchant: String?, amount: String, card: String?, name: String?, now: Date,
                              context: ModelContext, defaults: UserDefaults, calendar: Calendar = .current) -> Preview {
        let shownMerchant = [merchant, name].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let parsed = BankAlertParser.wallet(merchant: shownMerchant, amount: amount, card: card, receivedAt: now)
        guard case .transaction(let alert) = parsed else {
            if case .notATransaction(let reason) = parsed { return .notATransaction(reason) }
            return .notATransaction(.unclear)
        }
        let fingerprint = BankAlertParser.walletFingerprint(merchant: shownMerchant, card: card, alert: alert, receivedAt: now)
        return plan(alert, source: .wallet, fingerprint: fingerprint, cardName: card, senderKey: nil,
                    context: context, defaults: defaults, calendar: calendar)
    }

    private static func plan(_ alert: BankAlert, source: Source, fingerprint: String, cardName: String?, senderKey: String?,
                             context: ModelContext, defaults: UserDefaults, calendar: Calendar) -> Preview {
        if log(defaults).contains(where: { $0.fingerprint == fingerprint }) { return .alreadyAdded }

        let accounts = (try? context.fetch(FetchDescriptor<AccountRecord>(
            sortBy: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.createdAt)]
        ))) ?? []
        let active = accounts.filter { !$0.isGone && !$0.isArchived }
        guard !active.isEmpty else { return .noAccount }
        let activeIds = Set(active.map(\.id))

        let cardKey = cardName.map(BankAlertParser.key).flatMap { $0.isEmpty ? nil : "card:" + $0 }
        let lastFourKey = alert.lastFour.map { "last4:" + $0 }
        let keys = [lastFourKey, cardKey, senderKey].compactMap { $0 }
        let map = accountMap(defaults)

        var chosen: AccountRecord?
        // 1. Exactly one account whose name or institution carries the last 4 ("Chase card …1234").
        if let four = alert.lastFour {
            let hits = active.filter { $0.name.contains(four) || $0.institution.contains(four) }
            if hits.count == 1 { chosen = hits[0] }
        }
        // 2. A remembered choice (learned in To review), most specific key first.
        if chosen == nil {
            for key in keys {
                if let id = map[key].flatMap(UUID.init(uuidString:)), activeIds.contains(id) {
                    chosen = active.first { $0.id == id }
                    break
                }
            }
        }
        // 3. Wallet: an account named exactly like the card ("Apple Card").
        if chosen == nil, let card = cardName {
            let hits = active.filter { BankAlertParser.key($0.name) == BankAlertParser.key(card) }
            if hits.count == 1 { chosen = hits[0] }
        }
        let guessed = chosen == nil
        // 4. Else the entry form's default (last used, else the first) — and the card says "check it".
        if chosen == nil {
            chosen = existingSettings(in: context)?.lastUsedAccountId.flatMap { id in active.first { $0.id == id } }
                ?? active.first
        }
        guard let account = chosen else { return .noAccount }

        let records = ((try? context.fetch(FetchDescriptor<TransactionRecord>())) ?? []).filter { !$0.isGone }
        let history = records.toDomain()
        let categories = ((try? context.fetch(FetchDescriptor<CategoryRecord>())) ?? [])
        let suggestion = alert.merchant.isEmpty ? nil
            : CategorySuggester.suggest(merchant: alert.merchant, type: alert.type, history: history,
                                        categories: categories.map { $0.toDomain() })
        let duplicate = DuplicateFinder.alertMatches(amount: alert.amount, merchant: alert.merchant, date: alert.date,
                                                     type: alert.type, in: history, calendar: calendar).first
        return .add(Plan(alert: alert, source: source, accountId: account.id, accountName: account.name,
                         accountGuessed: guessed, categoryId: suggestion?.categoryId,
                         categoryName: suggestion.flatMap { s in categories.first { $0.id == s.categoryId }?.name },
                         duplicate: duplicate, fingerprint: fingerprint, sourceKey: keys.first))
    }

    // MARK: - Add (the one write)

    /// Inserts ONE transaction with `needsReview = true` and logs its fingerprint. Returns the result
    /// line. Nothing is written while the data-operation gate is held. The row is written in its OWN
    /// `ModelContext` on `context`'s container with one save (Guardrails review): the shared main
    /// context may hold the app's unrelated unsaved edits, which an alert must never save; a failed
    /// save rolls back only that context.
    static func commit(_ plan: Plan, context: ModelContext, defaults: UserDefaults,
                       gate: DataOperationGate = .shared, now: Date = Date()) -> String {
        guard !gate.isHeld else { return busyMessage }
        // A second look right before the write (a paste sheet may have stayed open).
        if log(defaults).contains(where: { $0.fingerprint == plan.fingerprint }) { return alreadyAddedMessage }
        let type = plan.alert.type == .income ? TransactionType.income : .expense
        guard Validation.errors(amount: plan.alert.amount, type: type, categoryId: plan.categoryId,
                                accountId: plan.accountId, toAccountId: nil).isEmpty else {
            return notTransactionMessage
        }
        let record = TransactionRecord(
            date: plan.alert.date,
            amount: plan.alert.amount,
            typeRaw: type.rawValue,
            categoryId: plan.categoryId,
            merchant: plan.alert.merchant,
            accountId: plan.accountId,
            tags: [plan.source.tag],
            needsReview: true,
            createdAt: now,
            updatedAt: now
        )
        let own = ModelContext(context.container)
        own.autosaveEnabled = false
        own.insert(record)
        do {
            try own.save()
        } catch {
            own.rollback()
            return saveFailedMessage
        }
        var entries = log(defaults)
        entries.append(LogEntry(fingerprint: plan.fingerprint, recordId: record.id, addedAt: now, sourceKey: plan.sourceKey,
                                lastFour: plan.alert.lastFour, accountId: plan.accountId, accountGuessed: plan.accountGuessed,
                                possibleTransfer: plan.alert.possibleTransfer))
        writeLog(entries, now: now, defaults: defaults)
        return addedMessage(plan, currencyCode: currencyCode(in: own))
    }

    /// The settings row if there is one — never inserted (an alert must not create records besides its one row).
    private static func existingSettings(in context: ModelContext) -> AppSettingsRecord? {
        var descriptor = FetchDescriptor<AppSettingsRecord>(sortBy: [SortDescriptor(\AppSettingsRecord.createdAt)])
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private static func currencyCode(in context: ModelContext) -> String {
        existingSettings(in: context)?.currencyCode ?? Money.defaultCurrencyCode
    }

    // MARK: - Review card + learning

    nonisolated static func entry(for recordId: UUID, defaults: UserDefaults = .standard) -> LogEntry? {
        log(defaults).last { $0.recordId == recordId }
    }

    /// After an edit in To review: a changed account is remembered for this alert's card / sender.
    nonisolated static func learnAccount(recordId: UUID, accountId: UUID, defaults: UserDefaults = .standard) {
        var entries = log(defaults)
        guard let index = entries.lastIndex(where: { $0.recordId == recordId }),
              entries[index].accountId != accountId else { return }
        if let key = entries[index].sourceKey {
            var map = accountMap(defaults)
            map[key] = accountId.uuidString
            defaults.set(map, forKey: learnedAccountsKey)
        }
        entries[index].accountId = accountId
        entries[index].accountGuessed = false
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: logKey) }
    }

    /// What a bulk Account change taught (BULK1 Undo, Guardrails review): for each remembered key and
    /// alert-log entry it changed, the value before and the value it wrote. Kept in memory with the
    /// batch's Undo, never stored.
    struct LearnedChange: Equatable {
        struct Key: Equatable { var key: String; var before: String?; var after: String? }
        struct Entry: Equatable {
            var recordId: UUID
            var beforeAccountId: UUID; var beforeGuessed: Bool
            var afterAccountId: UUID; var afterGuessed: Bool
        }
        var keys: [Key] = []
        var entries: [Entry] = []
        var isEmpty: Bool { keys.isEmpty && entries.isEmpty }
    }

    /// `learnAccount` for several records, returning what it changed so an Undo can put it back.
    nonisolated static func learnAccounts(recordIds: [UUID], accountId: UUID, defaults: UserDefaults) -> LearnedChange {
        let mapBefore = accountMap(defaults)
        let logBefore = log(defaults)
        for id in recordIds { learnAccount(recordId: id, accountId: accountId, defaults: defaults) }
        let mapAfter = accountMap(defaults)
        let logAfter = log(defaults)
        var change = LearnedChange()
        for key in Set(mapBefore.keys).union(mapAfter.keys).sorted() where mapBefore[key] != mapAfter[key] {
            change.keys.append(.init(key: key, before: mapBefore[key], after: mapAfter[key]))
        }
        for id in recordIds {
            guard let b = logBefore.lastIndex(where: { $0.recordId == id }),
                  let a = logAfter.lastIndex(where: { $0.recordId == id }),
                  logBefore[b] != logAfter[a] else { continue }
            change.entries.append(.init(recordId: id, beforeAccountId: logBefore[b].accountId, beforeGuessed: logBefore[b].accountGuessed,
                                        afterAccountId: logAfter[a].accountId, afterGuessed: logAfter[a].accountGuessed))
        }
        return change
    }

    /// Undo of `learnAccounts`: each key and log entry still as the change left it gets its earlier value
    /// back (a key that didn't exist is removed); one learned again since is kept.
    nonisolated static func undoLearned(_ change: LearnedChange, defaults: UserDefaults) {
        guard !change.isEmpty else { return }
        var map = accountMap(defaults)
        for k in change.keys where map[k.key] == k.after { map[k.key] = k.before }
        defaults.set(map, forKey: learnedAccountsKey)
        var entries = log(defaults)
        for e in change.entries {
            guard let i = entries.lastIndex(where: { $0.recordId == e.recordId }),
                  entries[i].accountId == e.afterAccountId, entries[i].accountGuessed == e.afterGuessed else { continue }
            entries[i].accountId = e.beforeAccountId
            entries[i].accountGuessed = e.beforeGuessed
        }
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: logKey) }
    }

    nonisolated static func rememberedAccountCount(_ defaults: UserDefaults = .standard) -> Int { accountMap(defaults).count }

    /// "Forget remembered accounts" and Erase all data: the learned choices and the alert log go
    /// (the opt-in stays as the user set it).
    nonisolated static func forgetAll(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: learnedAccountsKey)
        defaults.removeObject(forKey: logKey)
    }

    nonisolated static func forgetAccounts(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: learnedAccountsKey)
    }

    // MARK: - Storage

    nonisolated static func log(_ defaults: UserDefaults) -> [LogEntry] {
        guard let data = defaults.data(forKey: logKey),
              let entries = try? JSONDecoder().decode([LogEntry].self, from: data) else { return [] }
        return entries
    }

    private nonisolated static func writeLog(_ entries: [LogEntry], now: Date, defaults: UserDefaults) {
        let cutoff = now.addingTimeInterval(-Double(logDays) * 86_400)
        let kept = Array(entries.filter { $0.addedAt >= cutoff }.suffix(logLimit))
        if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: logKey) }
    }

    private nonisolated static func accountMap(_ defaults: UserDefaults) -> [String: String] {
        (defaults.dictionary(forKey: learnedAccountsKey) as? [String: String]) ?? [:]
    }
}
