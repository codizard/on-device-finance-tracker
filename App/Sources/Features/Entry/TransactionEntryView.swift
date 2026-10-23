import SwiftUI
import SwiftData
import FinanceCore

/// New / edit transaction form. Presented as a sheet (RootView's Add tab, list/detail screens), so it
/// owns its NavigationStack.
///
/// Fast path (spec "low friction"): the amount field is focused on appear -> type the amount ->
/// tap a merchant chip (pre-fills that merchant's last category + account) -> Save.
/// Receipt path: "Scan Receipt" (the row right under the amount) -> photo -> every field the user
/// hasn't touched is filled from the receipt -> Save. Save (nav bar) is the only commit button; the
/// keyboard is dismissed by scrolling, so there is no separate keyboard "Done".
///
/// Inits:
/// - `TransactionEntryView()`                         new transaction with defaults
/// - `TransactionEntryView(startsWithScan: true)`     new transaction, receipt capture opens at once
///                                                    (Dashboard "Scan Receipt"); cancelling that
///                                                    first scan closes the form
/// - `TransactionEntryView(editing: record)`          edit an existing record in place
/// - `TransactionEntryView(prefill: EntryPrefill)`    new transaction pre-filled
///
/// Receipts: the receipt row's scan / replace / remove run `ReceiptCaptureView(onCaptured:)`.
/// Which fields a receipt fills is `FinanceCore.ReceiptAutofill`: fields the user typed or picked
/// (`edited`) are never overwritten. When editing a saved transaction nothing is filled silently;
/// the row offers "Use Receipt Values" instead. Image files created while this form is open
/// (including `prefill.receipt`) are owned by it: deleted on Cancel, or on Save when no longer
/// attached. A replaced/removed original receipt file is deleted only after a successful save.
///
/// No business math here: validation is `FinanceCore.Validation`, merchant history is
/// `FinanceCore.MerchantSuggester`, receipt merging is `FinanceCore.ReceiptAutofill`.
///
/// `@MainActor`: `receiptSection` creates `ReceiptThumbnail`, a main-actor view (calling its init
/// from a nonisolated helper is a compile error on the iOS 17 SDK).
@MainActor
struct TransactionEntryView: View {
    enum Field: Hashable {
        case amount, merchant, notes, tags
    }

    private static let merchantRowID = "entry.merchantRow"

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Query(sort: [SortDescriptor(\AccountRecord.sortOrder), SortDescriptor(\AccountRecord.name)])
    private var accounts: [AccountRecord]

    @Query(sort: [SortDescriptor(\CategoryRecord.sortOrder), SortDescriptor(\CategoryRecord.name)])
    private var categories: [CategoryRecord]

    /// Merchant history for autocomplete.
    @Query private var transactions: [TransactionRecord]
    @Query private var settingsRows: [AppSettingsRecord]

    /// nil = creating a new transaction.
    private let editing: TransactionRecord?
    /// Receipt file name stored on the edited record when the form opened.

    @State private var amountText: String
    @State private var type: TransactionType
    @State private var merchant: String
    @State private var categoryId: UUID?
    @State private var accountId: UUID?
    @State private var toAccountId: UUID?
    @State private var date: Date
    @State private var notes: String
    @State private var tagsText: String
    @State private var errorMessage: String?
    @State private var didApplyDefaults = false
    /// The receipt to save with the transaction (nil = none).
    @State private var receipt: ReceiptAttachment?
    /// Receipt image files created during this form session (not yet referenced by a saved record).
    /// Which receipt images this form may delete (`FinanceCore.ReceiptFileOwnership`, GR-7).
    @State private var receiptFiles: ReceiptFileOwnership
    @State private var isCapturingReceipt: Bool
    /// Fields the user set by hand in this session; a receipt never overwrites them.
    @State private var edited: Set<ReceiptAutofill.Field> = []
    /// What the current receipt filled, and the form values before any receipt did. Lets Replace
    /// and Remove undo the old receipt's fills (`ReceiptAutofill.revert`). A field the user edits
    /// afterwards drops out of `filled`: it is theirs now, and the caption stops claiming it.
    @State private var receiptFill: ReceiptAutofill.Previous?
    /// The delayed amount focus on open; cancelled when a scan starts so the keyboard can't pop up
    /// over the capture flow.
    @State private var pendingAmountFocus: Task<Void, Never>?
    /// The Dashboard's initial capture has been closed once (later scans never close the form).
    @State private var didHandleInitialScan = false
    /// The category is a guess (typed-merchant suggestion or a receipt's keyword guess): shown with a
    /// sparkle.
    @State private var categoryIsSuggestion = false
    /// The category came from typing the merchant, so further typing may replace it. A pick, a chip
    /// or a receipt fill is never replaced by typing (even when it is a guess).
    @State private var categoryFollowsMerchant = false
    /// Both flags before the first receipt filled the form, restored when its fills are undone
    /// (Remove / Replace), so a typed suggestion stays a typed suggestion.
    @State private var baselineCategoryFlags = (isSuggestion: false, followsMerchant: false)
    /// Editing: the attached receipt's category is a keyword guess (applied by "Use Receipt Values").
    @State private var receiptValuesCategoryIsGuess = false
    /// Categories mapped to FinanceCore values for suggestions (typing runs this per keystroke).
    @State private var categoryCache = RenderCache<Int, [FinanceCore.Category]>()
    /// Something the user typed or changed that `edited` doesn't track (notes, tags, type, the
    /// transfer's "To"). Only guards against a swipe-down discarding it; never used by autofill.
    @State private var hasOtherInput = false
    /// Editing only: what the attached receipt says, offered via "Use Receipt Values".
    @State private var receiptValues: ReceiptAutofill.Values?
    /// Dashboard "Scan Receipt": the sheet starts on the capture; cancelling that first one closes it.
    private let startsWithScan: Bool

