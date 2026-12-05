import XCTest
@testable import FinanceCore

/// Accounts & net worth A3 "Name it like the bank; debts and the house"
/// (docs/requirements/ACCOUNTS_NET_WORTH.md §5.1, §5.4, ACC-19…28, ACC-38, ACC-GR-10).
final class AccountsA3Tests: XCTestCase {
    let cal = TestSupport.calendar
    func d(_ s: String) -> Decimal { TestSupport.dec(s) }

    // MARK: ACC-GR-10 — no silent fallbacks

    /// A type this build doesn't know is kept verbatim: it reads as Other, and setting the type it
    /// already reads as (`.other`) writes nothing; only a real change writes the new raw value.
    func testUnknownTypeIsKeptByTheDomainSetter() {
        var a = Account(name: "Spaceship", type: .other, typeRaw: "futureType")
        XCTAssertEqual(a.type, .other)
        XCTAssertEqual(a.typeRaw, "futureType")
        a.type = .other
        XCTAssertEqual(a.typeRaw, "futureType", "assigning the type it reads as keeps the stored raw value")
        a.name = "Renamed"
        XCTAssertEqual(a.typeRaw, "futureType")
        a.type = .checking
        XCTAssertEqual(a.typeRaw, "checking", "a real change writes")
        a.type = .other
        XCTAssertEqual(a.typeRaw, "other")
        XCTAssertEqual(Account(name: "x", type: .loan).typeRaw, "loan")
    }

    /// The Undo snapshot of an account carries its raw type verbatim (Guardrails review C6).
    func testUndoSnapshotKeepsTheRawType() {
        let a = Account(name: "Spaceship", type: .other, institution: "Ünï", typeRaw: "futureType")
        let snap = ImportAccountSnapshot(a)
        XCTAssertEqual(snap.typeRaw, "futureType")
        XCTAssertEqual(snap.institution, "Ünï")
    }

    /// A new value account whose name a bank or a lender uses starts switched off, also when only the
    /// guess says loan ("…Student Loans", Guardrails review C21).
    func testLoanLookingValueAccountsStartOff() {
        XCTAssertTrue(ValuesImportPlan.looksLikeBankOrLoan("Nelnet Student Loans"))
        XCTAssertTrue(ValuesImportPlan.looksLikeBankOrLoan("Rocket Mortgage"))
        XCTAssertFalse(ValuesImportPlan.looksLikeBankOrLoan("Fidelity Brokerage"))
    }

    // MARK: §5.1 — Bank / brokerage, kind, name

    func testInstitutionSuggestionsHouseholdFirstThenBuiltIn() {
        XCTAssertEqual(Institutions.suggestions(typed: "Ch", used: []), ["Chase", "Charles Schwab"])
        XCTAssertEqual(Institutions.suggestions(typed: "we", used: []), ["Wells Fargo"])
        XCTAssertEqual(Institutions.suggestions(typed: "sch", used: []), ["Charles Schwab"], "a word of the name")
        XCTAssertEqual(Institutions.suggestions(typed: "Ch", used: ["Chime", "chase"]), ["Chime", "chase", "Charles Schwab"],
                       "the household's own first, each once")
        XCTAssertEqual(Institutions.suggestions(typed: "", used: ["Chime"]), [])
        XCTAssertEqual(Institutions.suggestions(typed: "Chase", used: []), [], "nothing once the name is complete")
        XCTAssertEqual(Institutions.suggestions(typed: "Navy Federal", used: []), [], "free text: no suggestion, allowed")
        XCTAssertEqual(Institutions.suggestions(typed: "U.S.", used: []), ["U.S. Bank"])
        let used = Institutions.used(by: [
            Account(name: "a", type: .checking, institution: "Fidelity"),
            Account(name: "b", type: .checking, institution: " Chase "),
            Account(name: "c", type: .checking, institution: "chase"),
            Account(name: "d", type: .checking),
        ])
        XCTAssertEqual(used, ["Chase", "Fidelity"], "most used first, trimmed, each once")
    }

