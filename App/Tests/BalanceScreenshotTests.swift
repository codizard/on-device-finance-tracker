import XCTest
import SwiftData
import UIKit
import FinanceCore
@testable import FinanceTracker

/// Accounts & net worth A4 "From a screenshot" in the app (docs/requirements/ACCOUNTS_NET_WORTH.md
/// §5.6): real on-device OCR on the synthetic screenshots in App/TestFixtures
/// (`scripts/make-balance-screenshot-fixtures.swift`), ACC-GR-12 (a read writes nothing anywhere and
/// keeps no image) and ACC-33 (the screenshot sources only for a number saved as read).
@MainActor
final class BalanceScreenshotTests: XCTestCase {
    private var container: ModelContainer?
    private let calendar = DashboardSnapshot.calendar

    private func fixture(_ name: String) throws -> UIImage {
        let path = try XCTUnwrap(Bundle(for: Self.self).path(forResource: name, ofType: "png"), "missing fixture \(name)")
        return try XCTUnwrap(UIImage(contentsOfFile: path))
    }

    private func dec(_ s: String) -> Decimal { Decimal(string: s)! }

    /// Every regular file under `root`, path → bytes (missing folder = empty).
    private func files(under root: URL) -> [String: Data] {
        var out: [String: Data] = [:]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return out
        }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            out[url.path] = (try? Data(contentsOf: url)) ?? Data()
        }
        return out
    }

    private var appFolders: [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [home.appendingPathComponent("Documents"), URL(fileURLWithPath: NSTemporaryDirectory()),
                home.appendingPathComponent("Library/Caches")]
    }

    /// ACC-GR-12: reading a screenshot writes nothing — on an on-disk store with sample data every
    /// record and store file is unchanged, Documents, tmp and Caches are byte-identical (file lists and
    /// contents), and the app's UserDefaults domain is identical; the read found the screen's numbers.
    func testScreenshotReadWritesNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("a4-read-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let container = try PersistenceController.openUncheckedForTests(storeURL: folder.appendingPathComponent("t.store"))
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        try SampleDataService.load(context: context)
        try context.save()
        let accounts = try context.fetch(FetchDescriptor<AccountRecord>()).toDomain()
        // Vision loads its models on first use (system framework caches, not the app's data): once
        // before the snapshot, on another image.
        _ = await BalanceScreenshotService.read(try fixture("balance-not-finance"))

        let domain = Bundle.main.bundleIdentifier ?? ""
        let defaultsBefore = UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?
        let recordsBefore = try StoreSnapshot.take(context)
        let filesBefore = appFolders.map(files)

        let reading = try await XCTUnwrapAsync(await BalanceScreenshotService.read(try fixture("balance-chase-overview")))
        let result = BalanceScreenReader.batch(reading, accounts: accounts.filter { $0.type != .investment })
        XCTAssertEqual(result.fills.count, 2, "\(reading)")
        _ = BalanceScreenReader.oneAccount(reading, account: try XCTUnwrap(accounts.first { $0.name == "Checking" }))

        XCTAssertEqual(try StoreSnapshot.take(context), recordsBefore, "no record changed")
        XCTAssertFalse(context.hasChanges, "nothing pending either")
        for (before, folderURL) in zip(filesBefore, appFolders) {
            let after = files(under: folderURL)
            XCTAssertEqual(Set(after.keys), Set(before.keys), "no file added or removed in \(folderURL.lastPathComponent)")
            XCTAssertEqual(after, before, "every file byte-identical in \(folderURL.lastPathComponent)")
        }
        XCTAssertEqual(UserDefaults.standard.persistentDomain(forName: domain) as NSDictionary?, defaultsBefore,
                       "no UserDefaults key written")
    }

    /// ACC-GR-12: the image is released once its read is done — nothing (view state, a cache, the
    /// service) keeps it.
    func testScreenshotReadKeepsNoImage() async throws {
        weak var released: UIImage?
        var reading: BalanceScreenReader.Reading?
        do {
            let path = try XCTUnwrap(Bundle(for: Self.self).path(forResource: "balance-card-dark", ofType: "png"))
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let image = try XCTUnwrap(UIImage(data: data))
            released = image
            reading = await BalanceScreenshotService.read(image)
        }
        // Vision's work queue lets go of its last reference a moment after the result.
        for _ in 0..<20 where released != nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNil(released, "the screenshot image is still in memory after its read")
        XCTAssertFalse(try XCTUnwrap(reading).candidates.isEmpty)
        // The reading keeps no OCR text: only labels, amounts and masked titles.
        let text = String(describing: reading)
        XCTAssertFalse(text.contains("Minimum payment"), text)
        XCTAssertFalse(text.contains("Credit limit"), text)
    }

    /// Real on-device OCR on every fixture screen: what fills, what is listed, what is never chosen.
    func testFixtureScreenshotsReadOnDevice() async throws {
        let checking = Account(name: "Checking", type: .checking)
        let savings = Account(name: "Savings", type: .savings)
        let card = Account(name: "Credit Card", type: .creditCard)
        let cash = Account(name: "Cash", type: .cash)

        let overview = try await XCTUnwrapAsync(await BalanceScreenshotService.read(try fixture("balance-chase-overview")))
        // What OCR saw (in failure messages only).
        let overviewLines = try await OCRService.recognizeText(in: try fixture("balance-chase-overview"),
                                                               minimumConfidence: BalanceScreenshotService.minimumConfidence)
        let batch = BalanceScreenReader.batch(overview, accounts: [checking, savings, card, cash])
        XCTAssertEqual(batch.fills[checking.id]?.amount, dec("4512.20"), "\(overview)")
        XCTAssertEqual(batch.fills[card.id]?.amount, dec("803.10"), "\(overview)")
        XCTAssertNil(batch.fills[savings.id])
        XCTAssertEqual(batch.others.map(\.amount), [dec("10250")], "\(overview)")
        XCTAssertEqual(batch.others.first?.lastFour, "5678", "\(overviewLines)")
        XCTAssertFalse(overview.candidates.contains { $0.amount == dec("4196.90") }, "available credit")

        let cardScreen = try await XCTUnwrapAsync(await BalanceScreenshotService.read(try fixture("balance-card-dark")))
        guard case .fill(let filled) = BalanceScreenReader.oneAccount(cardScreen, account: card) else {
            return XCTFail("\(cardScreen)")
        }
        XCTAssertEqual(filled.amount, dec("1203.10"))
        XCTAssertEqual(Set(cardScreen.candidates.map(\.label)), [.currentBalance, .statementBalance], "\(cardScreen)")
        XCTAssertEqual(cardScreen.asOf.map { calendar.startOfDay(for: $0) },
                       calendar.date(from: DateComponents(year: 2026, month: 10, day: 20)))

        let brokerage = Account(name: "Brokerage", type: .investment)
        let retirement = Account(name: "401(k)", type: .investment)
        let fidelity = try await XCTUnwrapAsync(await BalanceScreenshotService.read(try fixture("balance-fidelity-summary")))
        let values = BalanceScreenReader.batch(fidelity, accounts: [brokerage, retirement])
        XCTAssertEqual(values.fills[brokerage.id]?.amount, dec("98765.43"), "\(fidelity)")
        XCTAssertEqual(values.fills[retirement.id]?.amount, dec("54444.99"), "\(fidelity)")
        XCTAssertEqual(values.others.map(\.amount), [dec("153210.44")], "the total is listed, never filled")

        let photo = try await XCTUnwrapAsync(await BalanceScreenshotService.read(try fixture("balance-not-finance")))
        XCTAssertEqual(photo.candidates, [], "\(photo)")
        XCTAssertEqual(BalanceScreenReader.oneAccount(photo, account: checking), .nothing)
        // Not an image at all: no reading (the sheet says it couldn't find a balance).
        let notAnImage = await BalanceScreenshotService.read(data: Data("not an image".utf8))
        XCTAssertNil(notAnImage)
    }

    /// ACC-33: a point saved from a screenshot carries `balanceScreenshot` (balance family) /
    /// `valueScreenshot` (value family); a typed one (or a filled one the user changed) keeps
    /// `balance` / `manual`. A new loan's first point too. The family rule reads both as before.
    func testScreenshotSourceOnlyWhenSavedAsRead() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        let checking = AccountRecord(name: "Checking", typeRaw: "checking", openingBalance: 100, sortOrder: 0)
        let savings = AccountRecord(name: "Savings", typeRaw: "savings", openingBalance: 0, sortOrder: 1)
        let brokerage = AccountRecord(name: "Brokerage", typeRaw: "investment", openingBalance: 0, sortOrder: 2)
        let ira = AccountRecord(name: "IRA", typeRaw: "investment", openingBalance: 0, sortOrder: 3)
        [checking, savings, brokerage, ira].forEach(context.insert)
        try context.save()
        let now = Date()
        try ValuationService.record([
            .init(accountId: checking.id, value: dec("4512.20"), fromScreenshot: true),
            .init(accountId: savings.id, value: 10, fromScreenshot: false),
            .init(accountId: brokerage.id, value: dec("98765.43"), fromScreenshot: true),
            .init(accountId: ira.id, value: 5),
        ], day: now, context: context, calendar: calendar)
        let points = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<ValuationRecord>()).map { ($0.accountId, $0) })
        XCTAssertEqual(points[checking.id]?.sourceRaw, "balanceScreenshot")
        XCTAssertEqual(points[savings.id]?.sourceRaw, "balance")
        XCTAssertEqual(points[brokerage.id]?.sourceRaw, "valueScreenshot")
        XCTAssertEqual(points[ira.id]?.sourceRaw, "manual")
        XCTAssertEqual(points[checking.id]?.value, dec("4512.20"))
        XCTAssertEqual(Valuation.family(ofSource: points[checking.id]!.sourceRaw), .balance)
        XCTAssertEqual(Valuation.family(ofSource: points[brokerage.id]!.sourceRaw), .value)
        // The balance follows the screenshot's update like any balance update.
        let balance = Balances.balance(of: checking.toDomain(), transactions: [],
                                       valuations: try context.fetch(FetchDescriptor<ValuationRecord>()).toDomain(),
                                       calendar: calendar)
        XCTAssertEqual(balance, dec("4512.20"))

        // A new loan created with its first number read from a screenshot (the editor's section).
        var form = AccountEditing.Form(name: "Mortgage", type: .loan, openingBalance: 0, isArchived: false, owner: .me,
                                       pickedKind: nil, currentValue: dec("245310.12"), valueDay: now)
        form.currentValueFromScreenshot = true
        let loan = try AccountEditing.create(form, sortOrder: 4, context: context, calendar: calendar)
        let loanPoint = try XCTUnwrap(try context.fetch(FetchDescriptor<ValuationRecord>()).first { $0.accountId == loan.id })
        XCTAssertEqual(loanPoint.sourceRaw, "balanceScreenshot")
        XCTAssertEqual(loanPoint.value, dec("-245310.12"), "what you owe, stored negative")

        // The sheet's rule: only a field still holding the filled text counts as read.
        var fill = ScreenshotFill()
        fill.filled[checking.id] = "4512.20"
        XCTAssertTrue(fill.isFromScreenshot(checking.id, text: "4512.20"))
        XCTAssertFalse(fill.isFromScreenshot(checking.id, text: "4512.25"), "changed by the user → typed")
        XCTAssertFalse(fill.isFromScreenshot(savings.id, text: "10"))
    }
}

/// `XCTUnwrap` for an async expression's result.
func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line)
    async throws -> T {
    let v = try await value()
    return try XCTUnwrap(v, file: file, line: line)
}
