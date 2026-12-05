import Foundation

// IMP-7…10, -15, -21, -22, -24…27, -29 (docs/requirements/IMPORT.md): the ONE source of the preview's
// numbers and of what Import writes. Pure: the app hands in what the store holds (`ImportExisting`)
// and the user's choices (`ImportChoices`), and writes exactly `ImportPlan`'s inserts plus the
// opening-balance changes the user kept on (IMP-GR-2).

/// What the store holds, as values (read once when the preview opens).
public struct ImportExisting: Hashable, Sendable {
    public var accounts: [Account]
    public var categories: [Category]
    /// Every stored transaction (sample ones too: balances include them; matching ignores them).
    public var transactions: [Transaction]
    /// Sample records are never duplicate or look-alike candidates (IMP-GR-10).
    public var sampleTransactionIds: Set<UUID>
    /// Settings → partner name ("" = none).
    public var partnerName: String
    /// Every recorded point (values and balance updates, A2): balances in the preview follow them
    /// (ACC-10), and an account with a balance update is "anchored" (ACC-17, N9). Never written.
    public var valuations: [Valuation]
    /// Settings → currency (ISO code): a bank download in another currency is refused (I4).
    public var currencyCode: String = "USD"

    public init(accounts: [Account], categories: [Category], transactions: [Transaction],
                sampleTransactionIds: Set<UUID> = [], partnerName: String = "", valuations: [Valuation] = [],
                currencyCode: String = "USD") {
        self.currencyCode = currencyCode
        self.accounts = accounts
        self.categories = categories
        self.transactions = transactions
        self.sampleTransactionIds = sampleTransactionIds
        self.partnerName = partnerName
        self.valuations = valuations
    }

    /// ACC-17 / N9: accounts with any balance-family point. Keep today's balance (IMP-15) is never
    /// offered or applied for them: their balance follows the latest update, so moving the opening
    /// balance would not keep today's balance — it would only rewrite the past.
    public var anchoredAccountIds: Set<UUID> {
        Set(valuations.filter { $0.family == .balance }.map(\.accountId))
    }

    /// "Belongs to" is shown only in a household: some account is the partner's or joint, or a partner name is set.
    public var isHousehold: Bool {
        !partnerName.trimmingCharacters(in: .whitespaces).isEmpty || accounts.contains { $0.owner != .me }
    }

    /// Changes whenever anything the plan depends on changes (IMP-GR-12 stale check). Order-free.
    public var fingerprint: Int {
        var total = accounts.count &* 31 &+ categories.count &* 17 &+ transactions.count
        for a in accounts { total = total &+ a.hashValue }
        for c in categories { total = total &+ c.hashValue }
        for t in transactions { total = total &+ t.hashValue }
        for v in valuations { total = total &+ v.hashValue }
        var h = Hasher()
        h.combine(total)
        h.combine(sampleTransactionIds.count)
        h.combine(partnerName)
        return h.finalize()
    }
}

/// A distinct account name in the file (IMP-7).
public struct ImportFileAccount: Hashable, Sendable, Identifiable {
    /// Folded name: case-insensitive, whitespace collapsed.
    public var id: String
    /// As the file writes it (first occurrence).
    public var name: String
    public var rowCount: Int
    /// The unique non-archived account with this name, else nil (→ New account).
    public var match: UUID?
    /// "More than one account is named Chase." / "An archived account is named Chase."
    public var note: String?
    /// For a new account: from the name, improved by the rows (card payments in → credit card).
    public var guessedType: AccountType
    public var guessedKind: InvestmentKind?
    /// For a new account guessed as a loan (A3, ACC-28): its kind from the name's whole words.
    public var guessedLoanKind: LoanKind? = nil
    /// From the file's owner column only (IMP-8): partner when every owner value is the partner's name.
    public var guessedOwner: AccountOwner
}

public enum ImportAccountTarget: Hashable, Sendable {
    case existing(UUID)
    case new
    case skip
}

/// A new account's details the user can change in the preview.
public struct ImportNewAccount: Hashable, Sendable {
    public var name: String
    public var type: AccountType
    public var owner: AccountOwner
    /// "Balance today" as typed; for a credit card "What you owe today", entered positive (IMP-10b).
    /// nil = not set (opening balance 0, IMP-10c).
    public var balanceToday: Decimal?

    public init(name: String, type: AccountType, owner: AccountOwner = .me, balanceToday: Decimal? = nil) {
        self.name = name
        self.type = type
        self.owner = owner
        self.balanceToday = balanceToday
    }
}

/// Everything the user can choose in the preview. Defaults: `ImportPlan.defaultChoices`.
public struct ImportChoices: Hashable, Sendable {
    /// File account id → target.
    public var targets: [String: ImportAccountTarget]
    /// File account id → details of its new account (used when the target is `.new`).
    public var newAccounts: [String: ImportNewAccount]
    /// Unpaired-transfer group id → the other account ("Transfer to/from …"). Absent = Leave out (default).
    public var unpairedAccounts: [String: UUID]
    /// Refs (`ImportRef`: the line for one file) of look-alike rows the user chose "Add anyway" for.
    public var addAnyway: Set<Int>
    /// Existing account id → Keep today's balance. Absent = on (default, §15).
    public var keepTodaysBalance: [UUID: Bool]
    /// File category id (`ImportFileCategory.id`) → where its rows go (IMP-19). Absent = the default
    /// (IMP-18). A choice the user made is never a guess: its rows aren't flagged for the category.
    public var categoryTargets: [String: ImportCategoryTarget]
    /// MERCH1 "Clean up names": nil = each file's default (`ImportPlanFile.cleansNamesByDefault`).
    /// Only what an import writes as the name changes; duplicate keys and groups keep the file's text.
    public var cleanNames: Bool?

    public init(targets: [String: ImportAccountTarget] = [:], newAccounts: [String: ImportNewAccount] = [:],
                unpairedAccounts: [String: UUID] = [:], addAnyway: Set<Int> = [], keepTodaysBalance: [UUID: Bool] = [:],
                categoryTargets: [String: ImportCategoryTarget] = [:], cleanNames: Bool? = nil) {
        self.cleanNames = cleanNames
        self.targets = targets
        self.newAccounts = newAccounts
        self.unpairedAccounts = unpairedAccounts
        self.addAnyway = addAnyway
        self.keepTodaysBalance = keepTodaysBalance
        self.categoryTargets = categoryTargets
    }
}

/// One file of an import (IMP-45: one or several files = one plan = one save = one undo).
public struct ImportPlanFile: Hashable, Sendable {
    public var name: String
    public var format: ImportFormat
    /// Rows with `file` = this file's index in the import.
    public var rows: [ImportedRow]
    public var unreadable: [ImportRowError]
    /// Every row of this file goes to the review queue (IMP-29): a best known layout, or a mapping
    /// with a column still as the app guessed it.
    public var flagsEveryRow: Bool

    public init(name: String, format: ImportFormat, rows: [ImportedRow], unreadable: [ImportRowError],
                flagsEveryRow: Bool? = nil) {
        self.name = name
        self.format = format
        self.rows = rows
        self.unreadable = unreadable
        self.flagsEveryRow = flagsEveryRow ?? !format.isVerified
    }

    /// MERCH1: the format's default, or for a mapped layout whether its names mostly look like bank text.
    public var cleansNamesByDefault: Bool {
        format.cleansNamesByDefault ?? MerchantCleaner.mostlyRaw(rows.prefix(500).map(\.description))
    }
}

public struct ImportPlan: Hashable, Sendable {
    // MARK: Output types

    /// A file row the import leaves out because the app has it already (IMP-24).
    public struct Skipped: Hashable, Sendable {
        public var line: Int
        /// The file of the import it comes from (IMP-45).
        public var file: Int = 0
        public var date: Date
        public var amount: Decimal
        public var type: TransactionType
        public var description: String
        public var accountName: String

        public var ref: Int { ImportRef.make(file: file, line: line) }
    }

    /// IMP-25: a file row that looks like one the user saved (not added unless "Add anyway").
    public struct LookAlike: Hashable, Sendable, Identifiable {
        /// The file row's ref (`ImportRef`; its line for one file): "Add anyway" uses it.
        public var line: Int
        public var file: Skipped
        public var saved: Transaction
        public var savedAccountName: String
        /// The user chose "Add anyway".
        public var added: Bool
        public var id: Int { line }
    }