    func testSuggestedNameFromInstitutionAndKind() {
        func name(_ inst: String, _ type: AccountType, _ kind: String = "", used: [String] = []) -> String? {
            Institutions.suggestedName(institution: inst, type: type, kindRaw: kind, used: used)
        }
        XCTAssertEqual(name("Chase", .checking), "Chase Checking")
        XCTAssertEqual(name("Wells Fargo", .investment, "brokerage"), "Wells Fargo Brokerage")
        XCTAssertEqual(name("Fidelity", .investment, "retirement401k"), "Fidelity 401(k)")
        XCTAssertEqual(name("Rocket Mortgage", .loan, "mortgage"), "Rocket Mortgage", "the institution already says it")
        XCTAssertEqual(name("Ally", .loan, "auto"), "Ally Auto Loan")
        XCTAssertEqual(name("Navy Federal", .savings), "Navy Federal Savings", "free text")
        XCTAssertEqual(name("Chase", .other), "Chase")
        XCTAssertNil(name("", .checking), "nothing to say yet")
        XCTAssertNil(name("Ch", .checking), "no suggestion while the bank name is half-typed")
        XCTAssertNil(name("Wells", .checking))
        XCTAssertNil(name("Chi", .checking, used: ["Chime"]))
        XCTAssertEqual(name("Chime", .checking, used: ["Chime"]), "Chime Checking")
        // A3 review: property names come from the KIND only, never from an institution.
        XCTAssertEqual(name("Zillow", .property, "home"), "Home")
        XCTAssertEqual(name("", .property, "vehicle"), "Vehicle")
        XCTAssertEqual(name("Chase", .property, ""), "Property")
        XCTAssertEqual(name("", .cash), "Cash")
    }

    func testChipOnlyWhenTheNameStartsWithAKnownOrUsedInstitution() {
        XCTAssertEqual(Institutions.chip(accountName: "Chase Checking", institution: "", used: []), "Chase")
        XCTAssertEqual(Institutions.chip(accountName: "bank of america visa", institution: "", used: []), "Bank of America")
        XCTAssertEqual(Institutions.chip(accountName: "Chime Spending", institution: "", used: ["Chime"]), "Chime")
        XCTAssertNil(Institutions.chip(accountName: "Citizens Checking", institution: "", used: []), "whole words: not Citi")
        XCTAssertNil(Institutions.chip(accountName: "My Chase", institution: "", used: []), "starts with only")
        XCTAssertNil(Institutions.chip(accountName: "Chase Checking", institution: "Chase", used: []), "already set")
    }

    func testNameClashIsFoldedAndExcludesTheAccountItself() {
        let chase = Account(name: "Chase Checking", type: .checking)
        let old = Account(name: "Old Card", type: .creditCard, isArchived: true)
        XCTAssertTrue(Institutions.nameClashes("chase  checking", accounts: [chase, old], excluding: nil))
        XCTAssertTrue(Institutions.nameClashes("Old card", accounts: [chase, old], excluding: nil), "archived ones too")
        XCTAssertFalse(Institutions.nameClashes("Chase Checking", accounts: [chase], excluding: chase.id))
        XCTAssertFalse(Institutions.nameClashes("Chase Checking …1234", accounts: [chase], excluding: nil))
        XCTAssertEqual(Institutions.clashHint("Chase Checking"), "You already have Chase Checking — add something, e.g. …1234.")
        XCTAssertEqual(Institutions.clashHint("Home", type: .property), "You already have Home — add something, e.g. Lake house.")
        XCTAssertEqual(Institutions.clashHint("Cash", type: .cash), "You already have Cash — add something, e.g. Wallet.")
    }

    // MARK: §5.4 — loans and property