    @FocusState private var focus: Field?

    /// The big amount field follows Dynamic Type from these default point sizes.
    @ScaledMetric(relativeTo: .largeTitle) private var amountFontSize: CGFloat = 48
    @ScaledMetric(relativeTo: .largeTitle) private var currencySymbolFontSize: CGFloat = 36

    /// Transaction history mapped to FinanceCore values for the merchant chips. Re-mapped only when
    /// the data changes, not on every keystroke (each keystroke re-renders this form).
    @State private var historyCache = RenderCache<Int, [FinanceCore.Transaction]>()

    init(editing record: TransactionRecord? = nil, prefill: EntryPrefill? = nil, startsWithScan: Bool = false) {
        self.editing = record
        self.startsWithScan = startsWithScan && record == nil
        // The Dashboard's scan opens on the capture itself (no form flashing first).
        _isCapturingReceipt = State(initialValue: startsWithScan && record == nil)
        _receipt = State(initialValue: prefill?.receipt ?? record?.receipt)
        _receiptFiles = State(initialValue: ReceiptFileOwnership(original: record?.receiptFileName,
                                                                 created: Set(prefill?.receipt.map { [$0.fileName] } ?? [])))
        if let record {
            _amountText = State(initialValue: Money.editingText(for: prefill?.amount ?? record.amount))
            _type = State(initialValue: record.transactionType)
            _merchant = State(initialValue: prefill?.merchant ?? record.merchant)
            _categoryId = State(initialValue: prefill?.categoryId ?? record.categoryId)
            _accountId = State(initialValue: prefill?.accountId ?? record.accountId)
            _toAccountId = State(initialValue: record.toAccountId)
            _date = State(initialValue: prefill?.date ?? record.date)
            _notes = State(initialValue: record.notes)
            _tagsText = State(initialValue: record.tags.joined(separator: ", "))
        } else {
            _amountText = State(initialValue: Money.editingText(for: prefill?.amount))
            _type = State(initialValue: .expense)
            _merchant = State(initialValue: prefill?.merchant ?? "")
            _categoryId = State(initialValue: prefill?.categoryId)
            // nil here is replaced by the last-used / first account in `applyDefaultsIfNeeded()`.
            _accountId = State(initialValue: prefill?.accountId)
            _toAccountId = State(initialValue: nil)
            _date = State(initialValue: prefill?.date ?? Date())
            _notes = State(initialValue: "")
            _tagsText = State(initialValue: "")
        }
    }

    // MARK: Derived values

    private var isEditing: Bool { editing != nil }

    private var currencyCode: String {
        settingsRows.first?.currencyCode ?? Money.defaultCurrencyCode
    }

    private var parsedAmount: Decimal? { Money.parse(amountText) }

    private var activeAccountIds: Set<UUID> {
        Set(accounts.filter { !$0.isArchived }.map(\.id))
    }

    private var activeCategoryIds: Set<UUID> {
        Set(categories.filter { !$0.isArchived }.map(\.id))
    }

    /// Non-archived accounts, plus whichever archived account an edited transaction already uses
    /// (so the picker can still show the current value).
    private var accountOptions: [AccountRecord] {
        accounts.filter { !$0.isArchived || $0.id == accountId || $0.id == toAccountId }
    }

    private var toAccountOptions: [AccountRecord] {
        accountOptions.filter { $0.id != accountId }
    }

    private var selectedCategory: CategoryRecord? {
        guard let categoryId else { return nil }
        return categories.first(where: { $0.id == categoryId })
    }