    /// IMP-22: marked rows whose other side isn't in the file, grouped by description.
    public struct UnpairedGroup: Hashable, Sendable, Identifiable {
        /// Folded description.
        public var id: String
        public var description: String
        public var rows: [Skipped]
        /// File accounts the rows are on (their targets can't be the other side).
        public var targetAccountIds: Set<UUID>
        /// The chosen other account, nil = left out.
        public var otherAccountId: UUID?
        /// Rows still left out (all when no account is chosen; those on the chosen account itself).
        public var leftOutCount: Int
        /// ACC-38 (N8): the group is about a loan or property — its rows are on one, or a loan /
        /// property account exists and the text names a loan in whole words ("MORTGAGE PMT"). The
        /// preview adds the D-2 line ("Log your monthly payment as an expense; extra principal as a
        /// transfer."). Like every group it starts as Leave out; the user may choose otherwise.
        public var aboutALoanOrProperty: Bool = false
        /// The D-2 line shown under such a group.
        public static let loanPaymentLine = "Log your monthly payment as an expense; extra principal as a transfer."
    }

    /// IMP-15: an existing account that gets history from before the user started.
    public struct BalanceLine: Hashable, Sendable, Identifiable {
        public var accountId: UUID
        public var accountName: String
        /// Today's balance before the import.
        public var before: Decimal
        /// After the import with the current choice.
        public var after: Decimal
        /// After the import if the choice were off (the earlier rows change today's balance).
        public var afterWithoutKeep: Decimal
        public var keep: Bool
        /// The rows dated before the account's start that this import inserts.
        public var earlierRowCount: Int
        public var openingBefore: Decimal
        public var openingAfter: Decimal
        public var id: UUID { accountId }
    }

    public struct OpeningBalanceChange: Hashable, Sendable {
        public var accountId: UUID
        public var from: Decimal
        public var to: Decimal
        /// Start of the account's first day (rows before it moved the opening balance). Undo uses it
        /// to keep today's balance when it keeps some of those rows (IMP-30d).
        public var cutoff: Date

        public init(accountId: UUID, from: Decimal, to: Decimal, cutoff: Date) {
            self.accountId = accountId
            self.from = from
            self.to = to
            self.cutoff = cutoff
        }
    }

    /// A new account's opening balance and where it came from (IMP-10).
    public struct NewAccountLine: Hashable, Sendable, Identifiable {
        public var fileAccountId: String
        public var account: Account
        /// The rows this import adds to it.
        public var rowCount: Int
        /// nil = "Balance not set — you can set it later in the account".
        public var balanceToday: Decimal?
        /// IMP-38: the balances file's oldest row for this account set the starting balance.
        public var balanceFromFile: FileBalance?
        public var id: String { fileAccountId }
    }

    /// A balance as of the end of `date`, from a balances file (IMP-38) or the file's own balance
    /// column (IMP-10a: `fromBalanceColumn`).
    public struct FileBalance: Hashable, Sendable {
        public var date: Date
        public var balance: Decimal
        public var fromBalanceColumn = false
    }

    /// IMP-11: an existing account and the file's running balance — information only, never a change.
    /// ACC-17: an existing account with a balance update that receives imported rows. Rows dated on
    /// or before its latest update don't change today's balance (the update already includes
    /// them); Keep today's balance is not offered for it. Information only (changes nothing).
    public struct AnchoredLine: Hashable, Sendable, Identifiable {
        public var accountId: UUID
        public var accountName: String
        /// The day of the account's latest balance update.
        public var updateDate: Date
        /// Imported rows of this account dated on or before that day.
        public var rowsBefore: Int
        /// Imported rows dated after it (they do change today's balance).
        public var rowsAfter: Int
        public var id: UUID { accountId }
    }

    public struct BalanceCheck: Hashable, Sendable, Identifiable {
        public var accountId: UUID
        public var accountName: String
        /// The file's newest day with a balance.
        public var date: Date
        /// The file's balance at the end of that day.
        public var fileBalance: Decimal
        /// The app's balance at the end of that day after this import (with Keep today's balance as chosen).
        public var appBalance: Decimal
        public var id: UUID { accountId }
        /// App − file (0 = they match).
        public var difference: Decimal { appBalance - fileBalance }
    }

    /// IMP-38: balance rows of a balances file imported with transactions that set nothing.
    public struct UnusedBalances: Hashable, Sendable {
        /// Investment accounts: their values come from the values import (import the file on its own).
        public var investment = 0
        /// Accounts you already have: an import never changes their balance (only Keep today's balance).
        public var existing = 0
        /// Accounts that aren't in the transactions files (or were skipped).
        public var other = 0
        /// Of `other`: rows whose account name looks like an investment account ("Fidelity Brokerage").
        public var otherLooksLikeInvestment = 0
        public var total: Int { investment + existing + other }

        public init(investment: Int = 0, existing: Int = 0, other: Int = 0, otherLooksLikeInvestment: Int = 0) {
            self.investment = investment
            self.existing = existing
            self.other = other
            self.otherLooksLikeInvestment = otherLooksLikeInvestment
        }
    }

    /// MERCH1: one distinct file name and the readable name the import writes for it.
    public struct CleanedName: Hashable, Sendable, Identifiable {
        /// As the file writes it ("AMZN Mktp US*2K3AB1").
        public var original: String
        /// What is imported ("Amazon").
        public var cleaned: String
        public var rowCount: Int
        public var id: String { original }
    }

    public struct Summary: Hashable, Sendable {
        public var transactionCount: Int
        public var firstDay: Date?
        public var lastDay: Date?
        public var spending: Decimal
        public var income: Decimal
        public var transferCount: Int
    }

    // MARK: Output

    /// The first file's format (the preview title); `formats` has one per file.
    public var format: ImportFormat
    public var formats: [ImportFormat]
    public var fileAccounts: [ImportFileAccount]
    /// IMP-19: one row per distinct file category of the rows this import adds.
    public var fileCategories: [ImportFileCategory]
    /// To insert. `createdAt` / `updatedAt` are placeholders: the app stamps the import time (IMP-30).
    public var transactions: [Transaction]
    public var newAccounts: [NewAccountLine]
    public var newCategories: [Category]
    /// Distinct file categories that matched one of the user's categories.
    public var matchedCategoryCount: Int
    /// Only the ones whose choice is on and that change the value.
    public var openingBalanceChanges: [OpeningBalanceChange]
    public var balanceLines: [BalanceLine]
    public var alreadyThere: [Skipped]
    public var lookAlikes: [LookAlike]
    public var unpairedGroups: [UnpairedGroup]
    public var unreadable: [ImportRowError]
    /// Rows of skipped file accounts, and native transfers whose two sides go into one account.
    public var skippedAccountRows: [Skipped]
    /// Monarch "Balance Adjustments" rows (left out, counted).
    public var balanceAdjustments: [Skipped]
    /// IMP-45: rows also in another of the files (overlapping downloads) — each key adds the largest
    /// count found in any one file.
    public var inOtherFile: [Skipped]
    public var unusedBalances: UnusedBalances
    /// "Both Checking and CHECKING 2 go into Chase Checking."
    public var warnings: [String]
    /// Every row of some file is flagged for review (best known layout, IMP-29).
    public var flagsEveryRow: Bool
    /// Rows flagged because the app suggested their category (✨, IMP-29).
    public var suggestedCategoryRows: Int
    public var summary: Summary
    /// IMP-14: rows the file says are pending — added when imported again after they post.
    public var pending: [Skipped] = []
    /// IMP-11: the file's running balance next to the app's, for existing accounts (information only).
    public var balanceChecks: [BalanceCheck] = []
    /// ACC-17: existing accounts with a balance update that this import adds rows to (information only).
    public var anchoredLines: [AnchoredLine] = []
    /// I3: rows the user had excluded in the old app (Copilot, Rocket Money) — left out unless "Add anyway".
    public var excluded: [Skipped] = []
    /// …and the ones the user chose "Add anyway" for (added, flagged for review).
    public var excludedAdded: [Skipped] = []
    /// MERCH1: "Clean up names" is on for some file of this plan (the switch's state).
    public var cleansNames = false
    /// MERCH1: the added expense/income names that cleaning changes, in file order (also when the switch
    /// is off: the preview offers the switch only when this is not empty).
    public var cleanedNames: [CleanedName] = []