    /// "What you owe" stores −owe exactly for cards and loans (a typed negative is a credit, not forced
    /// ≤ 0 owed); a property's estimate is the balance and is never negative.
    func testOweAndEstimateRules() {
        XCTAssertEqual(BalanceUpdate.storedBalance(typed: d("312400"), type: .loan), d("-312400"))
        XCTAssertEqual(BalanceUpdate.storedBalance(typed: d("-25"), type: .loan), 25, "an overpaid loan")
        XCTAssertEqual(BalanceUpdate.storedBalance(typed: 485_000, type: .property), 485_000)
        XCTAssertTrue(BalanceUpdate.asksWhatYouOwe(.loan))
        XCTAssertFalse(BalanceUpdate.asksWhatYouOwe(.property))
        XCTAssertFalse(BalanceUpdate.allowsNegative(.property))
        XCTAssertTrue(BalanceUpdate.allowsNegative(.loan))
        XCTAssertEqual(AccountType.allCases.map(BalanceUpdate.fieldTitle),
                       ["Balance", "Balance", "What you owe", "Balance", "Value", "Balance", "What you owe", "Estimated value"])
    }

    /// A3 review: a loan's unexplained change is "Not in your transactions" (never "Interest and other
    /// +$X"), and its change reads "Paid down $X since …" — never "Up" for less debt.
    func testLoanWordsNeverSayUpForLessDebt() {
        let money = { (x: Decimal) in "$\(x)" }
        XCTAssertEqual(BalanceUpdate.otherChangeLabel(.loan), "Not in your transactions")
        XCTAssertEqual(BalanceUpdate.otherChangeLabel(.property), "Change in value")
        XCTAssertEqual(BalanceUpdate.otherChangeLabel(.investment), "Other")
        XCTAssertEqual(BalanceUpdate.loanChangeText(710, since: "Oct 1", money: money), "Paid down $710 since Oct 1")
        XCTAssertEqual(BalanceUpdate.loanChangeText(-1200, since: "Oct 1", money: money), "Owe $1200 more since Oct 1")
        XCTAssertEqual(BalanceUpdate.loanChangeText(0, since: "Oct 1", money: money), "No change since Oct 1")
        XCTAssertTrue(BalanceUpdate.historyFooter(.loan).hasPrefix("Interest, escrow and fees"))
        let points = [BalancePoint(month: TestSupport.date(2026, 9, 1), periodEnd: TestSupport.date(2026, 9, 30), balance: d("-312400")),
                      BalancePoint(month: TestSupport.date(2026, 10, 1), periodEnd: TestSupport.date(2026, 10, 31), balance: d("-311690"), isNow: true)]
        let trend = BalanceTrend(points: points)!
        XCTAssertEqual(trend.text(money: money, calendar: cal, loan: true), "Paid down $710 since Sep 2026")
        XCTAssertEqual(trend.text(money: money, calendar: cal), "Up $710 since Sep 2026")
        XCTAssertTrue(trend.summary(title: "Balance", spoken: money, calendar: cal, loan: true).contains("paid down $710"))
    }

