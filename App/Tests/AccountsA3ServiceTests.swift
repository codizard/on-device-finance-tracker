import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// Accounts & net worth A3 "Name it like the bank; debts and the house" through the app's real
/// paths (docs/requirements/ACCOUNTS_NET_WORTH.md ACC-19…25, ACC-GR-9…11). Required by name in
/// `scripts/verify.sh`; negative controls in `docs/GUARDRAILS.md` (GR-18).
@MainActor
final class AccountsA3ServiceTests: XCTestCase {
    private var containers: [ModelContainer] = []
    private var window: UIWindow?
    private let calendar = DashboardSnapshot.calendar

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        containers.append(container)
        return container.mainContext
    }

    private func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    private func form(_ a: AccountRecord, name: String? = nil, type: AccountType? = nil, typeChanged: Bool = false,
                      institution: String? = nil, kind: String? = nil) -> AccountEditing.Form {
        AccountEditing.Form(name: name ?? a.name, type: type ?? a.accountType, openingBalance: a.openingBalance,
                            isArchived: a.isArchived, owner: a.owner, pickedKind: nil, currentValue: nil,
                            valueDay: day(2026, 10, 12), institution: institution, typeChanged: typeChanged,
                            pickedKindRaw: kind)
    }

    // MARK: ACC-GR-10 (A3's first step)

    /// A type a newer build wrote ("futureType", read as Other) is kept verbatim on read and through
    /// every other edit: the editor's save (rename, owner, archive), `update(from:)` of the domain value,
    /// the record's setter with the type it reads as, a backup round trip and an import's Undo record.
    /// Only a real type change writes. Negative control (GUARDRAILS.md GR-18): `update(from:)` writing
    /// `account.type.rawValue` again → this test fails.
    func testUnknownTypeIsKeptVerbatimThroughEveryEdit() throws {
        let context = try makeContext()
        let a = AccountRecord(name: "Spaceship", typeRaw: "futureType", openingBalance: 7, investmentKindRaw: "warp")
        context.insert(a)
        try context.save()
        XCTAssertEqual(a.accountType, .other)
        XCTAssertEqual(a.toDomain().typeRaw, "futureType", "toDomain passes it through")

        try AccountEditing.update(a, with: form(a, name: "Renamed"), context: context)
        XCTAssertEqual(a.typeRaw, "futureType")
        // Even a form that says "type changed" to the type it reads as writes nothing.
        try AccountEditing.update(a, with: form(a, type: .other, typeChanged: true), context: context)
        XCTAssertEqual(a.typeRaw, "futureType")
        var domain = a.toDomain()
        domain.name = "Renamed again"
        domain.type = .other
        a.update(from: domain)
        XCTAssertEqual(a.typeRaw, "futureType", "update(from:) keeps it")
        a.accountType = .other
        XCTAssertEqual(a.typeRaw, "futureType", "the setter with the type it reads as keeps it")
        XCTAssertEqual(a.investmentKindRaw, "warp")

        // Backup → restore keeps it (backup v5 writes `type` verbatim).
        let document = try BackupCodec.decode(try BackupCodec.encode(try BackupService.makeDocument(context: context)))
        XCTAssertEqual(document.accounts.first { $0.id == a.id }?.typeRaw, "futureType")
        let target = try makeContext()
        try BackupService.restore(BackupService.BackupPackage(document: document, receipts: [:], missingReceipts: []),
                                  context: target)
        XCTAssertEqual(try target.fetch(FetchDescriptor<AccountRecord>()).first { $0.id == a.id }?.typeRaw, "futureType")
        XCTAssertEqual(a.importSnapshot.typeRaw, "futureType")

        // A real change writes.
        try AccountEditing.update(a, with: form(a, type: .checking, typeChanged: true), context: context)
        XCTAssertEqual(a.typeRaw, "checking")
    }

    // MARK: ACC-19 / ACC-23 — institution

    /// Trimmed when the user edits the field, kept verbatim otherwise — also while the row is hidden
    /// (Cash) and across type changes; a new Cash or Property account has none.
    func testInstitutionWrittenOnlyWhenEditedAndKeptAcrossTypeChanges() throws {
        let context = try makeContext()
        var f = AccountEditing.Form(name: "Chase Checking", type: .checking, openingBalance: 0, isArchived: false, owner: .me,
                                    pickedKind: nil, currentValue: nil, valueDay: day(2026, 10, 12), institution: "  Chase ")
        let a = try AccountEditing.create(f, sortOrder: 0, context: context, calendar: calendar, now: day(2026, 10, 12))
        XCTAssertEqual(a.institution, "Chase")
        try AccountEditing.update(a, with: form(a, type: .cash, typeChanged: true), context: context)
        XCTAssertEqual(a.institution, "Chase", "a type change to Cash hides the row and keeps the text")
        try AccountEditing.update(a, with: form(a, type: .checking, typeChanged: true), context: context)
        XCTAssertEqual(a.institution, "Chase")
        try AccountEditing.update(a, with: form(a, institution: " JPMorgan Chase "), context: context)
        XCTAssertEqual(a.institution, "JPMorgan Chase")
        // Verbatim when not edited (an untrimmed value written by another path stays as it is).
        a.institution = " Ünïcode  Bank "
        try context.save()
        try AccountEditing.update(a, with: form(a, name: "Other name"), context: context)
        XCTAssertEqual(a.institution, " Ünïcode  Bank ")

        f.name = "Wallet"
        f.type = .cash
        XCTAssertEqual(try AccountEditing.create(f, sortOrder: 1, context: context, calendar: calendar,
                                                 now: day(2026, 10, 12)).institution, "")
        f.name = "Home"
        f.type = .property
        XCTAssertEqual(try AccountEditing.create(f, sortOrder: 2, context: context, calendar: calendar,
                                                 now: day(2026, 10, 12)).institution, "", "a property has no bank row")
    }

    /// ACC-23: opening the editor (every account: an unknown type, a loan without a kind, a card,
    /// existing ones without an institution whose names start with one — the "Chase?" chip shows) and
    /// leaving changes no record; only Save writes, and the chip's value is then the institution.
    func testOpeningTheEditorWritesNothing() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        let records = [
            AccountRecord(name: "Chase Checking", typeRaw: "checking", openingBalance: 100),
            AccountRecord(name: "Spaceship", typeRaw: "futureType", investmentKindRaw: "warp"),
            AccountRecord(name: "Old loan", typeRaw: "loan", openingBalance: -5000),
            AccountRecord(name: "Visa", typeRaw: "creditCard", openingBalance: dec("-200.55"), institution: " Citi "),
            AccountRecord(name: "Home", typeRaw: "property", investmentKindRaw: "home"),
        ]
        records.forEach(context.insert)
        try context.save()
        let before = try StoreSnapshot.take(context)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        self.window = window
        for record in records + [nil] {
            let editor = AccountEditorView(account: record, nextSortOrder: 9).modelContainer(context.container)
            window.rootViewController = UIHostingController(rootView: editor)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            window.layoutIfNeeded()
        }
        window.rootViewController = nil
        XCTAssertEqual(try StoreSnapshot.take(context), before, "opening and leaving the editor writes nothing")
        XCTAssertFalse(context.hasChanges)

        let chase = records[0]
        let chip = try XCTUnwrap(Institutions.chip(accountName: chase.name, institution: chase.institution, used: []))
        XCTAssertEqual(chip, "Chase")
        try AccountEditing.update(chase, with: form(chase, institution: chip), context: context)
        XCTAssertEqual(chase.institution, "Chase")
        XCTAssertEqual(chase.typeRaw, "checking")
        XCTAssertEqual(chase.openingBalance, 100)
    }

    // MARK: ACC-25 — loans and property

    /// A new loan asks "What you owe" and is created with its first balance update (−owe exactly,
    /// kind Mortgage by default) in ONE save; a property with its estimate; an invalid first point (a
    /// future day, a negative estimate) creates nothing at all.
    func testNewLoanAndPropertyAreCreatedWithTheirFirstUpdate() throws {
        let context = try makeContext()
        let now = day(2026, 10, 12)
        var f = AccountEditing.Form(name: "Rocket Mortgage", type: .loan, openingBalance: 55, isArchived: false, owner: .joint,
                                    pickedKind: nil, currentValue: dec("312400.004"), valueDay: day(2026, 10, 1),
                                    institution: "Rocket Mortgage")
        let loan = try AccountEditing.create(f, sortOrder: 0, context: context, calendar: calendar, now: now)
        XCTAssertEqual(loan.typeRaw, "loan")
        XCTAssertEqual(loan.investmentKindRaw, "mortgage", "the first kind by default")
        XCTAssertEqual(loan.openingBalance, 0, "the update sets the balance")
        XCTAssertEqual(loan.institution, "Rocket Mortgage")
        let points = try ModelContext(context.container).fetch(FetchDescriptor<ValuationRecord>())
        XCTAssertEqual(points.map(\.value), [dec("-312400")])
        XCTAssertEqual(points.map(\.sourceRaw), ["balance"])
        XCTAssertEqual(Balances.balance(of: loan.toDomain(), transactions: [], valuations: points.toDomain(), calendar: calendar),
                       dec("-312400"))

        f = AccountEditing.Form(name: "Car", type: .loan, openingBalance: 0, isArchived: false, owner: .me, pickedKind: nil,
                                currentValue: -25, valueDay: now, pickedKindRaw: "auto")
        let credit = try AccountEditing.create(f, sortOrder: 1, context: context, calendar: calendar, now: now)
        XCTAssertEqual(credit.investmentKindRaw, "auto")
        XCTAssertEqual(try context.fetch(FetchDescriptor<ValuationRecord>()).first { $0.accountId == credit.id }?.value, 25,
                       "owing −25 is a credit: not forced ≤ 0")

        f = AccountEditing.Form(name: "Home", type: .property, openingBalance: 0, isArchived: false, owner: .joint,
                                pickedKind: nil, currentValue: 485_000, valueDay: now, institution: "Zillow")
        let home = try AccountEditing.create(f, sortOrder: 2, context: context, calendar: calendar, now: now)
        XCTAssertEqual(home.investmentKindRaw, "home")
        XCTAssertEqual(home.institution, "")
        XCTAssertEqual(try context.fetch(FetchDescriptor<ValuationRecord>()).first { $0.accountId == home.id }?.value, 485_000)

        let countBefore = try ModelContext(context.container).fetchCount(FetchDescriptor<AccountRecord>())
        f.name = "Boat"
        f.currentValue = -1
        XCTAssertThrowsError(try AccountEditing.create(f, sortOrder: 3, context: context, calendar: calendar, now: now)) {
            XCTAssertEqual($0 as? ValuationService.Failure, .negative)
        }
        f.currentValue = 10
        f.valueDay = day(2026, 10, 20)
        XCTAssertThrowsError(try AccountEditing.create(f, sortOrder: 3, context: context, calendar: calendar, now: now))
        let fresh = ModelContext(context.container)
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<AccountRecord>()), countBefore, "nothing created")
        XCTAssertEqual(try fresh.fetchCount(FetchDescriptor<ValuationRecord>()), 3)
        // A property's estimate can't be edited to a negative either.
        let estimate = try XCTUnwrap(try context.fetch(FetchDescriptor<ValuationRecord>()).first { $0.accountId == home.id })
        XCTAssertThrowsError(try ValuationService.edit(id: estimate.id, value: -5, day: now, note: "", context: context,
                                                       calendar: calendar, now: now))
        XCTAssertEqual(estimate.value, 485_000)
    }

    /// The editor's kind rules (A3): an existing loan without a kind shows "Not set" and keeps it until
    /// one is picked; a pick for another type's kinds is never written.
    func testExistingLoanKindStaysUntilPicked() throws {
        let context = try makeContext()
        let a = AccountRecord(name: "Was investment", typeRaw: "investment", investmentKindRaw: "brokerage")
        context.insert(a)
        try context.save()
        try AccountEditing.update(a, with: form(a, type: .loan, typeChanged: true), context: context)
        XCTAssertEqual(a.typeRaw, "loan")
        XCTAssertEqual(a.investmentKindRaw, "brokerage", "kept, read as Not set")
        XCTAssertNil(a.toDomain().loanKind)
        try AccountEditing.update(a, with: form(a, kind: "rothIRA"), context: context)
        XCTAssertEqual(a.investmentKindRaw, "brokerage", "not a loan kind: never written")
        try AccountEditing.update(a, with: form(a, kind: "student"), context: context)
        XCTAssertEqual(a.investmentKindRaw, "student")
        try AccountEditing.update(a, with: form(a, type: .investment, typeChanged: true), context: context)
        XCTAssertEqual(a.investmentKindRaw, "student", "a type change rewrites no kind")
    }

    // MARK: ACC-GR-11 — backup v5 through the app

    /// Export → restore keeps every A3 field of every account (institution incl. non-ASCII and 200
    /// characters, loans and property with their kinds, their balance updates) field for field.
    func testBackupRoundTripsInstitutionLoansAndProperty() throws {
        let source = try makeContext()
        let long = String(repeating: "é", count: 200)
        // Whole seconds: backup.json keeps milliseconds.
        let t = day(2026, 10, 1)
        let accounts = [
            AccountRecord(name: "Chase Checking", typeRaw: "checking", openingBalance: dec("10.01"), createdAt: t,
                          institution: "Chase"),
            AccountRecord(name: "Mortgage", typeRaw: "loan", sortOrder: 1, createdAt: t, ownerRaw: "joint",
                          investmentKindRaw: "heloc", institution: long),
            AccountRecord(name: "Home", typeRaw: "property", sortOrder: 2, createdAt: t, investmentKindRaw: "home"),
            AccountRecord(name: "Paid off", typeRaw: "loan", isArchived: true, sortOrder: 3, createdAt: t,
                          institution: "Ally 共同"),
        ]
        accounts.forEach(source.insert)
        source.insert(ValuationRecord(Valuation(accountId: accounts[1].id, date: t, value: dec("-312400.55"),
                                                sourceRaw: Valuation.balanceSource, createdAt: t, updatedAt: t)))
        source.insert(ValuationRecord(Valuation(accountId: accounts[2].id, date: t, value: 485_000,
                                                sourceRaw: Valuation.balanceSource, createdAt: t, updatedAt: t)))
        try source.save()
        let document = try BackupService.makeDocument(context: source)
        XCTAssertEqual(document.schemaVersion, 5)
        let decoded = try BackupCodec.decode(try BackupCodec.encode(document))
        let target = try makeContext()
        try BackupService.restore(BackupService.BackupPackage(document: decoded, receipts: [:], missingReceipts: []),
                                  context: target)
        let a = try StoreSnapshot.take(source), b = try StoreSnapshot.take(ModelContext(target.container))
        XCTAssertEqual(a["accounts"], b["accounts"])
        XCTAssertEqual(a["valuations"], b["valuations"])
        XCTAssertEqual(b["accounts"]?[accounts[1].id.uuidString]?["institution"], StoreSnapshot.t(long))
    }
}