    /// Every account an inserted transaction uses (the undo's recorded account set, IMP-30a).
    public var accountIds: Set<UUID> {
        var ids = Set<UUID>()
        for t in transactions { ids.insert(t.accountId); if let to = t.toAccountId { ids.insert(to) } }
        return ids
    }

    public var notAddedCount: Int {
        alreadyThere.count + lookAlikes.filter { !$0.added }.count + unpairedGroups.reduce(0) { $0 + $1.leftOutCount }
            + unreadable.count + skippedAccountRows.count + balanceAdjustments.count + inOtherFile.count + pending.count
            + excluded.count
    }

    public var canImport: Bool { !transactions.isEmpty }

    // MARK: - File accounts and defaults

    public static func fileAccountKey(_ name: String) -> String { MerchantSuggester.caseKey(name) }

    /// One entry per distinct (folded) account name, in file order, with its match and guesses.
    public static func fileAccounts(rows: [ImportedRow], existing: ImportExisting) -> [ImportFileAccount] {
        var order: [String] = []
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        var cardPaymentsIn: [String: Int] = [:]
        var owners: [String: Set<String>] = [:]
        func note(_ name: String) {
            let key = fileAccountKey(name)
            if names[key] == nil { names[key] = name; order.append(key) }
        }
        for r in rows {
            note(r.accountName)
            let key = fileAccountKey(r.accountName)
            counts[key, default: 0] += 1
            if r.marker == .cardPayment, r.type == .income { cardPaymentsIn[key, default: 0] += 1 }
            if !r.owner.isEmpty { owners[key, default: []].insert(r.owner.lowercased()) }
            if r.type == .transfer, !r.toAccountName.isEmpty {
                note(r.toAccountName)
                counts[fileAccountKey(r.toAccountName), default: 0] += 1
            }
        }
        let partner = existing.partnerName.trimmingCharacters(in: .whitespaces).lowercased()
        return order.map { key in
            let name = names[key] ?? key
            let same = existing.accounts.filter { fileAccountKey($0.name) == key }
            var match: UUID?
            var note: String?
            if same.count > 1 {
                note = "More than one account is named \(name)."
            } else if let only = same.first {
                if only.isArchived { note = "An archived account is named \(name); a new one is proposed." } else { match = only.id }
            }
            var guess = TransactionCSV.guessAccount(name)
            if guess.type == .other, cardPaymentsIn[key, default: 0] > 0 { guess = (.creditCard, nil, nil) }
            let ownerValues = owners[key] ?? []
            let owner: AccountOwner = !partner.isEmpty && !ownerValues.isEmpty && ownerValues == [partner] ? .partner : .me
            return ImportFileAccount(id: key, name: name, rowCount: counts[key] ?? 0, match: match, note: note,
                                     guessedType: guess.type, guessedKind: guess.kind, guessedLoanKind: guess.loanKind,
                                     guessedOwner: owner)
        }
    }

    /// Exact unique name match → that account; else a new account (IMP-7). Nothing else is guessed.
    /// Categories start at their defaults (IMP-18): no entry.
    public static func defaultChoices(fileAccounts: [ImportFileAccount]) -> ImportChoices {
        var choices = ImportChoices()
        for fa in fileAccounts {
            choices.targets[fa.id] = fa.match.map(ImportAccountTarget.existing) ?? .new
            choices.newAccounts[fa.id] = ImportNewAccount(name: fa.name, type: fa.guessedType, owner: fa.guessedOwner)
        }
        return choices
    }

    // MARK: - Make

    /// `now`: today (future dates were refused by the parser) and the placeholder time stamp.
    public static func make(format: ImportFormat, rows: [ImportedRow], unreadable: [ImportRowError],
                            choices: ImportChoices, existing: ImportExisting, calendar: Calendar, now: Date,
                            flagsEveryRow: Bool? = nil) -> ImportPlan {
        make(files: [ImportPlanFile(name: "", format: format, rows: rows, unreadable: unreadable)], choices: choices,
             existing: existing, calendar: calendar, now: now, flagsEveryRow: flagsEveryRow)
    }

    /// One plan for one or several files (IMP-45) and, for the starting balances of the accounts the
    /// import creates, the rows of a Monarch balances file picked with them (IMP-38).
    /// `flagsEveryRow` overrides the per-file rule (a file of an unverified format flags its rows).
    public static func make(files: [ImportPlanFile], balances: [ImportBalanceRow] = [], choices: ImportChoices,
                            existing: ImportExisting, calendar: Calendar, now: Date, flagsEveryRow: Bool? = nil) -> ImportPlan {
        var b = Builder(files: files, choices: choices, existing: existing, calendar: calendar, now: now)
        return b.run(balances: balances, flagsOverride: flagsEveryRow)
    }

    /// Cents, for every amount comparison (IMP-24/25: "amount to the cent").
    static func cents(_ d: Decimal) -> Decimal { Valuation.normalize(d) }
}

// MARK: - Builder

private struct Builder {
    let files: [ImportPlanFile]
    let rows: [ImportedRow]
    let choices: ImportChoices
    let existing: ImportExisting
    let calendar: Calendar
    let now: Date

    let fileAccounts: [ImportFileAccount]
    /// File account id → resolved app account id (existing or the new account's id); skip = absent.
    var targetIds: [String: UUID] = [:]
    var newAccountById: [UUID: (fileId: String, account: Account, choice: ImportNewAccount)] = [:]
    let accountById: [UUID: Account]