    /// Last-used account if it still exists and is active, else the first active account.
    private var defaultAccountId: UUID? {
        let active = accounts.filter { !$0.isArchived }
        if let last = settingsRows.first?.lastUsedAccountId, active.contains(where: { $0.id == last }) {
            return last
        }
        return active.first?.id
    }

    private var currencySymbol: String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = .current
        formatter.currencyCode = currencyCode
        return formatter.currencySymbol ?? currencyCode
    }

    // MARK: Body

    /// One sheet (user feedback: the Dashboard's Scan Receipt opened two windows, the form and the
    /// capture over it). While capturing, the capture IS the sheet's content; then the same sheet
    /// shows the filled form. The form's state lives here, so typed values survive the capture.
    var body: some View {
        Group {
            if isCapturingReceipt {
                ReceiptCaptureView(onCaptured: { applyCapturedReceipt($0) }, onClose: captureClosed)
                    .transition(.opacity)
            } else {
                formBody
                    .transition(.opacity)
            }
        }
        .onAppear { applyDefaultsIfNeeded() }
        .onChange(of: isCapturingReceipt) { _, _ in
            // The sheet's whole content changed: VoiceOver starts on the new screen (a presented sheet
            // did this by itself).
            AccessibilityNotification.ScreenChanged(nil).post()
        }
        // A swipe-down would skip Cancel's cleanup and orphan a newly captured image (also one still
        // being read and saved while the capture shows), and would throw away what the user typed
        // without asking. While capturing, or once there is anything to lose, Cancel is the way out.
        .interactiveDismissDisabled(isCapturingReceipt || receiptFiles.hasUnsavedImages || !edited.isEmpty
                                    || hasOtherInput)
    }

    @ViewBuilder
    private var formBody: some View {
        // Mapped once per data change; used for merchant chips.
        let history = historyCache.value(for: DataSignature.transactions(transactions)) { transactions.toDomain() }
        let suggestions = merchantSuggestions(history: history)
        // New entries only: a saved transaction is always in its own history.
        let duplicate = isEditing ? nil : duplicates(history: history).first

        NavigationStack {
            // Typing a merchant scrolls its section to the top so the merchant chips and the
            // suggested category show above the keyboard instead of under it.
            ScrollViewReader { proxy in
                Form {
                    amountSection
                    receiptSection
                    merchantSection(suggestions: suggestions, history: history, duplicate: duplicate)
                    classificationSection
                    detailsSection
                    if let errorMessage {
                        Section {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.negative)
                        }
                    }
                }
                // VoiceOver: say it once when it appears (e.g. right after a scan).
                .onChange(of: duplicate?.id) { old, new in
                    guard old == nil, let duplicate else { return }
                    AccessibilityNotification.Announcement(alreadySavedText(duplicate) + ".").post()
                }
                .onChange(of: focus) { _, field in
                    guard field == .merchant else { return }
                    withAnimation { proxy.scrollTo(Self.merchantRowID, anchor: .top) }
                }
                // Tapping the merchant while the keyboard is down: the form still fits when focus
                // changes, so that scroll does nothing. Scroll again once the keyboard is up.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    guard focus == .merchant else { return }
                    withAnimation { proxy.scrollTo(Self.merchantRowID, anchor: .top) }
                }
            }
            .navigationTitle(isEditing ? "Edit Transaction" : "New Transaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(parsedAmount == nil)
                        .accessibilityIdentifier("entry.save")
                }
            }
            // The decimal pad has no return key: a scroll or the keyboard bar's hide button puts it
            // away. The hide button is an icon, not "Done": it commits nothing (Save does).
            .scrollDismissesKeyboard(.interactively)
            // Our own bar above the keyboard rather than `ToolbarItem(placement: .keyboard)`: every
            // keyboard toolbar logs SwiftUI "Invalid frame dimension" on iOS 18, which crashed
            // XCTest's log hook in UI runs. The bottom safe area follows the keyboard.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if focus != nil { keyboardBar(duplicate: duplicate) }
            }
            .onChange(of: notes) { _, _ in hasOtherInput = true }
            .onChange(of: tagsText) { _, _ in hasOtherInput = true }
            .onChange(of: toAccountId) { _, _ in hasOtherInput = true }
            .onChange(of: type) { _, _ in
                hasOtherInput = true
                // Suggestions depend on the type (expense keyword guesses, the income default), so
                // re-check a suggestion or an empty new category: Income fills Salary even before a
                // merchant is typed; back to Expense removes it; Expense → Transfer → Expense re-suggests.
                if categoryFollowsMerchant || (!isEditing && categoryId == nil) {
                    suggestCategory(history: history)
                }
            }
        }
    }

    // MARK: Keyboard bar

    private func keyboardBar(duplicate: FinanceCore.Transaction?) -> some View {
        // With the keyboard up the full warning can sit under it (typing the amount); this short
        // note stays visible. Not while typing the merchant: the full line is in view then.
        let note = focus != .merchant ? duplicate : nil
        return VStack(alignment: .leading, spacing: 0) {
            // Accessibility text sizes: the note gets its own line (it would be cut off next to
            // the buttons).
            if let note, dynamicTypeSize.isAccessibilitySize {
                duplicateBarNote(note, lineLimit: nil)
                    .padding(.top, 6)
            }
            HStack {
                // The decimal pad has no return key: "Next" goes on to the merchant (on small phones
                // the merchant field is under the keyboard). Navigation, not a commit. Text, not an
                // icon: a chevron next to the hide-keyboard icon reads as "put away".
                if focus == .amount {
                    Button("Next") {
                        focus = .merchant
                    }
                    .accessibilityLabel("Next: Merchant")
                    .accessibilityIdentifier("entry.nextField")
                }
                Spacer()
                if let note, !dynamicTypeSize.isAccessibilitySize {
                    duplicateBarNote(note, lineLimit: 1)
                }
                Button {
                    focus = nil
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Hide Keyboard")
                .accessibilityIdentifier("entry.hideKeyboard")
            }
        }
        .padding(.horizontal)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func duplicateBarNote(_ duplicate: FinanceCore.Transaction, lineLimit: Int?) -> some View {
        Label {
            Text(alreadySavedText(duplicate))
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
        }
        .font(.footnote)
        .lineLimit(lineLimit)
        .minimumScaleFactor(lineLimit == nil ? 1 : 0.8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("entry.duplicateBarNote")
    }

    // MARK: Sections

    private var amountSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(currencySymbol)
                    .font(.system(size: currencySymbolFontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("0", text: userBinding($amountText, .amount))
                    .keyboardType(.decimalPad)
                    .font(.system(size: amountFontSize, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .focused($focus, equals: .amount)
                    .accessibilityLabel("Amount")
                    .accessibilityValue(parsedAmount.map { Money.format($0, currencyCode: currencyCode) } ?? "Empty")
                    .accessibilityIdentifier("entry.amount")
            }
            .padding(.vertical, 4)

            Picker("Type", selection: $type) {
                ForEach(TransactionTypeStyle.order, id: \.self) { option in
                    Text(TransactionTypeStyle.label(for: option)).tag(option)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func merchantSection(suggestions: [MerchantSuggestion], history: [FinanceCore.Transaction],
                                 duplicate: FinanceCore.Transaction?) -> some View {
        Section {
            // Only the user's typing suggests a category (not the app's own writes: receipt fill,
            // revert, chips), so nothing is suggested that the user didn't cause.
            TextField(type == .transfer ? "Description (optional)" : "Merchant",
                      text: userBinding($merchant, .merchant) { suggestCategory(history: history) })
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($focus, equals: .merchant)
                .accessibilityIdentifier("entry.merchant")
                .id(Self.merchantRowID)

            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.merchant) { suggestion in
                            Button {
                                pick(suggestion, history: history)
                            } label: {
                                Text(suggestion.merchant)
                                    .lineLimit(1)
                            }
                            // An explicit style keeps each chip its own tap target inside a Form row
                            // (with the default style a row tap would trigger every button in it).
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .accessibilityHint("Fills in the merchant and its last category and account")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            // While typing: the guess under the merchant and its chips (the keyboard covers the
            // category row; below the chips so the chips don't jump when it appears). Afterwards
            // the category row marks it with a sparkle. Change it in that row.
            if focus == .merchant, categoryFollowsMerchant, let selectedCategory, type != .transfer {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        CategoryIcon(category: selectedCategory, size: 20)
                        Text(selectedCategory.name)
                        Spacer()
                        Text("Suggested category")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // Large Dynamic Type: stack instead of truncating.
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Suggested category")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            CategoryIcon(category: selectedCategory, size: 20)
                            Text(selectedCategory.name)
                        }
                    }
                }
                .font(.subheadline)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Suggested category: \(selectedCategory.name)")
                .accessibilityHint("Change it in the Category row")
                .accessibilityIdentifier("entry.suggestedCategory")
            }
            // New entries only: the same receipt scanned twice, or a paycheck recurring already
            // created. It only informs; Save still saves.
            if let duplicate {
                Label {
                    Text(alreadySavedText(duplicate) + Self.duplicateAccountSuffix(duplicate, accounts: accounts)
                         + ". Save only if this is another one.")
                        .font(.subheadline)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(Theme.warning)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("entry.duplicateWarning")
            }
        }
    }

    /// "Already saved on Oct 4" (the year too when it isn't this year). The amount and merchant are
    /// the fields right above it.
    private func alreadySavedText(_ duplicate: FinanceCore.Transaction) -> String {
        let sameYear = Calendar.current.isDate(duplicate.date, equalTo: Date(), toGranularity: .year)
        let style = sameYear ? Date.FormatStyle.dateTime.month(.abbreviated).day()
                             : Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        return "Already saved on \(duplicate.date.formatted(style))"
    }

    /// " in Sam's Visa": where to find it (it may be under another person's filter).
    private static func duplicateAccountSuffix(_ duplicate: FinanceCore.Transaction, accounts: [AccountRecord]) -> String {
        accounts.first { $0.id == duplicate.accountId }.map { " in \($0.name)" } ?? ""
    }

    /// Saved transactions that look like this one (`FinanceCore.DuplicateFinder`).
    private func duplicates(history: [FinanceCore.Transaction]) -> [FinanceCore.Transaction] {
        guard let amount = parsedAmount else { return [] }
        return DuplicateFinder.matches(amount: amount, merchant: merchant, date: date, type: type,
                                       in: history, calendar: .current)
    }

    /// Category (not for transfers) and account(s) in one group: the "what" and the "from where".
    private var classificationSection: some View {
        Section {
            if type != .transfer {
                categoryRow
            }
            accountRows
        }
    }

    private var categoryRow: some View {
        NavigationLink {
            EntryCategoryPicker(selection: userBinding($categoryId, .category), categories: categories,
                                type: type, history: historyCache.value(for: DataSignature.transactions(transactions)) { transactions.toDomain() })
        } label: {
            HStack(spacing: 12) {
                Text("Category")
                Spacer()
                if let selectedCategory {
                    if categoryIsSuggestion {
                        Image(systemName: "sparkles")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Suggested")
                    }
                    CategoryIcon(category: selectedCategory, size: 24)
                    Text(selectedCategory.name)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Uncategorized")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("entry.category")
    }

    @ViewBuilder
    private var accountRows: some View {
        if accountOptions.isEmpty {
            Text("Add an account first (More → Accounts).")
                .foregroundStyle(.secondary)
        } else {
            Picker(type == .transfer ? "From" : "Account", selection: userBinding($accountId, .account)) {
                if accountId == nil {
                    Text("Choose…").tag(nil as UUID?)
                }
                ForEach(accountOptions) { account in
                    Text(account.name).tag(account.id as UUID?)
                }
            }
            if type == .transfer {
                Picker("To", selection: $toAccountId) {
                    Text("Choose…").tag(nil as UUID?)
                    ForEach(toAccountOptions) { account in
                        Text(account.name).tag(account.id as UUID?)
                    }
                }
            }
        }
    }

    private var detailsSection: some View {
        Section {
            DatePicker("Date", selection: userBinding($date, .date), displayedComponents: .date)
            TextField("Notes", text: $notes, axis: .vertical)
                .lineLimit(1...4)
                .focused($focus, equals: .notes)
            TextField("Tags (comma separated)", text: $tagsText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focus, equals: .tags)
        }
    }

    /// Right under the amount, so it is reachable with the keyboard up: one tap to scan.
    private var receiptSection: some View {
        Section {
            if let receipt {
                HStack(spacing: 12) {
                    HStack(spacing: 12) {
                        ReceiptThumbnail(fileName: receipt.fileName, size: CGSize(width: 40, height: 52))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Receipt attached")
                            if let caption = receiptCaption {
                                Text(caption)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    // Thumbnail + text read as one element; the options menu stays its own control.
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("entry.receipt")
                    Spacer()
                    Menu {
                        Button {
                            startCapture()
                        } label: {
                            Label("Replace Receipt", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Button(role: .destructive) {
                            removeReceipt()
                        } label: {
                            Label("Remove Receipt", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Receipt options")
                    .accessibilityIdentifier("entry.receiptOptions")
                }
                if !receiptDifferences.isEmpty {
                    Button {
                        useReceiptValues()
                    } label: {
                        Label("Use Receipt Values (\(ReceiptAutofill.describe(receiptDifferences)))",
                              systemImage: "wand.and.stars")
                    }
                    .accessibilityIdentifier("entry.useReceiptValues")
                }
            } else {
                Button {
                    startCapture()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.viewfinder")
                            .font(.title3)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Scan Receipt")
                            // Plain secondary (not the tint's): readable contrast under a tinted title.
                            Text(isEditing ? "Attach a photo, then choose which values to use"
                                           : "Fills in the amount, merchant, date and category")
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                }
                .accessibilityIdentifier("entry.scanReceipt")
            }
        }
    }

    /// "Filled amount, merchant and date. Check before saving." after a scan.
    private var receiptCaption: String? {
        guard let filled = receiptFill?.filled, !filled.isEmpty else { return nil }
        return "Filled \(ReceiptAutofill.describe(filled)) from the receipt. Check before saving."
    }

    private var currentValues: ReceiptAutofill.Values {
        ReceiptAutofill.Values(amount: parsedAmount, merchant: merchant, date: date,
                               categoryId: categoryId, accountId: accountId)
    }

    /// Editing only: receipt fields that differ from the form (empty once used or when equal).
    private var receiptDifferences: Set<ReceiptAutofill.Field> {
        guard let receiptValues else { return [] }
        return ReceiptAutofill.differences(receiptValues, from: currentValues, allowsCategory: type != .transfer,
                                           calendar: .current)
    }

    // MARK: Receipt capture

    /// Takes ownership of the captured image and fills the form (`ReceiptAutofill`): a new
    /// transaction takes every receipt value the user hasn't set by hand; an edited transaction only
    /// gets the attachment, and its values are offered through "Use Receipt Values".
    private func applyCapturedReceipt(_ prefill: EntryPrefill) {
        guard let captured = prefill.receipt else { return }
        receiptFiles.captured(captured.fileName)
        receipt = captured
        let scanned = ReceiptAutofill.Values(amount: prefill.amount, merchant: prefill.merchant, date: prefill.date,
                                             categoryId: prefill.categoryId, accountId: prefill.accountId)
        receiptValuesCategoryIsGuess = prefill.categoryIsGuess
        if isEditing {
            // A new receipt replaces an earlier one the user applied: undo that one's values first,
            // so the offer (and the caption) are about this receipt only.
            if let receiptFill {
                show(ReceiptAutofill.revert(currentValues, previous: receiptFill, edited: edited))
            }
            receiptFill = nil
            receiptValues = scanned
        } else {
            receiptValues = nil
            fill(from: scanned, keeping: edited, categoryIsGuess: prefill.categoryIsGuess)
        }
        // The form is now mostly complete: show it, not the keyboard.
        focus = nil
    }

    /// "Use Receipt Values": the user asked for it, so nothing is kept.
    private func useReceiptValues() {
        guard let receiptValues else { return }
        fill(from: receiptValues, keeping: [], categoryIsGuess: receiptValuesCategoryIsGuess)
        self.receiptValues = nil
    }

    /// Applies a receipt. A previous receipt's fills are undone first, so a replaced receipt never
    /// leaves its category or account behind.
    private func fill(from scanned: ReceiptAutofill.Values, keeping keep: Set<ReceiptAutofill.Field>,
                      categoryIsGuess: Bool) {
        if receiptFill == nil {
            baselineCategoryFlags = (categoryIsSuggestion, categoryFollowsMerchant)
        }
        let baseline = receiptFill?.baseline ?? currentValues
        let result = ReceiptAutofill.apply(scanned, to: currentValues, edited: keep, previous: receiptFill,
                                           allowsCategory: type != .transfer, calendar: .current)
        show(result.values)
        if result.filled.contains(.category) {
            categoryIsSuggestion = categoryIsGuess          // a keyword guess shows its sparkle
            categoryFollowsMerchant = false                 // but typing never replaces a receipt's value
        } else if categoryId == baseline.categoryId {
            (categoryIsSuggestion, categoryFollowsMerchant) = baselineCategoryFlags
        }
        receiptFill = ReceiptAutofill.Previous(baseline: baseline, filled: result.filled)
    }

    /// Writes merged values into the form fields.
    private func show(_ values: ReceiptAutofill.Values) {
        if values.amount != parsedAmount { amountText = Money.editingText(for: values.amount) }
        if (values.merchant ?? "") != merchant { merchant = values.merchant ?? "" }
        if let day = values.date { date = day }
        if values.categoryId != categoryId {
            categoryIsSuggestion = false
            categoryFollowsMerchant = false
        }
        categoryId = values.categoryId
        accountId = values.accountId
        // A transfer can't go to the account it comes from (the receipt may have picked it).
        if type == .transfer, accountId != nil, accountId == toAccountId {
            toAccountId = nil
        }
    }

    /// "Remove Receipt": the photo goes, and so do the values it filled (unless edited since) —
    /// removing a receipt usually means it was the wrong one.
    private func removeReceipt() {
        if let receiptFill {
            show(ReceiptAutofill.revert(currentValues, previous: receiptFill, edited: edited))
            if categoryId == receiptFill.baseline.categoryId {
                (categoryIsSuggestion, categoryFollowsMerchant) = baselineCategoryFlags
            }
        }
        receipt = nil
        receiptValues = nil
        receiptFill = nil
    }

    private func startCapture() {
        pendingAmountFocus?.cancel()
        focus = nil
        withAnimation { isCapturingReceipt = true }
    }

    /// The capture is done (Cancel, or a photo read). The Dashboard's initial capture: backing out of
    /// it means "never mind" and closes the sheet straight from the capture — the form is never shown
    /// (decided before the swap, or the empty form slid down with the sheet). Otherwise the form comes
    /// back; after a scan the keyboard stays down so the filled form is visible (focus is cleared once
    /// more after the swap, as UIKit may restore the previous first responder).
    private func captureClosed() {
        if startsWithScan, !didHandleInitialScan {
            didHandleInitialScan = true
            if receipt == nil, parsedAmount == nil, edited.isEmpty {
                dismiss()
                return
            }
        }
        withAnimation { isCapturingReceipt = false }
        if receiptFill != nil || receiptValues != nil {
            focus = nil
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 300_000_000)
                focus = nil
            }
        }
    }

    /// A binding that records the field as user-edited when the user changes its value. Writes of an
    /// unchanged value don't count: a TextField writes its text back when it gains focus.
    private func userBinding<Value: Equatable>(_ binding: Binding<Value>, _ field: ReceiptAutofill.Field,
                                               afterChange: (() -> Void)? = nil) -> Binding<Value> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                guard newValue != binding.wrappedValue else { return }
                binding.wrappedValue = newValue
                edited.insert(field)
                receiptFill?.filled.remove(field)
                if field == .category {
                    categoryIsSuggestion = false
                    categoryFollowsMerchant = false
                }
                afterChange?()
            }
        )
    }

    private func cancel() {
        // Only images captured in this session; never one a saved record uses.
        if let referenced = ReceiptStore.referencedFileNames(in: modelContext) {
            ReceiptStore.deleteUnreferenced(receiptFiles.toDeleteOnCancel(referenced: referenced), in: modelContext)
        }
        receiptFiles.settled()
        dismiss()
    }

    /// After a successful save: images this form created that the record doesn't keep, and the
    /// edited record's original if it was replaced or removed — unless a saved record still uses it.
    private func cleanUpReceiptFiles() {
        if let referenced = ReceiptStore.referencedFileNames(in: modelContext) {
            ReceiptStore.deleteUnreferenced(receiptFiles.toDeleteAfterSave(kept: receipt?.fileName, referenced: referenced),
                                            in: modelContext)
        }
        receiptFiles.settled()
    }

    // MARK: Category suggestion

    /// As the merchant is typed or the type changes (`CategorySuggester`: that merchant's history,
    /// else for expenses a keyword guess, for new incomes the income default). Only fills an empty
    /// category or replaces an earlier suggestion; no suggestion clears an earlier one.
    private func suggestCategory(history: [FinanceCore.Transaction]) {
        guard !edited.contains(.category), categoryId == nil || categoryFollowsMerchant else { return }
        let domainCategories = categoryCache.value(for: DataSignature.categories(categories)) { categories.toDomain() }
        let suggestion = CategorySuggester.suggest(merchant: merchant, type: type, history: history,
                                                   categories: domainCategories, allowsIncomeDefault: !isEditing)
        categoryId = suggestion?.categoryId
        categoryIsSuggestion = suggestion != nil
        categoryFollowsMerchant = suggestion != nil
    }

    // MARK: Merchant autocomplete

    private func merchantSuggestions(history: [FinanceCore.Transaction]) -> [MerchantSuggestion] {
        let prefix = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = MerchantSuggester.suggestions(prefix: prefix, transactions: history, limit: 6)
        // Hide the chip row once the field already holds exactly the only match.
        if results.count == 1, results[0].merchant.caseInsensitiveCompare(prefix) == .orderedSame {
            return []
        }
        return results
    }

    private func pick(_ suggestion: MerchantSuggestion, history: [FinanceCore.Transaction]) {
        merchant = suggestion.merchant
        edited.insert(.merchant)
        receiptFill?.filled.remove(.merchant)
        // `?? suggestion` is a safe fallback if lastChoice finds nothing for the exact name.
        let choice = MerchantSuggester.lastChoice(for: suggestion.merchant, transactions: history) ?? suggestion
        if type != .transfer, let suggestedCategory = choice.categoryId, activeCategoryIds.contains(suggestedCategory) {
            categoryId = suggestedCategory
            edited.insert(.category)
            receiptFill?.filled.remove(.category)
            categoryIsSuggestion = false
            categoryFollowsMerchant = false
        }
        if let suggestedAccount = choice.accountId, activeAccountIds.contains(suggestedAccount) {
            accountId = suggestedAccount
            edited.insert(.account)
            receiptFill?.filled.remove(.account)
        }
        focus = nil
    }

    // MARK: Defaults

    private func applyDefaultsIfNeeded() {
        guard !didApplyDefaults else { return }
        didApplyDefaults = true
        if accountId == nil {
            accountId = defaultAccountId
        }
        if !startsWithScan, !isEditing {
            // Focus after the sheet's presentation animation; focusing synchronously in onAppear is
            // unreliable inside a sheet.
            // A main-actor Task (inherits this view's isolation) rather than DispatchQueue, whose
            // @Sendable closure could not touch main-actor state.
            pendingAmountFocus = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                focus = .amount
            }
        }
    }

    // MARK: Save

    private func save() {
        errorMessage = nil
        if let editing, editing.isGone {
            // The transaction was deleted while this sheet was open; writing to it can trap.
            dismiss()
            return
        }
        guard let amount = parsedAmount else {
            errorMessage = "Enter an amount."
            focus = .amount
            return
        }
        guard let accountId else {
            errorMessage = "Choose an account."
            return
        }

        // Transfers never carry a category; only transfers carry a destination.
        let finalCategoryId: UUID? = type == .transfer ? nil : categoryId
        let finalToAccountId: UUID? = type == .transfer ? toAccountId : nil

        let errors = Validation.errors(
            amount: amount,
            type: type,
            categoryId: finalCategoryId,
            accountId: accountId,
            toAccountId: finalToAccountId
        )
        if let first = errors.first {
            errorMessage = Self.message(for: first)
            return
        }

        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = Self.parseTags(tagsText)
        let now = Date()

        if let record = editing {
            // Through the one write path (IMP-GR-15); also clears the review flag.
            TransactionEditing.saveForm(record, .init(amount: amount, type: type, categoryId: finalCategoryId,
                                                      merchant: cleanMerchant, accountId: accountId,
                                                      toAccountId: finalToAccountId, date: date, notes: cleanNotes,
                                                      tags: tags, receipt: receipt), now: now)
        } else {
            modelContext.insert(TransactionRecord(
                date: date,
                amount: amount,
                typeRaw: type.rawValue,
                categoryId: finalCategoryId,
                merchant: cleanMerchant,
                accountId: accountId,
                toAccountId: finalToAccountId,
                notes: cleanNotes,
                receiptId: receipt?.id,
                receiptFileName: receipt?.fileName,
                receiptCreatedAt: receipt?.createdAt,
                receiptOCRText: receipt?.ocrText,
                tags: tags,
                createdAt: now,
                updatedAt: now
            ))
        }

        // "Remember recent choices".
        let settings = settingsRow()
        settings.lastUsedAccountId = accountId
        if let finalCategoryId {
            settings.lastUsedCategoryId = finalCategoryId
        }

        do {
            try modelContext.save()
            cleanUpReceiptFiles()
            dismiss()
        } catch {
            errorMessage = "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// The single settings row, inserted if missing. (Uses the @Query instead of
    /// `AppSettingsRecord.fetchOrCreate` to avoid a @MainActor hop from a View method.)
    private func settingsRow() -> AppSettingsRecord {
        if let existing = settingsRows.first { return existing }
        let created = AppSettingsRecord()
        modelContext.insert(created)
        return created
    }

    // MARK: Helpers

    static func message(for error: ValidationError) -> String {
        switch error {
        case .nonPositiveAmount: return "The amount must be greater than zero."
        case .transferMissingDestination: return "Choose the account the transfer goes to."
        case .transferToSameAccount: return "A transfer needs two different accounts."
        case .transferHasCategory: return "Transfers can't have a category."
        case .destinationOnNonTransfer: return "Only transfers have a destination account."
        }
    }

    /// "groceries, #Trip,  , trip" -> ["groceries", "Trip"]: trimmed, leading "#" dropped,
    /// empties removed, de-duplicated case-insensitively (first spelling wins).
    static func parseTags(_ text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for piece in text.split(separator: ",") {
            var tag = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            while tag.hasPrefix("#") { tag.removeFirst() }
            tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty else { continue }
            let key = tag.lowercased()
            if seen.insert(key).inserted {
                result.append(tag)
            }
        }
        return result
    }
}

#Preview("New") {
    TransactionEntryView()
        .modelContainer(PersistenceController.preview)
}

#Preview("Prefilled") {
    TransactionEntryView(prefill: EntryPrefill(amount: Decimal(string: "24.82"), merchant: "Whole Foods"))
        .modelContainer(PersistenceController.preview)
}
