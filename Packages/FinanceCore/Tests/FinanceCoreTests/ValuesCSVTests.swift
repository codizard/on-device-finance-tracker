import XCTest
@testable import FinanceCore

/// Values CSV export / import and the values import plan (docs/requirements/PORTFOLIO.md §14.7.4,
/// PORT-P2-21…24, P2-GR-14).
final class ValuesCSVTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let now = TestSupport.date(2026, 10, 15, 15)
    private func dec(_ s: String) -> Decimal { TestSupport.dec(s) }
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { TestSupport.date(y, m, d, 12) }

    private let brokerage = Account(name: "Brokerage", type: .investment, sortOrder: 1, investmentKindRaw: "brokerage")
    private let k401 = Account(name: "401(k)", type: .investment, sortOrder: 2, investmentKindRaw: "retirement401k")
    private let checking = Account(name: "Checking", type: .checking, sortOrder: 0)

    // MARK: Export

    func testExportIsOldestFirstPlainAndRFC4180() {
        let old = Account(name: "Closed, \"IRA\"", type: .investment, isArchived: true)
        let vs = [Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: dec("1234.50"), note: "Q3"),
                  Valuation(accountId: old.id, date: day(2025, 1, 2), value: 7, note: "line1\nline2"),
                  Valuation(accountId: k401.id, date: day(2026, 9, 30), value: dec("0.1"))]
        let csv = ValuesCSV.export(valuations: vs, accounts: [brokerage, k401, old], calendar: cal)
        XCTAssertEqual(csv, "date,account,value,note\r\n"
                       + "2025-01-02,\"Closed, \"\"IRA\"\"\",7,\"line1\nline2\"\r\n"
                       + "2026-09-30,401(k),0.1,\r\n"
                       + "2026-09-30,Brokerage,1234.5,Q3\r\n")
    }

    func testHoldingsExportKeepsStoredTextExactly() {
        let v = Valuation(accountId: brokerage.id, date: day(2026, 10, 12), value: 10)
        let hs = [Holding(valuationId: v.id, accountId: brokerage.id, symbol: "VXUS", name: "Intl, ETF",
                          quantityText: "0.123456789012", priceText: "61.3400", value: dec("7.57"),
                          costBasisText: "98765432109876543210.123456789012345678", sortOrder: 1),
                  Holding(valuationId: v.id, accountId: brokerage.id, symbol: "SPAXX", value: dec("2.43"), kindRaw: "cash", sortOrder: 0),
                  Holding(valuationId: UUID(), accountId: brokerage.id, symbol: "ORPH", value: 1, kindRaw: "futureKind")]
        let csv = ValuesCSV.exportHoldings(holdings: hs, valuations: [v], accounts: [brokerage], calendar: cal)
        let rows = CSVCodec.decode(csv)
        XCTAssertEqual(rows[0], ValuesCSV.holdingsHeader)
        XCTAssertEqual(rows[1], ["2026-10-12", "Brokerage", "SPAXX", "", "cash", "", "", "2.43", ""])
        XCTAssertEqual(rows[2], ["2026-10-12", "Brokerage", "VXUS", "Intl, ETF", "security", "0.123456789012", "61.3400", "7.57",
                                 "98765432109876543210.123456789012345678"])
        XCTAssertEqual(rows[3], ["", "Brokerage", "ORPH", "", "futureKind", "", "", "1", ""], "an orphan comes last, no date")
    }

    // MARK: Parse

    func testParseNativeAndValidation() {
        let text = """
        Date,Account,Value,Note
        2026-09-30,Brokerage,"$1,234.567",Q3
        9/1/2026,  Brokerage  ,1000,
        2026-10-16,Brokerage,5,
        2026-10-01,Brokerage,-5,
        2026-10-01,,5,
        bad,Brokerage,5,
        2026-10-01,Brokerage,abc,
        2026-10-01,Brokerage,,

        """
        let f = ValuesCSV.parse(text: text, preset: .native, calendar: cal, now: now)
        XCTAssertNil(f.failure)
        XCTAssertEqual(f.rows.map(\.line), [2, 3])
        XCTAssertEqual(f.rows.map(\.value), [dec("1234.57"), 1000])
        XCTAssertEqual(f.rows.map(\.accountName), ["Brokerage", "Brokerage"])
        XCTAssertEqual(f.rows.map { TestSupport.ymd($0.day) }, ["2026-09-30", "2026-09-01"])
        XCTAssertEqual(f.rows.map(\.note), ["Q3", ""])
        XCTAssertEqual(f.skipped.map(\.row), [4, 5, 6, 7, 8, 9])
        XCTAssertEqual(f.skipped[0].reason, "The date 2026-10-16 is in the future")
        XCTAssertEqual(f.skipped[1].reason, "A value can't be negative (-5)")
        XCTAssertEqual(f.skipped[2].reason, "No account")
        XCTAssertEqual(f.skipped[3].reason, "Invalid date 'bad'")
        XCTAssertEqual(f.skipped[5].reason, "No value")
    }

    func testMonarchBalancesPresetAndMissingColumns() {
        let monarch = "Date,Balance,Account\n2026-09-30,52000.10,Brokerage\n"
        let f = ValuesCSV.parse(text: monarch, preset: .monarchBalances, calendar: cal, now: now)
        XCTAssertEqual(f.rows.map(\.value), [dec("52000.1")])
        let wrong = ValuesCSV.parse(text: monarch, preset: .native, calendar: cal, now: now)
        XCTAssertEqual(wrong.rows, [])
        XCTAssertEqual(wrong.failure, "No values found in this file for the This app format.")
        XCTAssertEqual(wrong.skipped, [SkippedRow(row: 1, reason: "The first row needs the columns date, account and value")])
        XCTAssertNotNil(ValuesCSV.parse(text: "", preset: .native, calendar: cal, now: now).failure)
    }

    // MARK: Plan

    private func plan(_ text: String, valuations: [Valuation] = [], holdings: [Holding] = [],
                      accounts: [Account]? = nil) -> ValuesImportPlan {
        ValuesImportPlan.make(file: ValuesCSV.parse(text: text, preset: .native, calendar: cal, now: now),
                              accounts: accounts ?? [brokerage, k401, checking], valuations: valuations,
                              holdings: holdings, calendar: cal)
    }

    /// Backlog 7 (2026-11-08): a sample value isn't "yours". The summary, header, footer, keep-all title
    /// and hint say "sample data" for sample rows; a sample value equal to the file's is adopted (only
    /// its id, in `Changes.adopt`), a user's equal value is not; without sample ids nothing changes.
    func testSampleValuesAreSaidSoAndAnEqualOneIsAdopted() throws {
        let sameSample = Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: 100)
        let sameMine = Valuation(accountId: brokerage.id, date: day(2026, 7, 31), value: 70)
        let differsSample = Valuation(accountId: brokerage.id, date: day(2026, 8, 31), value: 90)
        let differsMine = Valuation(accountId: brokerage.id, date: day(2026, 6, 30), value: 60)
        let text = """
        date,account,value,note
        2026-09-30,Brokerage,100,
        2026-07-31,Brokerage,70,
        2026-08-31,Brokerage,95,
        2026-06-30,Brokerage,65,
        """
        let p = plan(text, valuations: [sameSample, sameMine, differsSample, differsMine])
        XCTAssertEqual(p.alreadyThereIds, [sameSample.id, sameMine.id])
        let samples: Set<UUID> = [sameSample.id, differsSample.id]
        XCTAssertEqual(p.summary, "0 to add · 2 already there · 2 differ from yours", "no sample ids: as before")
        XCTAssertEqual(p.summary(skippedNewAccounts: [], sampleIds: samples),
                       "0 to add · 2 already there (1 sample value becomes yours) · 2 differ (1 from yours, 1 from the sample data)")
        XCTAssertEqual(p.differencesHeader(sampleIds: samples), "Different from yours or the sample data (2)")
        XCTAssertEqual(p.differencesHeader(), "Different from yours (2)")
        XCTAssertEqual(p.keepAllTitle(sampleIds: samples), "Keep the current values for all 2")
        XCTAssertEqual(p.keepAllTitle(), "Keep yours for all 2")
        XCTAssertTrue(p.differencesFooter(sampleIds: samples).contains("A sample value you switch on becomes yours"))
        XCTAssertEqual(p.differencesFooter(), "Each value stays as you have it unless you switch it on to use the file's value.")
        // Only sample differences.
        let onlySample = plan(text, valuations: [sameMine, differsSample])
        XCTAssertEqual(onlySample.differencesHeader(sampleIds: samples), "Different from the sample data (1)")
        XCTAssertEqual(onlySample.keepAllTitle(sampleIds: samples), "Keep the sample values for all 1")
        XCTAssertTrue(onlySample.summary(skippedNewAccounts: [], sampleIds: samples).hasSuffix("1 differs from the sample data"))
        XCTAssertEqual(onlySample.nothingToChangeHint(sampleIds: samples), nil, "two lines still add")

        // Adopt: only the equal SAMPLE value, and nothing else changes because of it.
        let c = p.changes(sampleIds: samples, accounts: [brokerage], calendar: cal, now: now)
        XCTAssertEqual(c.adopt, [sameSample.id])
        XCTAssertEqual(c.updates, [])
        XCTAssertEqual(c.inserts, [])
        XCTAssertFalse(c.isEmpty, "an adopt alone is a change (Import is on)")
        XCTAssertEqual(p.nothingToChangeHint(sampleIds: samples), nil)
        XCTAssertTrue(p.changes(accounts: [brokerage], calendar: cal, now: now).isEmpty, "without sample ids: nothing")
        XCTAssertEqual(p.nothingToChangeHint(), "Nothing to change: every value is already there or kept as yours.")
        // Only a sample DIFFERENCE kept: "kept as it is".
        let keptSample = plan(text, valuations: [sameMine, differsSample, differsMine,
                                                 Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: 100)])
        XCTAssertEqual(keptSample.nothingToChangeHint(sampleIds: [differsSample.id]),
                       "Nothing to change: every value is already there or kept as it is.")
    }

    func testPlanAddSameDifferProtectedSkipAndDuplicates() throws {
        let same = Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: 100, updatedAt: day(2026, 9, 30))
        let differs = Valuation(accountId: brokerage.id, date: day(2026, 8, 31), value: 90, note: "mine")
        let imported = Valuation(accountId: k401.id, date: day(2026, 9, 30), value: 50, sourceRaw: "positionsFile")
        let holding = Holding(valuationId: imported.id, accountId: k401.id, value: 50)
        let text = """
        date,account,value,note
        2026-09-30,brokerage,100.00,
        2026-08-31,Brokerage,95,from file
        2026-09-30,401(k),60,
        2026-07-31,Brokerage,80,first
        2026-07-31,Brokerage,81,second
        2026-09-30,Checking,5,
        2026-09-30,Roth IRA,1000,
        2026-08-31,Roth IRA,900,
        """
        let p = plan(text, valuations: [same, differs, imported], holdings: [holding])
        XCTAssertEqual(p.alreadyThere, 1)
        XCTAssertEqual(p.differences.map(\.line), [3])
        XCTAssertEqual(p.differences[0].existing, differs)
        XCTAssertEqual(p.differences[0].fileValue, 95)
        XCTAssertEqual(p.additions.map(\.line), [6, 8, 9])
        XCTAssertEqual(p.newAccounts, [.init(name: "Roth IRA", kind: .rothIRA, valueCount: 2)])
        XCTAssertEqual(p.skipped, [SkippedRow(row: 4, reason: "Has holdings from a file; re-import positions instead"),
                                   SkippedRow(row: 5, reason: "Line 6 has a later value for Brokerage on this day"),
                                   SkippedRow(row: 7, reason: "Checking is not an investment account")])
        XCTAssertEqual(p.summary, "3 to add · 1 already there · 1 differs from yours")

        // Default: keep yours — nothing of yours changes (P2-GR-14).
        let keep = p.changes(accounts: [brokerage, k401, checking], calendar: cal, now: now)
        XCTAssertEqual(keep.updates, [])
        XCTAssertEqual(keep.inserts.count, 3)
        XCTAssertTrue(keep.inserts.allSatisfy { $0.sourceRaw == "valuesFile" && $0.id != same.id && $0.id != differs.id })
        XCTAssertEqual(keep.newAccounts.map(\.name), ["Roth IRA"])
        XCTAssertEqual(keep.newAccounts[0].investmentKind, .rothIRA)
        XCTAssertEqual(keep.newAccounts[0].sortOrder, 3)
        XCTAssertEqual(keep.inserts.first { $0.value == 81 }?.note, "second")

        // The user's choice: the file's value for that row — in place, same id; note kept when the file's is empty.
        let use = p.changes(useFileFor: [3], accounts: [brokerage, k401, checking], calendar: cal, now: now)
        let u = try XCTUnwrap(use.updates.first)
        XCTAssertEqual([u.id, u.accountId], [differs.id, brokerage.id])
        XCTAssertEqual(u.value, 95)
        XCTAssertEqual(u.note, "mine", "the user's note is never replaced")
        XCTAssertEqual(u.sourceRaw, "valuesFile")
        XCTAssertEqual(u.updatedAt, now)
        XCTAssertEqual(u.createdAt, differs.createdAt)

        // Skipping the new account drops its values.
        let skip = p.changes(skippedNewAccounts: ["roth ira"], accounts: [brokerage, k401, checking], calendar: cal, now: now)
        XCTAssertEqual(skip.newAccounts, [])
        XCTAssertEqual(skip.inserts.map(\.value), [81])
    }

    /// Guardrails review (P2b): a values import never changes a non-empty user note — neither an
    /// empty file note wipes it nor a non-empty file note replaces it; an empty user note takes the
    /// file's.
    func testUserNotesAreNeverChanged() throws {
        let mine = Valuation(accountId: brokerage.id, date: day(2026, 8, 31), value: 90, note: "my note")
        let empty = Valuation(accountId: brokerage.id, date: day(2026, 7, 31), value: 70)
        let text = "date,account,value,note\n2026-08-31,Brokerage,95,\n2026-07-31,Brokerage,75,file note\n"
        for fileNote in ["", "other note"] {
            let t = fileNote.isEmpty ? text : text.replacingOccurrences(of: "95,\n", with: "95,\(fileNote)\n")
            let p = plan(t, valuations: [mine, empty])
            let c = p.changes(useFileFor: Set(p.differences.map(\.line)), accounts: [brokerage], calendar: cal, now: now)
            let byId = Dictionary(c.updates.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            XCTAssertEqual(byId[mine.id]?.note, "my note", "file note '\(fileNote)'")
            XCTAssertEqual(byId[mine.id]?.value, 95)
            XCTAssertEqual(byId[empty.id]?.note, "file note", "an empty note takes the file's")
        }
    }

    /// Skipped lines are numbered as a text editor shows them, after blank lines and multi-line notes.
    func testSkippedLineNumbersArePhysical() {
        let text = "date,account,value,note\n\n2026-09-30,Brokerage,1,\"two\nlines\"\n\n2026-09-29,Brokerage,abc,\n"
        let f = ValuesCSV.parse(text: text, preset: .native, calendar: cal, now: now)
        XCTAssertEqual(f.rows.map(\.line), [3])
        XCTAssertEqual(f.rows.first?.note, "two\nlines")
        XCTAssertEqual(f.skipped.map(\.row), [6])
    }

    func testAmbiguousAndArchivedNames() {
        let twin = Account(name: "Brokerage", type: .investment)
        XCTAssertEqual(plan("date,account,value\n2026-09-30,Brokerage,1\n", accounts: [brokerage, twin]).skipped.map(\.reason),
                       ["More than one account is named Brokerage"])
        let archived = Account(name: "Brokerage", type: .investment, isArchived: true)
        // An active and an archived account of one name: ambiguous too — the archived account's
        // exported history must not pour into the active one (sign-off, P2b).
        let p = plan("date,account,value\n2026-09-30,Brokerage,1\n", accounts: [brokerage, archived])
        XCTAssertEqual(p.additions, [])
        XCTAssertEqual(p.skipped.map(\.reason), ["More than one account is named Brokerage"])
        let onlyArchived = plan("date,account,value\n2026-09-30,Brokerage,1\n", accounts: [archived])
        XCTAssertEqual(onlyArchived.additions.map(\.accountId), [archived.id], "archived history can be backfilled")
    }

    /// PORT-P2-24: export → import into a store with the same accounts and no values recreates every
    /// value (date, account, value, note).
    func testExportImportRoundTrip() {
        let archived = Account(name: "Old IRA", type: .investment, isArchived: true)
        let accounts = [brokerage, k401, archived]
        let vs = [Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: dec("98765.43"), note: "Q3, \"final\""),
                  Valuation(accountId: brokerage.id, date: day(2026, 8, 31), value: 0),
                  Valuation(accountId: k401.id, date: day(2025, 12, 31), value: dec("123456789012.34")),
                  Valuation(accountId: archived.id, date: day(2024, 6, 1), value: dec("0.01"), note: "ünï"),
                  // Notes come back exactly, spaces and a trailing line break included (Guardrails NIT, P2b).
                  Valuation(accountId: archived.id, date: day(2024, 5, 1), value: 1, note: "  padded  "),
                  Valuation(accountId: archived.id, date: day(2024, 4, 1), value: 2, note: "line\n")]
        let csv = ValuesCSV.export(valuations: vs, accounts: accounts, calendar: cal)
        let p = ValuesImportPlan.make(file: ValuesCSV.parse(text: csv, preset: .native, calendar: cal, now: now),
                                      accounts: accounts, valuations: [], holdings: [], calendar: cal)
        XCTAssertEqual(p.skipped, [])
        let c = p.changes(accounts: accounts, calendar: cal, now: now)
        XCTAssertEqual(c.newAccounts, [])
        func key(_ v: Valuation) -> String { "\(TestSupport.ymd(v.date))|\(v.accountId)|\(v.value)|\(v.note)" }
        XCTAssertEqual(Set(c.inserts.map(key)), Set(vs.map(key)))
        XCTAssertEqual(c.inserts.count, vs.count)
    }

    // MARK: Preview follow-ups (P2b review NITs)

    /// The "To add" list is grouped by account (id, else the name key) with the first spelling; a
    /// switched-off new account's values are neither listed nor counted in the summary.
    func testAdditionGroupsAndSwitchedOffNewAccounts() {
        let text = """
        date,account,value,note
        2026-07-15,Roth IRA,1,
        2026-06-15,brokerage,2,
        2026-09-15,roth  ira,3,
        2026-05-15,Brokerage,4,
        2026-08-15,HSA,5,
        """
        let p = plan(text)
        XCTAssertEqual(p.newAccounts.map(\.name), ["Roth IRA", "HSA"])
        let groups = p.additionGroups()
        XCTAssertEqual(groups.map(\.name), ["Roth IRA", "Brokerage", "HSA"])
        XCTAssertEqual(groups.map(\.count), [2, 2, 1])
        XCTAssertEqual(groups.map(\.isNew), [true, false, true])
        XCTAssertEqual(groups[0].firstDay, day(2026, 7, 15))
        XCTAssertEqual(groups[0].lastDay, day(2026, 9, 15))
        XCTAssertEqual(groups[1].accountId, brokerage.id)
        XCTAssertEqual(groups[1].firstDay, day(2026, 5, 15))
        XCTAssertEqual(p.summary, "5 to add · 0 already there · 0 differ from yours")

        let off: Set<String> = ["roth ira"]
        XCTAssertEqual(p.additions(skippedNewAccounts: off).map(\.line), [3, 5, 6])
        XCTAssertEqual(p.additionGroups(skippedNewAccounts: off).map(\.name), ["Brokerage", "HSA"])
        XCTAssertEqual(p.summary(skippedNewAccounts: off), "3 to add · 0 already there · 0 differ from yours")
        // The summary counts exactly what would be inserted.
        let c = p.changes(skippedNewAccounts: off, accounts: [brokerage, k401, checking], calendar: cal, now: now)
        XCTAssertEqual(c.inserts.count, 3)
        XCTAssertNil(p.nothingToChangeHint(skippedNewAccounts: off))
    }

    /// The hint under a disabled Import names the cause.
    func testNothingToChangeHintByCause() {
        let skippedOnly = plan("date,account,value,note\n2026-09-30,Checking,5,\n")
        XCTAssertEqual(skippedOnly.nothingToChangeHint(), "Nothing to import: every line was skipped (see Skipped lines).")

        let newOnly = plan("date,account,value,note\n2026-09-30,Roth IRA,5,\n2026-09-30,Checking,5,\n")
        XCTAssertNil(newOnly.nothingToChangeHint())
        XCTAssertEqual(newOnly.nothingToChangeHint(skippedNewAccounts: ["roth ira"]),
                       "Nothing to import: the new accounts are switched off.")

        let mine = Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: 100)
        let kept = plan("date,account,value,note\n2026-09-30,Brokerage,90,\n2026-09-30,Roth IRA,5,\n", valuations: [mine])
        XCTAssertEqual(kept.nothingToChangeHint(skippedNewAccounts: ["roth ira"]),
                       "Nothing to change: every value is already there or kept as yours.")
        XCTAssertNil(kept.nothingToChangeHint(useFileFor: [2], skippedNewAccounts: ["roth ira"]))

        let there = plan("date,account,value,note\n2026-09-30,Brokerage,100,\n", valuations: [mine])
        XCTAssertEqual(there.nothingToChangeHint(), "Nothing to change: every value is already there or kept as yours.")
    }

    /// Grouping existing values by account and day once gives exactly the plan of filtering every
    /// value per row (`ValueHistory.existing` over all values), ties on a day included.
    func testPlanWithManyValuesMatchesThePerRowLookup() {
        var values: [Valuation] = []
        var lines = ["date,account,value,note"]
        for m in 1...9 {
            for d in [1, 15, 28] {
                for (i, a) in [brokerage, k401].enumerated() {
                    let v = Valuation(accountId: a.id, date: day(2026, m, d), value: Decimal(m * 100 + d + i),
                                      updatedAt: day(2026, m, d))
                    values.append(v)
                    if d == 15 {
                        // A second value on the same day (newer): the day's winner must not change.
                        values.append(Valuation(accountId: a.id, date: TestSupport.date(2026, m, d, 18),
                                                value: Decimal(m * 100 + d + i + 1), updatedAt: day(2026, m, d + 1)))
                    }
                    let fileValue = d == 1 ? m * 100 + d + i : m * 100 + d + i + 7
                    lines.append(String(format: "2026-%02d-%02d,%@,%d,", m, d, a.name, fileValue))
                    lines.append(String(format: "2026-%02d-%02d,%@,%d,", m, d + 1, a.name, fileValue))
                }
            }
        }
        let p = plan(lines.joined(separator: "\n"), valuations: values)
        let accounts = [brokerage, k401]
        var same = 0
        var differing: [Int: Valuation] = [:]
        var added: [Int] = []
        for r in ValuesCSV.parse(text: lines.joined(separator: "\n"), preset: .native, calendar: cal, now: now).rows {
            let a = accounts.first { $0.name == r.accountName }!
            if let e = ValueHistory.existing(accountId: a.id, family: .value, day: r.day, valuations: values, calendar: cal) {
                if Valuation.normalize(e.value) == r.value { same += 1 } else { differing[r.line] = e }
            } else {
                added.append(r.line)
            }
        }
        XCTAssertEqual(p.alreadyThere, same)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: p.differences.map { ($0.line, $0.existing) }), differing)
        XCTAssertEqual(p.additions.map(\.line), added)
        XCTAssertGreaterThan(same, 0)
        XCTAssertGreaterThan(differing.count, 0)
        XCTAssertGreaterThan(added.count, 0)
    }

    /// A note of only spaces is no note (it never fills an empty note of yours with spaces).
    func testBlankNoteIsNoNote() {
        let f = ValuesCSV.parse(text: "date,account,value,note\n2026-09-30,Brokerage,1,   \n2026-09-29,Brokerage,2,\" \t \"\n",
                                preset: .native, calendar: cal, now: now)
        XCTAssertEqual(f.rows.map(\.note), ["", ""])
    }

    // MARK: Balance updates (A2, ACC-18, ACC-GR-13, -16, -17)

    /// ACC-GR-17: the values and holdings exports carry value-family points only; balance updates
    /// (of any account, any sign) are left out and counted for the result line; export → import is
    /// still lossless for the values.
    func testExportsLeaveOutBalanceUpdates() {
        let typeChanged = Account(name: "Was checking", type: .investment, sortOrder: 4)
        let vs = [Valuation(accountId: brokerage.id, date: day(2026, 9, 30), value: dec("1234.50")),
                  Valuation(accountId: checking.id, date: day(2026, 9, 30), value: dec("-1203.10"), sourceRaw: Valuation.balanceSource),
                  Valuation(accountId: typeChanged.id, date: day(2026, 9, 1), value: 80, sourceRaw: Valuation.balanceSource),
                  Valuation(accountId: typeChanged.id, date: day(2026, 9, 1), value: 90),
                  Valuation(accountId: checking.id, date: day(2026, 8, 1), value: 5, sourceRaw: "balanceScreenshot")]
        let csv = ValuesCSV.export(valuations: vs, accounts: [brokerage, checking, typeChanged], calendar: cal)
        XCTAssertEqual(csv, "date,account,value,note\r\n2026-09-01,Was checking,90,\r\n2026-09-30,Brokerage,1234.5,\r\n")
        XCTAssertEqual(ValuesCSV.balanceUpdatesLeftOut(vs), 3)
        let holding = Holding(valuationId: vs[1].id, accountId: checking.id, symbol: "X", value: 1, createdAt: now)
        let holdingsCSV = ValuesCSV.exportHoldings(holdings: [holding], valuations: vs, accounts: [checking], calendar: cal)
        XCTAssertFalse(holdingsCSV.contains("2026-09-30"), "a balance update never dates a holding row")
        // Round trip: the file's values come back as values, nothing else.
        let accounts = [brokerage, checking, typeChanged]
        let p = ValuesImportPlan.make(file: ValuesCSV.parse(text: csv, preset: .native, calendar: cal, now: now),
                                      accounts: accounts, valuations: [], holdings: [], calendar: cal)
        let c = p.changes(accounts: accounts, calendar: cal, now: now)
        XCTAssertEqual(Set(c.inserts.map { "\($0.accountId)|\($0.value)" }),
                       ["\(typeChanged.id)|90", "\(brokerage.id)|1234.5"])
        XCTAssertTrue(c.inserts.allSatisfy { $0.family == .value })
    }

    /// ACC-GR-13 / -16: a values file compares only with values. A balance update of the same account
    /// and day is never "already there", never a difference, never replaced; a NEW value is added
    /// next to it.
    func testValuesPlanComparesOnlyValues() throws {
        let typeChanged = Account(name: "Joint", type: .investment, sortOrder: 5)
        let balancePoint = Valuation(accountId: typeChanged.id, date: day(2026, 10, 1), value: 500,
                                     sourceRaw: Valuation.balanceSource, createdAt: now, updatedAt: now)
        let file = ValuesCSV.parse(text: "date,account,value\n2026-10-01,Joint,500\n2026-10-02,Joint,600\n",
                                   preset: .native, calendar: cal, now: now)
        let plan = ValuesImportPlan.make(file: file, accounts: [typeChanged], valuations: [balancePoint], holdings: [],
                                         calendar: cal)
        XCTAssertEqual(plan.alreadyThere, 0, "the balance update is not the value of that day")
        XCTAssertEqual(plan.differences, [])
        XCTAssertEqual(plan.additions.count, 2)
        let c = plan.changes(useFileFor: [2, 3], accounts: [typeChanged], calendar: cal, now: now)
        XCTAssertEqual(c.updates, [])
        XCTAssertFalse(c.inserts.contains { $0.id == balancePoint.id })
        // A differing value next to a same-day balance update: the difference is with the value.
        let valuePoint = Valuation(accountId: typeChanged.id, date: day(2026, 10, 1), value: 400, createdAt: now, updatedAt: now)
        let plan2 = ValuesImportPlan.make(file: file, accounts: [typeChanged], valuations: [balancePoint, valuePoint],
                                          holdings: [], calendar: cal)
        let d = try XCTUnwrap(plan2.differences.first)
        XCTAssertEqual(d.existing.id, valuePoint.id)
        XCTAssertEqual(plan2.changes(useFileFor: [d.line], accounts: [typeChanged], calendar: cal, now: now).updates.map(\.id),
                       [valuePoint.id])
    }

    /// Guardrails NIT (A2): the values plan's own day lookup. A balance update of the same account
    /// and day whose number EQUALS the file's value (and wins the day's tie: later `updatedAt`) is
    /// never "already there" — the file's value is an addition next to it.
    func testSameDayEqualBalanceUpdateIsNotAlreadyThere() {
        let typeChanged = Account(name: "Joint Brokerage", type: .investment, sortOrder: 6)
        let olderValue = Valuation(accountId: typeChanged.id, date: day(2026, 9, 1), value: 10, createdAt: now, updatedAt: now)
        let update = Valuation(accountId: typeChanged.id, date: day(2026, 10, 1), value: dec("1234.50"),
                               sourceRaw: Valuation.balanceSource, createdAt: now, updatedAt: now.addingTimeInterval(3600))
        let file = ValuesCSV.parse(text: "date,account,value\n2026-10-01,Joint Brokerage,1234.50\n", preset: .native,
                                   calendar: cal, now: now)
        let plan = ValuesImportPlan.make(file: file, accounts: [typeChanged], valuations: [olderValue, update], holdings: [],
                                         calendar: cal)
        XCTAssertEqual(plan.alreadyThere, 0)
        XCTAssertEqual(plan.differences, [])
        XCTAssertEqual(plan.additions.map(\.value), [dec("1234.50")])
        XCTAssertEqual(plan.summary, "1 to add · 0 already there · 0 differ from yours")
    }
}