    /// §5.4's worked example: payments are expenses from checking (D-2); the loan follows its statements.
    func testMortgageWorkedExample() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 10_000, createdAt: TestSupport.date(2026, 1, 1))
        let mortgage = Account(name: "Mortgage", type: .loan, createdAt: TestSupport.date(2026, 1, 1),
                               investmentKindRaw: LoanKind.mortgage.rawValue)
        let oct1 = Valuation(accountId: mortgage.id, date: TestSupport.date(2026, 10, 1, 12), value: d("-312400"),
                             sourceRaw: Valuation.balanceSource)
        let payment = Transaction(date: TestSupport.date(2026, 10, 5, 12), amount: 2150, type: .expense, accountId: checking.id)
        var tx = [payment]
        var points = [oct1]
        func balances(_ asOf: Date) -> [UUID: Decimal] {
            Balances.balances(accounts: [checking, mortgage], transactions: tx, valuations: points, calendar: cal, asOf: asOf)
        }
        let oct31 = TestSupport.date(2026, 10, 31, 23)
        XCTAssertEqual(balances(oct31)[checking.id], 7_850)
        XCTAssertEqual(balances(oct31)[mortgage.id], d("-312400"))
        XCTAssertEqual(Balances.monthSummary(transactions: tx, month: oct31, calendar: cal).expense, 2_150, "spending")
        points.append(Valuation(accountId: mortgage.id, date: TestSupport.date(2026, 11, 1, 12), value: d("-311690"),
                                sourceRaw: Valuation.balanceSource))
        let nov1 = TestSupport.date(2026, 11, 1, 23)
        XCTAssertEqual(balances(nov1)[mortgage.id], d("-311690"))
        let entries = ValueHistory.entries(account: mortgage, valuations: points, transactions: tx, calendar: cal)
        let latest = entries.first!
        XCTAssertEqual(latest.change, 710)
        XCTAssertEqual(latest.loggedFlows, 0)
        XCTAssertEqual(latest.otherChange, 710)
        // With a $1,000 extra principal transfer on Oct 20: at once, then Logged +$1,000, rest +$710.
        tx.append(Transaction(date: TestSupport.date(2026, 10, 20, 12), amount: 1000, type: .transfer, accountId: checking.id,
                              toAccountId: mortgage.id))
        points[1].value = d("-310690")
        XCTAssertEqual(balances(TestSupport.date(2026, 10, 21))[mortgage.id], d("-311400"))
        let withExtra = ValueHistory.entries(account: mortgage, valuations: points, transactions: tx, calendar: cal).first!
        XCTAssertEqual(withExtra.loggedFlows, 1000)
        XCTAssertEqual(withExtra.otherChange, 710)
    }

    /// ACC-26: sections and the "Assets $A · Debts −$D" caption; an archived loan doesn't count now.
    func testNetWorthSectionsAssetsAndDebts() {
        let checking = Account(name: "Checking", type: .checking, openingBalance: 5_000)
        let card = Account(name: "Card", type: .creditCard, openingBalance: d("-800"))
        let brokerage = Account(name: "Brokerage", type: .investment, openingBalance: 20_000)
        let home = Account(name: "Home", type: .property, openingBalance: 400_000)
        let mortgage = Account(name: "Mortgage", type: .loan, openingBalance: -300_000)
        let paidOff = Account(name: "Old car", type: .loan, openingBalance: -5_000, isArchived: true)
        let future = Account(name: "Future", type: .other, openingBalance: 7, typeRaw: "futureType")
        let s = Balances.summary(accounts: [checking, card, brokerage, home, mortgage, paidOff, future], transactions: [],
                                 valuations: [], calendar: cal)
        XCTAssertEqual(s.cashAndCredit, 4_207, "an unknown type counts as Other")
        XCTAssertEqual(s.investments, 20_000)
        XCTAssertEqual(s.property, 400_000)
        XCTAssertEqual(s.loans, -300_000)
        XCTAssertEqual(s.assets, 425_007)
        XCTAssertEqual(s.debts, d("-300800"))
        XCTAssertEqual(s.total, s.assets + s.debts)
        XCTAssertEqual(NetWorthSection.allCases.map(\.title), ["Cash & credit", "Investments", "Property", "Loans"])
        XCTAssertEqual([checking, brokerage, home, mortgage, future].map(NetWorthSection.of),
                       [.cashAndCredit, .investments, .property, .loans, .cashAndCredit])
    }

    // MARK: ACC-28 — loan guesses for accounts an import creates

    func testLoanGuessesFromWholeWordsOnly() {
        func g(_ n: String) -> String {
            let x = TransactionCSV.guessAccount(n)
            return "\(x.type.rawValue)/\(x.loanKind?.rawValue ?? "-")"
        }
        XCTAssertEqual(g("Rocket Mortgage"), "loan/mortgage")
        XCTAssertEqual(g("Wells Fargo HELOC"), "loan/heloc")
        XCTAssertEqual(g("Toyota Auto Loan"), "loan/auto")
        XCTAssertEqual(g("Car loan"), "loan/auto")
        XCTAssertEqual(g("Discover Student Loans"), "loan/student", "a loan word wins over a card issuer")
        XCTAssertEqual(g("SoFi Personal Loan"), "loan/personal")
        XCTAssertEqual(g("Boat loan"), "loan/other")
        XCTAssertEqual(g("Loandepot"), "other/-", "not a whole word")
        XCTAssertEqual(g("Home Depot Card"), "creditCard/-")
        XCTAssertEqual(g("Home"), "other/-", "property is never guessed")
        XCTAssertEqual(g("Chase Checking"), "checking/-")
    }

    // MARK: ACC-38 — no default transfers into loans / property

    static let mortgageFile = """
    "Date","Description","Original Description","Amount","Transaction Type","Category","Account Name","Labels","Notes"
    "10/01/2026","MORTGAGE PMT","ROCKET MORTGAGE PMT","2,150.00","debit","Transfer","Chase Checking","",""
    "10/01/2026","Payment received","PAYMENT","2,150.00","credit","Transfer","Rocket Mortgage","",""
    "10/02/2026","Transfer to Savings","ONLINE TRANSFER","250.00","debit","Transfer","Chase Checking","",""
    "10/02/2026","Transfer from Checking","ONLINE TRANSFER","250.00","credit","Transfer","Ally Savings","",""
    """

    func testRowsOnALoanAreNeverPairedByDefault() throws {
        let checking = Account(name: "Chase Checking", type: .checking)
        let savings = Account(name: "Ally Savings", type: .savings)
        let loan = Account(name: "Rocket Mortgage", type: .loan, investmentKindRaw: "mortgage")
        let existing = ImportExisting(accounts: [checking, savings, loan], categories: [], transactions: [])
        let plan = ImportFixtures.plan(Self.mortgageFile, .mint, existing: existing)
        XCTAssertEqual(plan.transactions.count, 1, "only the checking → savings pair")
        XCTAssertEqual(plan.transactions.first?.toAccountId, savings.id)
        XCTAssertFalse(plan.transactions.contains { $0.accountId == loan.id || $0.toAccountId == loan.id })
        XCTAssertEqual(plan.unpairedGroups.count, 2)
        XCTAssertTrue(plan.unpairedGroups.allSatisfy { $0.aboutALoanOrProperty && $0.otherAccountId == nil && $0.leftOutCount == 1 },
                      "Leave out, with the D-2 line")
        XCTAssertEqual(ImportPlan.UnpairedGroup.loanPaymentLine,
                       "Log your monthly payment as an expense; extra principal as a transfer.")
        // The user may choose otherwise: the checking group → the loan is a transfer.
        let chosen = ImportFixtures.plan(Self.mortgageFile, .mint, existing: existing) { c, _ in
            c.unpairedAccounts["mortgage pmt"] = loan.id
        }
        XCTAssertEqual(chosen.transactions.filter { $0.toAccountId == loan.id }.map(\.amount), [2150])
    }

    /// ACC-38 for an existing PROPERTY account (Guardrails review): its rows are never paired by default.
    func testRowsOnAPropertyAreNeverPairedByDefault() throws {
        let checking = Account(name: "Chase Checking", type: .checking)
        let savings = Account(name: "Ally Savings", type: .savings)
        let home = Account(name: "Rocket Mortgage", type: .property, investmentKindRaw: "home")
        let plan = ImportFixtures.plan(Self.mortgageFile, .mint,
                                       existing: ImportExisting(accounts: [checking, savings, home], categories: [], transactions: []))
        XCTAssertFalse(plan.transactions.contains { $0.accountId == home.id || $0.toAccountId == home.id },
                       "a property is never paired by default")
        XCTAssertEqual(plan.transactions.filter { $0.type == .transfer }.map(\.toAccountId), [savings.id])
        XCTAssertTrue(plan.unpairedGroups.allSatisfy { $0.aboutALoanOrProperty && $0.otherAccountId == nil })
    }

    /// ACC-38 for a loan the IMPORT creates (Guardrails review): "Rocket Mortgage" is guessed a loan
    /// (kind Mortgage, ACC-28) and its rows are never paired with checking by default.
    func testRowsOnAnImportCreatedLoanAreNeverPairedByDefault() throws {
        let checking = Account(name: "Chase Checking", type: .checking)
        let savings = Account(name: "Ally Savings", type: .savings)
        let file = Self.mortgageFile
            + "\n\"10/03/2026\",\"Interest\",\"INTEREST\",\"900.00\",\"debit\",\"Interest\",\"Rocket Mortgage\",\"\",\"\""
        let plan = ImportFixtures.plan(file, .mint, existing: ImportExisting(accounts: [checking, savings], categories: [],
                                                                             transactions: []))
        let loans = plan.newAccounts.filter { $0.account.type == .loan }.map(\.account)
        XCTAssertEqual(loans.map(\.name), ["Rocket Mortgage"], "guessed a loan")
        XCTAssertEqual(loans.first?.investmentKindRaw, "mortgage", "with its kind (ACC-28)")
        let loanIds = Set(loans.map(\.id))
        XCTAssertFalse(plan.transactions.contains { $0.type == .transfer
            && (loanIds.contains($0.accountId) || ($0.toAccountId.map(loanIds.contains) ?? false)) },
                       "an import-created loan is never paired by default")
        XCTAssertTrue(plan.unpairedGroups.contains { $0.aboutALoanOrProperty })
    }

    /// The import's "What you owe today" for a loan it creates (Guardrails review): typed 300,000 →
    /// today's balance −300,000 (the preview labels it "What you owe today", `BalanceUpdate.asksWhatYouOwe`).
    func testCreatedLoanBalanceTodayIsWhatYouOwe() throws {
        let text = """
        "Date","Description","Original Description","Amount","Transaction Type","Category","Account Name","Labels","Notes"
        "10/01/2026","Interest","INTEREST","100.00","debit","Interest","Rocket Mortgage","",""
        """
        let plan = ImportFixtures.plan(text, .mint) { c, accounts in
            var d = c.newAccounts[accounts[0].id]!
            XCTAssertEqual(d.type, .loan)
            d.balanceToday = 300_000
            c.newAccounts[accounts[0].id] = d
        }
        let line = try XCTUnwrap(plan.newAccounts.first)
        XCTAssertEqual(line.account.investmentKindRaw, "mortgage")
        XCTAssertEqual(line.balanceToday, -300_000)
        XCTAssertEqual(line.account.openingBalance - 100, -300_000, "today's balance = −owe")
        XCTAssertTrue(BalanceUpdate.asksWhatYouOwe(.loan), "the preview asks What you owe today")
    }

    /// A "MORTGAGE PMT" group on checking with a loan account present carries the D-2 line; without a
    /// loan or property account an ordinary group doesn't.
    func testMortgagePaymentGroupGetsTheLine() throws {
        let text = """
        "Date","Description","Original Description","Amount","Transaction Type","Category","Account Name","Labels","Notes"
        "10/01/2026","MORTGAGE PMT","ROCKET MORTGAGE PMT","2,150.00","debit","Transfer","Chase Checking","",""
        "10/03/2026","Venmo","VENMO","20.00","debit","Transfer","Chase Checking","",""
        """
        let checking = Account(name: "Chase Checking", type: .checking)
        let withLoan = ImportExisting(accounts: [checking, Account(name: "Mortgage", type: .loan)], categories: [], transactions: [])
        let plan = ImportFixtures.plan(text, .mint, existing: withLoan)
        XCTAssertEqual(plan.unpairedGroups.map(\.aboutALoanOrProperty), [true, false])
        XCTAssertTrue(plan.unpairedGroups.allSatisfy { $0.otherAccountId == nil })
        let without = ImportFixtures.plan(text, .mint, existing: ImportExisting(accounts: [checking], categories: [], transactions: []))
        XCTAssertEqual(without.unpairedGroups.map(\.aboutALoanOrProperty), [false, false])
    }

    // MARK: ACC-27 — positions preset of the account's brokerage

    func testPositionsPresetOfTheInstitutionIsListedFirst() {
        XCTAssertEqual(PositionsPreset.matching(institution: "Fidelity"), .fidelity)
        XCTAssertEqual(PositionsPreset.matching(institution: "Charles Schwab"), .schwab)
        XCTAssertEqual(PositionsPreset.matching(institution: "wells  fargo"), .wellsFargo)
        XCTAssertNil(PositionsPreset.matching(institution: "Robinhood"))
        XCTAssertNil(PositionsPreset.matching(institution: "Other"), "never the generic preset")
        let all: [PositionsPreset] = [.fidelity, .wellsFargo, .chase, .schwab, .vanguard, .generic]
        XCTAssertEqual(PositionsPreset.ordered(all, institutions: ["Vanguard"]), [.vanguard, .fidelity, .wellsFargo, .chase, .schwab, .generic])
        XCTAssertEqual(PositionsPreset.ordered(all, institutions: ["Robinhood", ""]), all)
    }
}