    init(files: [ImportPlanFile], choices: ImportChoices, existing: ImportExisting, calendar: Calendar, now: Date) {
        self.files = files
        rows = files.flatMap(\.rows)
        self.choices = choices
        self.existing = existing
        self.calendar = calendar
        self.now = now
        fileAccounts = ImportPlan.fileAccounts(rows: rows, existing: existing)
        accountById = Dictionary(existing.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The format of the file a row comes from.
    func format(of file: Int) -> ImportFormat {
        files.indices.contains(file) ? files[file].format : (files.first?.format ?? .native)
    }

    /// One candidate insert, before duplicates and look-alikes.
    struct Candidate {
        /// `ImportRef`s of the file rows it is made of (two for a pair), sorted.
        var refs: [Int]
        var date: Date
        var amount: Decimal
        var type: TransactionType
        var description: String
        var categoryPath: String
        var accountId: UUID
        var toAccountId: UUID?
        var notes: String
        var tags: [String]
        var fileAccountName: String
        /// The format of the (first) file row: its category rules.
        var format: ImportFormat
        /// A row of a best known layout (IMP-29; for a pair: either side's).
        var unverified: Bool
        /// Built from a row the user added despite a look-alike ("Add anyway"): flagged for review.
        var forceReview = false

        var line: Int { refs[0] % 1_000_000 }
        var file: Int { refs[0] / 1_000_000 }
    }

    func skipped(_ r: ImportedRow) -> ImportPlan.Skipped {
        ImportPlan.Skipped(line: r.line, file: r.file, date: r.date, amount: r.amount, type: r.type, description: r.description,
                           accountName: r.accountName)
    }

    func skipped(_ c: Candidate) -> ImportPlan.Skipped {
        ImportPlan.Skipped(line: c.line, file: c.file, date: c.date, amount: c.amount, type: c.type, description: c.description,
                           accountName: c.fileAccountName)
    }

    func dayKey(_ d: Date) -> Int {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }

    func dayNumber(_ d: Date) -> Int {
        Int((calendar.startOfDay(for: d).timeIntervalSinceReferenceDate / 86_400).rounded())
    }

    mutating func resolveTargets() -> [String] {
        var warnings: [String] = []
        let maxSort = existing.accounts.map(\.sortOrder).max() ?? -1
        var nextSort = maxSort + 1
        var intoExisting: [UUID: [String]] = [:]
        for fa in fileAccounts {
            switch choices.targets[fa.id] ?? (fa.match.map(ImportAccountTarget.existing) ?? .new) {
            case let .existing(id):
                // Only a still-present, non-archived account is a target (else the row is skipped).
                if let a = accountById[id], !a.isArchived {
                    targetIds[fa.id] = id
                    intoExisting[id, default: []].append(fa.name)
                }
            case .new:
                let choice = choices.newAccounts[fa.id] ?? ImportNewAccount(name: fa.name, type: fa.guessedType, owner: fa.guessedOwner)
                let name = MerchantSuggester.collapse(choice.name).isEmpty ? fa.name : MerchantSuggester.collapse(choice.name)
                let account = Account(name: name, type: choice.type, openingBalance: 0, sortOrder: nextSort, createdAt: now,
                                      owner: choice.owner,
                                      investmentKindRaw: choice.type == .investment ? (fa.guessedKind?.rawValue ?? "")
                                        : choice.type == .loan ? (fa.guessedLoanKind?.rawValue ?? "") : "")
                nextSort += 1
                targetIds[fa.id] = account.id
                newAccountById[account.id] = (fa.id, account, choice)
            case .skip:
                break
            }
        }
        for (id, names) in intoExisting.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where names.count > 1 {
            let accountName = accountById[id]?.name ?? ""
            warnings.append("Both \(names.joined(separator: " and ")) go into \(accountName).")
        }
        return warnings
    }

    func target(_ name: String) -> UUID? { targetIds[ImportPlan.fileAccountKey(name)] }

    mutating func run(balances: [ImportBalanceRow], flagsOverride: Bool?) -> ImportPlan {
        var warnings = resolveTargets()
        // The parser's review reasons, one line each (the rows are added, flagged for review).
        for r in rows {
            guard let reason = r.reviewReason else { continue }
            let place = files.count > 1 ? "File \(r.file + 1), line \(r.line)" : "Line \(r.line)"
            warnings.append("\(place): \(reason).")
        }
        let unreadable = files.flatMap(\.unreadable)
        func unverified(_ file: Int) -> Bool {
            flagsOverride ?? (files.indices.contains(file) ? files[file].flagsEveryRow : !format(of: file).isVerified)
        }
        var candidates: [Candidate] = []
        var skippedAccountRows: [ImportPlan.Skipped] = []
        var balanceAdjustments: [ImportPlan.Skipped] = []
        var marked: [(row: ImportedRow, accountId: UUID)] = []
        var pending: [ImportPlan.Skipped] = []
        var excluded: [ImportPlan.Skipped] = []
        var excludedAdded: [ImportPlan.Skipped] = []
        // MERCH1: per file, whether the import writes cleaned names; one clean per distinct text.
        let cleanByFile = files.map { choices.cleanNames ?? $0.cleansNamesByDefault }
        var cleanCache: [String: String] = [:]
        func cleaned(_ text: String) -> String {
            if let c = cleanCache[text] { return c }
            let c = MerchantCleaner.clean(text)
            cleanCache[text] = c
            return c
        }

        // Targets first: rows of skipped accounts, Monarch's balance adjustments and pending rows
        // (IMP-14) are left out.
        var targeted: [(row: ImportedRow, accountId: UUID, toAccountId: UUID?)] = []
        for r in rows {
            if r.pending { pending.append(skipped(r)); continue }
            // I3: excluded in the old app → left out, unless "Add anyway" (then flagged, below).
            if r.excluded {
                guard choices.addAnyway.contains(r.ref) else { excluded.append(skipped(r)); continue }
                excludedAdded.append(skipped(r))
            }
            if r.marker == .balanceAdjustment { balanceAdjustments.append(skipped(r)); continue }
            guard let accountId = target(r.accountName) else { skippedAccountRows.append(skipped(r)); continue }
            var to: UUID?
            if r.type == .transfer {
                guard let t = target(r.toAccountName), t != accountId else { skippedAccountRows.append(skipped(r)); continue }
                to = t
            }
            targeted.append((r, accountId, to))
        }

        // IMP-45: overlapping files (e.g. two Monarch downloads of 5,000 rows each) don't double: for each
        // duplicate key, only the file with the most rows of that key contributes them (ties: the first
        // file); the same rows in the other files are "in another file". The app's own copies are
        // subtracted below (IMP-24), so each key adds (largest count in one file) − (count in the app).
        var inOtherFile: [ImportPlan.Skipped] = []
        if files.count > 1 {
            var byKey: [String: [Int]] = [:]
            for (i, t) in targeted.enumerated() {
                // The FILE account is part of the key: two family cards mapped into one app account, each
                // with a NETFLIX 15.49 that day, are two purchases (I1b review) — only the same file
                // account's rows in two files overlap.
                let k = key(type: t.row.type, accountId: t.accountId, toAccountId: t.toAccountId, amount: t.row.amount,
                            date: t.row.date, description: t.row.description) + "|\(t.row.marker?.rawValue ?? "")"
                    + "|\(ImportPlan.fileAccountKey(t.row.accountName))|\(ImportPlan.fileAccountKey(t.row.toAccountName))"
                byKey[k, default: []].append(i)
            }
            var drop = Set<Int>()
            for indexes in byKey.values {
                let perFile = Dictionary(grouping: indexes, by: { targeted[$0].row.file })
                guard perFile.count > 1 else { continue }
                let winner = perFile.max { a, b in (a.value.count, -a.key) < (b.value.count, -b.key) }!.key
                for (file, list) in perFile where file != winner { drop.formUnion(list) }
            }
            inOtherFile = drop.sorted().map { skipped(targeted[$0].row) }
            targeted = targeted.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        }

        for t in targeted {
            let r = t.row
            if let to = t.toAccountId {
                candidates.append(Candidate(refs: [r.ref], date: r.date, amount: r.amount, type: .transfer,
                                            description: r.description, categoryPath: "", accountId: t.accountId,
                                            toAccountId: to, notes: r.notes, tags: r.tags, fileAccountName: r.accountName,
                                            format: format(of: r.file), unverified: unverified(r.file)))
                continue
            }
            if r.marker != nil { marked.append((r, t.accountId)); continue }
            candidates.append(Candidate(refs: [r.ref], date: r.date, amount: r.amount, type: r.type,
                                        description: r.description, categoryPath: r.categoryPath, accountId: t.accountId,
                                        toAccountId: nil, notes: r.notes, tags: r.tags, fileAccountName: r.accountName,
                                        format: format(of: r.file), unverified: unverified(r.file)))
        }

        // IMP-24 for rows an older import saved as an expense on one side and an income on the
        // other (the importer before I1a never made transfers): a marked row that equals a saved
        // expense/income row is already in the app — not paired, not grouped. If only one side of a
        // pair is saved, the other becomes an unpaired group (left out by default).
        let saved = existing.transactions.filter { !existing.sampleTransactionIds.contains($0.id) }
        var savedByKey: [String: [Transaction]] = [:]
        for t in saved.sorted(by: { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }) {
            savedByKey[key(type: t.type, accountId: t.accountId, toAccountId: t.toAccountId, amount: t.amount,
                           date: t.date, description: t.merchant), default: []].append(t)
        }
        var consumed = Set<UUID>()
        var alreadyThere: [ImportPlan.Skipped] = []
        // IMP-24 + MERCH1: a file row matches a saved row by the FILE's text; a saved row whose name was
        // cleaned (by an import with "Clean up names" on, or Clean Names… later) matches by the cleaned
        // text — whatever the switch says now, so the same file never adds its rows twice.
        func savedKey(type: TransactionType, accountId: UUID, toAccountId: UUID?, amount: Decimal, date: Date,
                      description: String) -> String {
            let k = key(type: type, accountId: accountId, toAccountId: toAccountId, amount: amount, date: date,
                        description: description)
            if type == .transfer || !(savedByKey[k]?.isEmpty ?? true) { return k }
            let c = cleaned(description)
            guard MerchantSuggester.caseKey(c) != MerchantSuggester.caseKey(description) else { return k }
            let alt = key(type: type, accountId: accountId, toAccountId: toAccountId, amount: amount, date: date, description: c)
            return (savedByKey[alt]?.isEmpty ?? true) ? k : alt
        }
        marked = marked.filter { m in
            let k = savedKey(type: m.row.type, accountId: m.accountId, toAccountId: nil, amount: m.row.amount, date: m.row.date,
                             description: m.row.description)
            guard var list = savedByKey[k], !list.isEmpty else { return true }
            consumed.insert(list.removeFirst().id)
            savedByKey[k] = list
            alreadyThere.append(skipped(m.row))
            return false
        }
        // …and one saved under OTHER text (e.g. an earlier Mint import, a Monarch file now): same account,
        // type and cents, ≤ 3 days, any description, one-to-one → a look-alike, not added unless "Add
        // anyway" (then it goes on to pairing / grouping, flagged for review).
        var markedLookAlikes: [ImportPlan.LookAlike] = []
        var addedAnywayRefs = Set(excludedAdded.map(\.ref))
        let markedMatches = LookAlikeMatcher.match(
            rows: marked.enumerated().map { i, m in
                (index: i, accountId: m.accountId, type: m.row.type, cents: ImportPlan.cents(m.row.amount),
                 day: dayNumber(m.row.date), line: m.row.ref)
            },
            saved: saved.filter { !consumed.contains($0.id) && $0.type != .transfer }.map {
                (transaction: $0, cents: ImportPlan.cents($0.amount), day: dayNumber($0.date))
            })
        var notAddedMarked = Set<Int>()
        for (index, savedTx) in markedMatches {
            consumed.insert(savedTx.id)
            let m = marked[index]
            let added = choices.addAnyway.contains(m.row.ref)
            if added { addedAnywayRefs.insert(m.row.ref) } else { notAddedMarked.insert(index) }
            markedLookAlikes.append(ImportPlan.LookAlike(line: m.row.ref, file: skipped(m.row), saved: savedTx,
                                                         savedAccountName: accountById[savedTx.accountId]?.name ?? "",
                                                         added: added))
        }
        marked = marked.enumerated().filter { !notAddedMarked.contains($0.offset) }.map(\.element)

        // IMP-21: pair marked rows (across the files too, IMP-45). ACC-38 (N8): a row on a loan or
        // property account is never paired by default — it (and the row it would have paired with)
        // goes to its group, Leave out, with the D-2 line.
        func isLoanOrProperty(_ id: UUID) -> Bool {
            let type = accountById[id]?.type ?? newAccountById[id]?.account.type
            return type == .loan || type == .property
        }
        let pairable = marked.indices.filter { !isLoanOrProperty(marked[$0].accountId) }
        let pairing = TransferMatcher.pair(pairable.map {
            (signed: marked[$0].row.signedAmount, day: dayNumber(marked[$0].row.date), accountId: marked[$0].accountId)
        }).map { (pairable[$0.0], pairable[$0.1]) }
        let loanOrPropertyExists = accountById.values.contains { !$0.isArchived && ($0.type == .loan || $0.type == .property) }
            || newAccountById.values.contains { $0.account.type == .loan || $0.account.type == .property }
        var paired = Set<Int>()
        for (a, b) in pairing {
            paired.insert(a); paired.insert(b)
            let (out, inn) = marked[a].row.signedAmount < 0 ? (marked[a], marked[b]) : (marked[b], marked[a])
            let date = min(out.row.date, inn.row.date)
            candidates.append(Candidate(refs: [out.row.ref, inn.row.ref].sorted(), date: date, amount: out.row.amount,
                                        type: .transfer, description: out.row.description, categoryPath: "",
                                        accountId: out.accountId, toAccountId: inn.accountId, notes: out.row.notes,
                                        tags: out.row.tags, fileAccountName: out.row.accountName, format: format(of: out.row.file),
                                        unverified: unverified(out.row.file) || unverified(inn.row.file)))
        }

        // IMP-23 (I3): an unpaired marked row whose other side the app already has as a TRANSFER (the
        // checking file imported last month made it): same account and direction, amount to the cent,
        // ≤ 4 days apart (and the chosen other account, when the user chose one) → already in the app.
        // One-to-one, closest date first. A saved expense / income is never converted: such a row was
        // matched above as a look-alike (IMP-25).
        var unpairedIndexes = marked.indices.filter { !paired.contains($0) }
        do {
            var edges: [(row: Int, saved: Transaction, distance: Int)] = []
            let savedTransfers = saved.filter { $0.type == .transfer && !consumed.contains($0.id) }
            for i in unpairedIndexes {
                let m = marked[i]
                let out = m.row.signedAmount < 0
                let cents = ImportPlan.cents(m.row.amount)
                let chosen = choices.unpairedAccounts[MerchantSuggester.caseKey(m.row.description)]
                for t in savedTransfers where ImportPlan.cents(t.amount) == cents {
                    let mine = out ? t.accountId : t.toAccountId
                    let other = out ? t.toAccountId : t.accountId
                    guard mine == m.accountId, other != m.accountId else { continue }
                    if let chosen, other != chosen { continue }
                    let d = abs(dayNumber(t.date) - dayNumber(m.row.date))
                    if d <= 4 { edges.append((i, t, d)) }
                }
            }
            var matchedRows = Set<Int>()
            for e in edges.sorted(by: { ($0.distance, marked[$0.row].row.ref, $0.saved.id.uuidString)
                < ($1.distance, marked[$1.row].row.ref, $1.saved.id.uuidString) })
            where !matchedRows.contains(e.row) && !consumed.contains(e.saved.id) {
                matchedRows.insert(e.row)
                consumed.insert(e.saved.id)
                alreadyThere.append(skipped(marked[e.row].row))
            }
            unpairedIndexes.removeAll { matchedRows.contains($0) }
        }

        // IMP-22: the rest, grouped by description; Leave out unless the user chose the other account.
        var groupOrder: [String] = []
        var groups: [String: ImportPlan.UnpairedGroup] = [:]
        var groupTransfers: [(candidate: Candidate, group: String, out: Bool)] = []
        for i in unpairedIndexes {
            let m = marked[i]
            let key = MerchantSuggester.caseKey(m.row.description)
            if groups[key] == nil {
                groupOrder.append(key)
                groups[key] = ImportPlan.UnpairedGroup(id: key, description: m.row.description, rows: [], targetAccountIds: [],
                                                       otherAccountId: nil, leftOutCount: 0)
            }
            groups[key]!.rows.append(skipped(m.row))
            groups[key]!.targetAccountIds.insert(m.accountId)
            if isLoanOrProperty(m.accountId)
                || (loanOrPropertyExists && TransactionCSV.guessAccount(m.row.description).type == .loan) {
                groups[key]!.aboutALoanOrProperty = true
            }
            let other = choices.unpairedAccounts[key].flatMap { id in
                accountById[id].flatMap { $0.isArchived ? nil : id } ?? (newAccountById[id] != nil ? id : nil)
            }
            groups[key]!.otherAccountId = other
            guard let other, other != m.accountId else { groups[key]!.leftOutCount += 1; continue }
            let out = m.row.signedAmount < 0
            groupTransfers.append((Candidate(refs: [m.row.ref], date: m.row.date, amount: m.row.amount, type: .transfer,
                                             description: m.row.description, categoryPath: "",
                                             accountId: out ? m.accountId : other, toAccountId: out ? other : m.accountId,
                                             notes: m.row.notes, tags: m.row.tags, fileAccountName: m.row.accountName,
                                             format: format(of: m.row.file), unverified: unverified(m.row.file)),
                                   key, out))
        }
        // Two chosen groups that are the two sides of the same transfers (rows on X → chose Y, rows on
        // Y → chose X; e.g. sides more than 4 days apart): one-to-one, same direction and cents,
        // ≤ 7 days, closest first → ONE transfer each (the money-out row's text, the earlier date).
        var mirrored = Set<Int>()
        var edges: [(a: Int, b: Int, d: Int)] = []
        for i in groupTransfers.indices {
            for j in groupTransfers.indices where j > i {
                let x = groupTransfers[i], y = groupTransfers[j]
                guard x.group != y.group, x.out != y.out, x.candidate.accountId == y.candidate.accountId,
                      x.candidate.toAccountId == y.candidate.toAccountId,
                      ImportPlan.cents(x.candidate.amount) == ImportPlan.cents(y.candidate.amount) else { continue }
                let d = abs(dayNumber(x.candidate.date) - dayNumber(y.candidate.date))
                if d <= 7 { edges.append((i, j, d)) }
            }
        }
        for e in edges.sorted(by: { ($0.d, $0.a, $0.b) < ($1.d, $1.a, $1.b) })
        where !mirrored.contains(e.a) && !mirrored.contains(e.b) {
            mirrored.insert(e.a); mirrored.insert(e.b)
            let (outIndex, inIndex) = groupTransfers[e.a].out ? (e.a, e.b) : (e.b, e.a)
            var merged = groupTransfers[outIndex].candidate
            merged.refs = (merged.refs + groupTransfers[inIndex].candidate.refs).sorted()
            merged.date = min(merged.date, groupTransfers[inIndex].candidate.date)
            merged.unverified = merged.unverified || groupTransfers[inIndex].candidate.unverified
            candidates.append(merged)
        }
        for (i, g) in groupTransfers.enumerated() where !mirrored.contains(i) { candidates.append(g.candidate) }

        // Rows the parser flagged with a reason of their own (Guardrails B2, QIF parts vs total): flagged.
        let reasonRefs = Set(rows.filter { $0.reviewReason != nil }.map(\.ref))
        for i in candidates.indices where candidates[i].refs.contains(where: { addedAnywayRefs.contains($0) || reasonRefs.contains($0) }) {
            candidates[i].forceReview = true
        }
        candidates.sort { ($0.refs.first ?? 0) < ($1.refs.first ?? 0) }

        // IMP-24: exact duplicates as multisets; IMP-25: look-alikes, one-to-one, closest date first.
        var keep: [Candidate] = []
        for c in candidates {
            let k = savedKey(type: c.type, accountId: c.accountId, toAccountId: c.toAccountId, amount: c.amount, date: c.date,
                             description: c.description)
            if var list = savedByKey[k], !list.isEmpty {
                consumed.insert(list.removeFirst().id)
                savedByKey[k] = list
                alreadyThere.append(skipped(c))
            } else {
                keep.append(c)
            }
        }
        let lookAlikeMatches = LookAlikeMatcher.match(
            rows: keep.enumerated().compactMap { i, c in
                c.type == .transfer ? nil : (index: i, accountId: c.accountId, type: c.type, cents: ImportPlan.cents(c.amount),
                                             day: dayNumber(c.date), line: c.refs[0])
            },
            saved: saved.filter { !consumed.contains($0.id) && $0.type != .transfer }.map {
                (transaction: $0, cents: ImportPlan.cents($0.amount), day: dayNumber($0.date))
            })
        var lookAlikes: [ImportPlan.LookAlike] = markedLookAlikes
        var addAnywayIndexes = Set<Int>()
        var notAddedIndexes = Set<Int>()
        for (index, savedTx) in lookAlikeMatches {
            let c = keep[index]
            let added = choices.addAnyway.contains(c.refs[0])
            if added { addAnywayIndexes.insert(index) } else { notAddedIndexes.insert(index) }
            lookAlikes.append(ImportPlan.LookAlike(line: c.refs[0], file: skipped(c), saved: savedTx,
                                                   savedAccountName: accountById[savedTx.accountId]?.name ?? "", added: added))
        }
        lookAlikes.sort { $0.line < $1.line }
        alreadyThere.sort { $0.ref < $1.ref }

        // IMP-18 / IMP-19: one entry per distinct file category of the rows that are added.
        var categoryOrder: [String] = []
        var categoryInfo: [String: (name: String, format: ImportFormat, count: Int, income: Int)] = [:]
        for (i, c) in keep.enumerated() where !notAddedIndexes.contains(i) && c.type != .transfer {
            let k = CategoryMapper.key(c.categoryPath)
            guard !k.isEmpty else { continue }
            if categoryInfo[k] == nil {
                categoryOrder.append(k)
                categoryInfo[k] = (c.categoryPath, c.format, 0, 0)
            }
            categoryInfo[k]!.count += 1
            if c.type == .income { categoryInfo[k]!.income += 1 }
        }
        let existingCategoryIds = Set(existing.categories.map(\.id))
        var creator = CategoryCreator(existing: existing.categories)
        var resolved: [String: UUID] = [:]
        var suggestedKeys = Set<String>()
        var matchedCount = 0
        var fileCategories: [ImportFileCategory] = []
        for k in categoryOrder {
            let info = categoryInfo[k]!
            let d = CategoryMapper.defaultTarget(info.name, format: info.format, categories: existing.categories)
            fileCategories.append(ImportFileCategory(id: k, name: MerchantSuggester.collapse(info.name), rowCount: info.count,
                                                     defaultTarget: d.target, suggested: d.suggested, note: d.note,
                                                     mostlyIncome: info.income * 2 > info.count))
            let chosen = choices.categoryTargets[k]
            switch chosen ?? d.target {
            case let .existing(id):
                if existingCategoryIds.contains(id) { resolved[k] = id; matchedCount += 1 }
            case .create:
                // Bank categories are never created (IMP-18 rule 5); a mapped layout's only when the user
                // chose Create for it.
                if info.format.isMigrationSource || (chosen == .create && info.format.offersCreate) {
                    resolved[k] = creator.create(path: info.name)
                }
            case .none:
                break
            }
            if chosen == nil, d.suggested { suggestedKeys.insert(k) }
        }

        // Inserts, in file order.
        var transactions: [Transaction] = []
        var suggestedRows = 0
        var cleanedOrder: [String] = []
        var cleanedCounts: [String: Int] = [:]
        for (i, c) in keep.enumerated() where !notAddedIndexes.contains(i) {
            var categoryId: UUID?
            var suggested = false
            var name = c.description
            if c.type != .transfer {
                let readable = cleaned(c.description)
                if readable != MerchantSuggester.collapse(c.description) {
                    if cleanedCounts[c.description] == nil { cleanedOrder.append(c.description) }
                    cleanedCounts[c.description, default: 0] += 1
                }
                if cleanByFile.indices.contains(c.file) ? cleanByFile[c.file] : false { name = readable }
                let k = CategoryMapper.key(c.categoryPath)
                if !k.isEmpty {
                    categoryId = resolved[k]
                    suggested = categoryId != nil && suggestedKeys.contains(k)
                }
                // IMP-18 rule 5 (bank sources): the user's own history for the description first, then the
                // bank's category through the table (✨), then the keyword guess.
                if !c.format.isMigrationSource, categoryId == nil || suggested,
                   let mine = CategoryMapper.bankHistory(description: c.description, type: c.type, history: saved,
                                                         categories: existing.categories)
                    ?? (cleaned(c.description) == c.description ? nil
                        : CategoryMapper.bankHistory(description: cleaned(c.description), type: c.type, history: saved,
                                                     categories: existing.categories)) {
                    categoryId = mine
                    suggested = true
                }
                if categoryId == nil, !c.format.isMigrationSource,
                   let guess = CategoryMapper.bankGuess(description: c.description, type: c.type, history: saved,
                                                        categories: existing.categories) {
                    categoryId = guess
                    suggested = true
                }
            }
            if suggested { suggestedRows += 1 }
            transactions.append(Transaction(date: c.date, amount: c.amount, type: c.type, categoryId: categoryId,
                                            merchant: name, accountId: c.accountId, toAccountId: c.toAccountId,
                                            notes: c.notes, tags: c.tags,
                                            needsReview: c.unverified || addAnywayIndexes.contains(i) || c.forceReview || suggested,
                                            createdAt: now, updatedAt: now))
        }

        // Balances: new accounts (IMP-10, IMP-38) and Keep today's balance on existing ones (IMP-15).
        var delta: [UUID: Decimal] = [:]
        func signed(_ t: Transaction, for account: UUID) -> Decimal {
            switch t.type {
            case .income: return t.accountId == account ? t.amount : 0
            case .expense: return t.accountId == account ? -t.amount : 0
            case .transfer: return (t.toAccountId == account ? t.amount : 0) - (t.accountId == account ? t.amount : 0)
            }
        }
        for t in transactions {
            delta[t.accountId, default: 0] += signed(t, for: t.accountId)
            if let to = t.toAccountId, to != t.accountId { delta[to, default: 0] += signed(t, for: to) }
        }

        // IMP-38: the oldest balance row of each file account (a balances file picked with the transactions).
        var oldestBalance: [String: ImportBalanceRow] = [:]
        for b in balances {
            let k = ImportPlan.fileAccountKey(b.accountName)
            if let o = oldestBalance[k], (dayKey(o.date), o.file, o.line) <= (dayKey(b.date), b.file, b.line) { continue }
            oldestBalance[k] = b
        }

        // IMP-10a / IMP-11: the file's own balance column — the balance at the end of each day, per file
        // account: the day's last row in file order (its first when the file runs newest first). Across
        // files the first file that has the day wins.
        var endOfDay: [String: [Int: (date: Date, balance: Decimal)]] = [:]
        for f in files {
            let withBalance = f.rows.filter { $0.balanceAfter != nil }
            guard let first = withBalance.first, let last = withBalance.last else { continue }
            let descending = dayKey(first.date) > dayKey(last.date)
            var mine: [String: [Int: (date: Date, balance: Decimal)]] = [:]
            for r in withBalance {
                let k = ImportPlan.fileAccountKey(r.accountName), d = dayKey(r.date)
                if descending, mine[k]?[d] != nil { continue }
                mine[k, default: [:]][d] = (r.date, r.balanceAfter!)
            }
            for (k, days) in mine {
                for (d, value) in days where endOfDay[k]?[d] == nil { endOfDay[k, default: [:]][d] = value }
            }
        }

        var newAccounts: [ImportPlan.NewAccountLine] = []
        var createdIds = Set<UUID>()
        for (id, entry) in newAccountById.sorted(by: { $0.value.account.sortOrder < $1.value.account.sortOrder }) {
            let count = transactions.filter { $0.accountId == id || $0.toAccountId == id }.count
            // An account no inserted row uses isn't created.
            guard count > 0 else { continue }
            createdIds.insert(id)
            var account = entry.account
            var today: Decimal?
            var fromFile: ImportPlan.FileBalance?
            if account.type != .investment, let b = oldestBalance[entry.fileId] {
                // (a) the balance at the end of its day: opening = that balance − the imported rows up to that day.
                let upTo = transactions.filter { ($0.accountId == id || $0.toAccountId == id) && dayKey($0.date) <= dayKey(b.date) }
                    .reduce(Decimal(0)) { $0 + signed($1, for: id) }
                account.openingBalance = b.balance - upTo
                today = account.openingBalance + (delta[id] ?? 0)
                fromFile = ImportPlan.FileBalance(date: b.date, balance: b.balance)
            } else if account.type != .investment, let days = endOfDay[entry.fileId],
                      let oldest = days.min(by: { $0.key < $1.key }) {
                // (a) from the file's balance column: the balance at the end of its oldest day − the rows up to it.
                let upTo = transactions.filter { ($0.accountId == id || $0.toAccountId == id) && dayKey($0.date) <= oldest.key }
                    .reduce(Decimal(0)) { $0 + signed($1, for: id) }
                account.openingBalance = oldest.value.balance - upTo
                today = account.openingBalance + (delta[id] ?? 0)
                fromFile = ImportPlan.FileBalance(date: oldest.value.date, balance: oldest.value.balance, fromBalanceColumn: true)
            } else if account.type != .investment, let typed = entry.choice.balanceToday {
                // ACC-37 (N7): "What you owe" stores −owe exactly; a typed negative is a credit (+).
                let value = account.owesMoney ? -typed : typed
                today = value
                account.openingBalance = value - (delta[id] ?? 0)
            }
            newAccounts.append(ImportPlan.NewAccountLine(fileAccountId: entry.fileId, account: account, rowCount: count,
                                                         balanceToday: today, balanceFromFile: fromFile))
        }
        var unusedBalances = ImportPlan.UnusedBalances()
        for b in balances {
            let k = ImportPlan.fileAccountKey(b.accountName)
            func other() {
                unusedBalances.other += 1
                if TransactionCSV.guessAccount(b.accountName).type == .investment { unusedBalances.otherLooksLikeInvestment += 1 }
            }
            guard let id = targetIds[k] else { other(); continue }
            if let entry = newAccountById[id] {
                if !createdIds.contains(id) { other() }
                else if entry.account.type == .investment { unusedBalances.investment += 1 }
            } else if accountById[id]?.type == .investment {
                unusedBalances.investment += 1
            } else {
                unusedBalances.existing += 1
            }
        }

        var balanceLines: [ImportPlan.BalanceLine] = []
        var changes: [ImportPlan.OpeningBalanceChange] = []
        let insertedAccounts = Set(transactions.flatMap { [$0.accountId] + ($0.toAccountId.map { [$0] } ?? []) })
        let anchored = existing.anchoredAccountIds
        var anchoredLines: [ImportPlan.AnchoredLine] = []
        for id in insertedAccounts.sorted(by: { (accountById[$0]?.sortOrder ?? 0, $0.uuidString) < (accountById[$1]?.sortOrder ?? 0, $1.uuidString) }) {
            guard let account = accountById[id], account.type != .investment else { continue }
            // ACC-17 / ACC-GR-13: an account with a balance update follows it. Keep today's balance is
            // neither offered nor applied (no BalanceLine, no OpeningBalanceChange); the preview says
            // which rows don't change today's balance.
            if anchored.contains(id) {
                if let latest = ValueHistory.anchor(accountId: id, family: .balance, valuations: existing.valuations,
                                                    asOf: nil, calendar: calendar) {
                    let own = transactions.filter { $0.accountId == id || $0.toAccountId == id }
                    let before = own.filter { $0.date < latest.nextDayStart }.count
                    anchoredLines.append(ImportPlan.AnchoredLine(accountId: id, accountName: account.name,
                                                                 updateDate: latest.valuation.date, rowsBefore: before,
                                                                 rowsAfter: own.count - before))
                }
                continue
            }
            let userRows = existing.transactions.filter {
                !existing.sampleTransactionIds.contains($0.id) && ($0.accountId == id || $0.toAccountId == id)
            }
            let start = calendar.startOfDay(for: userRows.map(\.date).min() ?? account.createdAt)
            let earlier = transactions.filter { ($0.accountId == id || $0.toAccountId == id) && $0.date < start }
            guard !earlier.isEmpty else { continue }
            let earlierDelta = earlier.reduce(Decimal(0)) { $0 + signed($1, for: id) }
            let before = Balances.balance(of: account, transactions: existing.transactions, valuations: [], calendar: calendar)
            let keep = choices.keepTodaysBalance[id] ?? true
            let afterWithout = before + (delta[id] ?? 0)
            let openingAfter = keep ? account.openingBalance - earlierDelta : account.openingBalance
            balanceLines.append(ImportPlan.BalanceLine(accountId: id, accountName: account.name, before: before,
                                                       after: keep ? afterWithout - earlierDelta : afterWithout,
                                                       afterWithoutKeep: afterWithout, keep: keep,
                                                       earlierRowCount: earlier.count, openingBefore: account.openingBalance,
                                                       openingAfter: openingAfter))
            if keep, openingAfter != account.openingBalance {
                changes.append(ImportPlan.OpeningBalanceChange(accountId: id, from: account.openingBalance, to: openingAfter,
                                                               cutoff: start))
            }
        }

        // IMP-11: existing accounts next to the file's newest balance — information only (changes nothing).
        var balanceChecks: [ImportPlan.BalanceCheck] = []
        for fa in fileAccounts {
            guard let id = targetIds[fa.id], newAccountById[id] == nil, let account = accountById[id], account.type != .investment,
                  !balanceChecks.contains(where: { $0.accountId == id }),
                  let days = endOfDay[fa.id], let newest = days.max(by: { $0.key < $1.key }) else { continue }
            let opening = changes.first(where: { $0.accountId == id })?.to ?? account.openingBalance
            // A balance update on or before that day is where the app's balance starts (ACC-10): rows
            // dated on or before the update's day are inside it.
            let anchor = ValueHistory.anchor(accountId: id, family: account.valuationFamily, valuations: existing.valuations,
                                             asOf: newest.value.date, calendar: calendar)
            let from = anchor.map { dayKey($0.valuation.date) } ?? Int.min
            let saved = existing.transactions.filter { dayKey($0.date) <= newest.key && dayKey($0.date) > from }
                .reduce(Decimal(0)) { $0 + Balances.delta(of: $1, for: id) }
            let added = transactions.filter { dayKey($0.date) <= newest.key && dayKey($0.date) > from }
                .reduce(Decimal(0)) { $0 + signed($1, for: id) }
            balanceChecks.append(ImportPlan.BalanceCheck(accountId: id, accountName: account.name, date: newest.value.date,
                                                         fileBalance: newest.value.balance,
                                                         appBalance: (anchor?.valuation.value ?? opening) + saved + added))
        }

        let dated = transactions.map(\.date)
        let summary = ImportPlan.Summary(
            transactionCount: transactions.count, firstDay: dated.min(), lastDay: dated.max(),
            spending: transactions.filter { $0.type == .expense }.reduce(0) { $0 + $1.amount },
            income: transactions.filter { $0.type == .income }.reduce(0) { $0 + $1.amount },
            transferCount: transactions.filter { $0.type == .transfer }.count)

        // Created categories: the creator makes them on demand for a file category whose rows are
        // added (and a parent for a created child), so every one is used.
        let formats = files.map(\.format)
        var result = ImportPlan(format: formats.first ?? .native, formats: formats, fileAccounts: fileAccounts,
                          fileCategories: fileCategories, transactions: transactions, newAccounts: newAccounts,
                          newCategories: creator.created, matchedCategoryCount: matchedCount,
                          openingBalanceChanges: changes, balanceLines: balanceLines, alreadyThere: alreadyThere,
                          lookAlikes: lookAlikes, unpairedGroups: groupOrder.compactMap { groups[$0] },
                          unreadable: unreadable, skippedAccountRows: skippedAccountRows,
                          balanceAdjustments: balanceAdjustments, inOtherFile: inOtherFile, unusedBalances: unusedBalances,
                          warnings: warnings, flagsEveryRow: flagsOverride ?? files.contains { $0.flagsEveryRow },
                          suggestedCategoryRows: suggestedRows, summary: summary, pending: pending,
                          balanceChecks: balanceChecks, anchoredLines: anchoredLines, excluded: excluded,
                          excludedAdded: excludedAdded)
        result.cleansNames = cleanByFile.contains(true)
        result.cleanedNames = cleanedOrder.map {
            ImportPlan.CleanedName(original: $0, cleaned: cleaned($0), rowCount: cleanedCounts[$0] ?? 0)
        }
        return result
    }

    /// IMP-24 key: account, day, type, amount to the cent, normalised description; transfers:
    /// from-account, to-account (ordered), amount to the cent, day.
    func key(type: TransactionType, accountId: UUID, toAccountId: UUID?, amount: Decimal, date: Date, description: String) -> String {
        let cents = "\(ImportPlan.cents(amount))"
        if type == .transfer {
            return "t|\(accountId)|\(toAccountId?.uuidString ?? "")|\(cents)|\(dayKey(date))"
        }
        return "\(type.rawValue)|\(accountId)|\(dayKey(date))|\(cents)|\(MerchantSuggester.caseKey(description))"
    }
}

/// IMP-18 rule (4): creates a file's category once — as a child under its parent when the file gives
/// one (the user's uniquely named top-level parent, else a created one). A created child takes its
/// parent's symbol and colour; a created top-level category the default tag / grey.
struct CategoryCreator {
    let existing: [Category]
    private(set) var created: [Category] = []

    init(existing: [Category]) { self.existing = existing }

    mutating func create(path: String) -> UUID? {
        guard let l = CategoryMapper.levels(path) else { return nil }
        guard let parentName = l.parent else { return topLevel(l.name).id }
        let parents = existing.filter { $0.isParent && CategoryMapper.fold($0.name) == CategoryMapper.fold(parentName) }
        let parent = parents.count == 1 ? parents[0] : topLevel(parentName)
        if let c = created.first(where: { $0.parentId == parent.id && CategoryMapper.fold($0.name) == CategoryMapper.fold(l.name) }) {
            return c.id
        }
        let siblings = (existing + created).filter { $0.parentId == parent.id }.count
        let child = Category(name: l.name, parentId: parent.id, symbolName: parent.symbolName, colorHex: parent.colorHex,
                             sortOrder: siblings)
        created.append(child)
        return child.id
    }

    private mutating func topLevel(_ name: String) -> Category {
        if let c = created.first(where: { $0.isParent && CategoryMapper.fold($0.name) == CategoryMapper.fold(name) }) { return c }
        let c = Category(name: name, parentId: nil, sortOrder: (existing + created).filter(\.isParent).count)
        created.append(c)
        return c
    }
}

// MARK: - Transfer pairing (IMP-21)

public enum TransferMatcher {
    /// Pairs of indexes into `rows`: opposite signs, equal amount to the cent, different accounts,
    /// at most `maxDays` apart; closest first. Rows with the same account, day and amount are
    /// interchangeable (identical same-day transfers): they pair in file order. A row with two
    /// equally good partners that are NOT interchangeable stays unpaired (and so do those partners
    /// at that distance) — never one picked.
    public static func pair(_ rows: [(signed: Decimal, day: Int, accountId: UUID)], maxDays: Int = 4) -> [(Int, Int)] {
        struct Class: Hashable { var out: Bool; var cents: Decimal; var day: Int; var accountId: UUID }
        var members: [Class: [Int]] = [:]
        var order: [Class] = []
        for (i, r) in rows.enumerated() where r.signed != 0 {
            let c = Class(out: r.signed < 0, cents: ImportPlan.cents(abs(r.signed)), day: r.day, accountId: r.accountId)
            if members[c] == nil { order.append(c) }
            members[c, default: []].append(i)
        }
        var left = members                                   // unpaired members per class, file order
        var dead = Set<Class>()
        var result: [(Int, Int)] = []
        let outs = order.filter(\.out), ins = order.filter { !$0.out }
        for distance in 0...maxDays {
            var edges: [(Class, Class)] = []
            var degree: [Class: Int] = [:]
            for o in outs where !dead.contains(o) && !(left[o] ?? []).isEmpty {
                for n in ins where !dead.contains(n) && !(left[n] ?? []).isEmpty {
                    guard o.cents == n.cents, o.accountId != n.accountId, abs(o.day - n.day) == distance else { continue }
                    edges.append((o, n))
                    degree[o, default: 0] += 1
                    degree[n, default: 0] += 1
                }
            }
            for (o, n) in edges where degree[o] == 1 && degree[n] == 1 {
                let k = min(left[o]!.count, left[n]!.count)
                for t in 0..<k { result.append((left[o]![t], left[n]![t])) }
                left[o]!.removeFirst(k)
                left[n]!.removeFirst(k)
            }
            for (c, d) in degree where d > 1 { dead.insert(c) }
        }
        return result.sorted { min($0.0, $0.1) < min($1.0, $1.1) }
    }
}

// MARK: - Look-alikes (IMP-25)

enum LookAlikeMatcher {
    /// (row index, saved transaction): same account and type, amount to the cent, ≤ 3 days apart;
    /// one-to-one; closest date first, then file order, then the saved row's date and id.
    static func match(rows: [(index: Int, accountId: UUID, type: TransactionType, cents: Decimal, day: Int, line: Int)],
                      saved: [(transaction: Transaction, cents: Decimal, day: Int)], maxDays: Int = 3) -> [(Int, Transaction)] {
        struct Edge { var row: Int; var line: Int; var saved: Int; var distance: Int; var savedDay: Int; var savedId: String }
        var savedByKey: [String: [Int]] = [:]
        for (i, s) in saved.enumerated() {
            savedByKey["\(s.transaction.accountId)|\(s.transaction.type.rawValue)|\(s.cents)", default: []].append(i)
        }
        var edges: [Edge] = []
        for (ri, r) in rows.enumerated() {
            for si in savedByKey["\(r.accountId)|\(r.type.rawValue)|\(r.cents)"] ?? [] {
                let distance = abs(saved[si].day - r.day)
                guard distance <= maxDays else { continue }
                edges.append(Edge(row: ri, line: r.line, saved: si, distance: distance, savedDay: saved[si].day,
                                  savedId: saved[si].transaction.id.uuidString))
            }
        }
        edges.sort { ($0.distance, $0.line, $0.savedDay, $0.savedId) < ($1.distance, $1.line, $1.savedDay, $1.savedId) }
        var usedRows = Set<Int>(), usedSaved = Set<Int>()
        var result: [(Int, Transaction)] = []
        for e in edges where !usedRows.contains(e.row) && !usedSaved.contains(e.saved) {
            usedRows.insert(e.row); usedSaved.insert(e.saved)
            result.append((rows[e.row].index, saved[e.saved].transaction))
        }
        return result
    }
}
