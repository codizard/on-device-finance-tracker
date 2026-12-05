import XCTest
@testable import FinanceCore

/// MERCH1 in the import plan: "Clean up names" changes only the names an import writes. Duplicate
/// keys (IMP-24), overlapping files (IMP-45), look-alikes (IMP-25) and the unpaired-transfer groups
/// (IMP-22) keep using the file's ORIGINAL text, so the same file imported again adds nothing.
final class MerchantCleanImportTests: XCTestCase {
    typealias F = ImportFixtures

    let card = Account(name: "Card", type: .creditCard)

    func rows(_ file: String, _ format: ImportFormat) throws -> [ImportedRow] {
        let parsed = ImportParser.parse(try F.table(file), format: format, calendar: F.calendar, now: F.now)
        return parsed.rows.map { var r = $0; r.accountName = "Card"; return r }
    }

    func plan(_ rows: [ImportedRow], _ format: ImportFormat, existing: ImportExisting, clean: Bool?) -> ImportPlan {
        var c = ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: rows, existing: existing))
        c.targets[ImportPlan.fileAccountKey("Card")] = .existing(card.id)
        c.cleanNames = clean
        return ImportPlan.make(format: format, rows: rows, unreadable: [], choices: c, existing: existing,
                               calendar: F.calendar, now: F.now)
    }

    func row(_ d: String, _ i: Int) -> ImportedRow {
        ImportedRow(line: i + 2, date: F.now, amount: 5, type: .expense, description: d, categoryPath: "", accountName: "Card",
                    toAccountName: "", notes: "", tags: [], marker: nil, owner: "")
    }

    var empty: ImportExisting { ImportExisting(accounts: [card], categories: [], transactions: []) }

    func testCleaningWritesReadableNamesAndShowsTheOriginal() throws {
        let r = try rows("chase-card.csv", .chaseCard)
        let p = plan(r, .chaseCard, existing: empty, clean: nil)
        XCTAssertTrue(p.cleansNames, "on by default for a bank download")
        XCTAssertTrue(p.transactions.contains { $0.merchant == "Whole Foods" })
        XCTAssertTrue(p.transactions.contains { $0.merchant == "Starbucks" })
        XCTAssertFalse(p.transactions.contains { $0.merchant == "WHOLEFDS SJC #10234" })
        let wf = try XCTUnwrap(p.cleanedNames.first { $0.cleaned == "Whole Foods" })
        XCTAssertEqual(wf.original, "WHOLEFDS SJC #10234")
        XCTAssertEqual(wf.rowCount, 1)
        // Off: the file's text, and the same list (the preview offers the switch from it).
        let off = plan(r, .chaseCard, existing: empty, clean: false)
        XCTAssertFalse(off.cleansNames)
        XCTAssertTrue(off.transactions.contains { $0.merchant == "WHOLEFDS SJC #10234" })
        XCTAssertEqual(off.cleanedNames, p.cleanedNames)
        // Only the name differs.
        XCTAssertEqual(off.transactions.count, p.transactions.count)
        for (a, b) in zip(off.transactions, p.transactions) {
            var b2 = b
            b2.merchant = a.merchant
            b2.id = a.id
            XCTAssertEqual(a, b2)
        }
    }

    /// Cleaning never changes what the plan counts as already there, overlapping or unpaired — the
    /// keys are the file's text.
    func testCleaningNeverChangesDuplicateKeysOrGroups() throws {
        let r = try rows("chase-card.csv", .chaseCard)
        let first = plan(r, .chaseCard, existing: empty, clean: false)
        let saved = F.applied(first, to: empty)
        let on = plan(r, .chaseCard, existing: saved, clean: true)
        let off = plan(r, .chaseCard, existing: saved, clean: false)
        XCTAssertEqual(on.transactions, [])
        XCTAssertEqual(on.alreadyThere, off.alreadyThere)
        XCTAssertEqual(on.alreadyThere.map(\.description), off.alreadyThere.map(\.description))
        XCTAssertTrue(on.alreadyThere.contains { $0.description == "WHOLEFDS SJC #10234" }, "the file's text is listed")
        XCTAssertEqual(on.unpairedGroups, off.unpairedGroups)
        XCTAssertEqual(on.lookAlikes, off.lookAlikes)
        let fresh = plan(r, .chaseCard, existing: empty, clean: true)
        let freshOff = plan(r, .chaseCard, existing: empty, clean: false)
        XCTAssertFalse(fresh.unpairedGroups.isEmpty, "the card payment has no other side in the file")
        XCTAssertEqual(fresh.unpairedGroups.map(\.id), freshOff.unpairedGroups.map(\.id))
        for g in fresh.unpairedGroups {
            XCTAssertEqual(g.id, MerchantSuggester.caseKey(g.description), "group key = caseKey of the original")
            XCTAssertTrue(r.contains { $0.description == g.description })
        }
        // IMP-45: two overlapping files — the same rows are "in another file", cleaning or not.
        let twoFiles = [ImportPlanFile(name: "a.csv", format: .chaseCard, rows: r, unreadable: []),
                        ImportPlanFile(name: "b.csv", format: .chaseCard, rows: r.map { var x = $0; x.file = 1; return x },
                                       unreadable: [])]
        func both(_ clean: Bool) -> ImportPlan {
            var c = ImportPlan.defaultChoices(fileAccounts: ImportPlan.fileAccounts(rows: r, existing: empty))
            c.targets[ImportPlan.fileAccountKey("Card")] = .existing(card.id)
            c.cleanNames = clean
            return ImportPlan.make(files: twoFiles, choices: c, existing: empty, calendar: F.calendar, now: F.now)
        }
        XCTAssertEqual(both(true).inOtherFile, both(false).inOtherFile)
        XCTAssertEqual(both(true).transactions.count, fresh.transactions.count)
        // The store fingerprint (IMP-GR-12) is of the store, never of the plan's choices.
        XCTAssertEqual(saved.fingerprint, F.applied(off, to: saved).fingerprint)
    }

    /// Imported cleaned → the same file again (switch on or off) adds nothing; rows cleaned later in the
    /// app (Clean Names…) are still found too.
    func testReimportingTheSameFileAddsNothing() throws {
        let r = try rows("chase-card.csv", .chaseCard)
        let first = plan(r, .chaseCard, existing: empty, clean: true)
        XCTAssertFalse(first.transactions.isEmpty)
        let saved = F.applied(first, to: empty)
        XCTAssertEqual(plan(r, .chaseCard, existing: saved, clean: true).transactions, [])
        XCTAssertEqual(plan(r, .chaseCard, existing: saved, clean: false).transactions, [])
        XCTAssertEqual(plan(r, .chaseCard, existing: saved, clean: true).alreadyThere.count, first.transactions.count)

        let raw = F.applied(plan(r, .chaseCard, existing: empty, clean: false), to: empty)
        var cleanedLater = raw
        let proposals = MerchantCleaner.proposals(for: raw.transactions)
        XCTAssertFalse(proposals.isEmpty)
        for p in proposals {
            if let i = cleanedLater.transactions.firstIndex(where: { $0.id == p.id }) { cleanedLater.transactions[i].merchant = p.to }
        }
        XCTAssertEqual(plan(r, .chaseCard, existing: cleanedLater, clean: false).transactions, [])
        XCTAssertEqual(plan(r, .chaseCard, existing: cleanedLater, clean: true).transactions, [])
        // Several identical rows: a multiset, each saved row taken once.
        let doubled = r + r.map { var x = $0; x.line += 100; return x }
        let twice = plan(doubled, .chaseCard, existing: saved, clean: true)
        XCTAssertEqual(twice.transactions.count, first.transactions.count, "the extra copies are new rows")
    }

    func testDefaultPerFormat() {
        XCTAssertEqual(ImportFormat.chaseCard.cleansNamesByDefault, true)
        XCTAssertEqual(ImportFormat.wellsFargo.cleansNamesByDefault, true)
        XCTAssertEqual(ImportFormat.amex.cleansNamesByDefault, true)
        XCTAssertEqual(ImportFormat(id: "ofx").cleansNamesByDefault, true)
        XCTAssertEqual(ImportFormat(id: "qif").cleansNamesByDefault, true)
        XCTAssertEqual(ImportFormat.native.cleansNamesByDefault, false)
        XCTAssertEqual(ImportFormat.monarch.cleansNamesByDefault, false)
        XCTAssertEqual(ImportFormat.mint.cleansNamesByDefault, false)
        XCTAssertEqual(ImportFormat.ynab.cleansNamesByDefault, false)
        XCTAssertEqual(ImportFormat.copilot.cleansNamesByDefault, false)
        XCTAssertEqual(ImportFormat.rocketMoney.cleansNamesByDefault, false)
        XCTAssertEqual(ImportFormat.empower.cleansNamesByDefault, false)
        XCTAssertNil(ImportFormat.custom.cleansNamesByDefault)
        let raw = ImportPlanFile(name: "x", format: .custom, rows: [
            "SQ *BLUE BOTTLE", "UBER *TRIP", "NETFLIX.COM", "Rent",
        ].enumerated().map { i, d in row(d, i) },
                                 unreadable: [])
        XCTAssertTrue(raw.cleansNamesByDefault)
        let typed = ImportPlanFile(name: "x", format: .custom, rows: ["Blue Bottle", "Uber", "Netflix", "Rent"].enumerated().map { i, d in
            row(d, i)
        }, unreadable: [])
        XCTAssertFalse(typed.cleansNamesByDefault)
    }

    /// Migration exports keep their names (off by default), and a transfer's text is never cleaned.
    func testNativeFileIsNotCleanedAndTransfersKeepTheirText() throws {
        let checking = Account(name: "Checking", type: .checking)
        let e = ImportExisting(accounts: [card, checking], categories: [], transactions: [])
        let text = "date,type,amount,merchant,category,account,to_account,notes,tags\n"
            + "2025-09-01,expense,4.50,STARBUCKS #12,,Card,,,\n"
            + "2025-09-02,transfer,100,ONLINE TRANSFER 123456,,Checking,Card,,\n"
        let p = F.plan(text, .native, existing: e)
        XCTAssertFalse(p.cleansNames)
        XCTAssertEqual(p.transactions.map(\.merchant), ["STARBUCKS #12", "ONLINE TRANSFER 123456"])
        let on = F.plan(text, .native, existing: e) { c, _ in c.cleanNames = true }
        XCTAssertEqual(on.transactions.map(\.merchant), ["Starbucks", "ONLINE TRANSFER 123456"])
        XCTAssertEqual(on.cleanedNames.map(\.original), ["STARBUCKS #12"])
    }
}