/// A3 review: "What you owed at the start" for cards and loans — positive, stored −value; existing
/// accounts' stored values unchanged unless the field is edited.
final class OpeningBalanceEntryTests: XCTestCase {
    func testOweFieldIsPositiveAndStoredNegative() {
        var new = OpeningBalanceEntry(stored: nil)
        XCTAssertNil(new.shown(for: .creditCard))
        XCTAssertEqual(new.value(for: .creditCard), 0)
        new.set(TestSupport.dec("803.10"), for: .creditCard)
        XCTAssertEqual(new.value(for: .creditCard), TestSupport.dec("-803.10"))
        XCTAssertEqual(new.value(for: .loan), TestSupport.dec("-803.10"))
        XCTAssertEqual(new.value(for: .checking), TestSupport.dec("803.10"))
        new.set(-25, for: .creditCard)
        XCTAssertEqual(new.value(for: .creditCard), 25, "a typed negative is a credit")
        XCTAssertTrue(OpeningBalanceEntry.asksWhatYouOwed(.loan))
        XCTAssertFalse(OpeningBalanceEntry.asksWhatYouOwed(.property))
    }

    func testExistingStoredValueIsShownAsOweAndKeptExactly() {
        var card = OpeningBalanceEntry(stored: TestSupport.dec("-200.55"))
        XCTAssertEqual(card.shown(for: .creditCard), TestSupport.dec("200.55"))
        card.set(TestSupport.dec("200.55"), for: .creditCard)   // the field writing its text back
        XCTAssertFalse(card.edited)
        XCTAssertEqual(card.value(for: .creditCard), TestSupport.dec("-200.55"))
        XCTAssertEqual(card.value(for: .checking), TestSupport.dec("-200.55"), "a type change alone never flips the sign")
        XCTAssertEqual(card.shown(for: .checking), TestSupport.dec("-200.55"))
        card.set(300, for: .creditCard)
        XCTAssertEqual(card.value(for: .creditCard), -300)
        // A loan's untouched stored value too, in every type's terms (Guardrails review C18).
        let loan = OpeningBalanceEntry(stored: -5000)
        XCTAssertEqual(loan.shown(for: .loan), 5000)
        for type in AccountType.allCases { XCTAssertEqual(loan.value(for: type), -5000, "\(type)") }
    }
}
