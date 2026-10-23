import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// App-layer tests (run on a Mac: Product > Test). Cover seeding and record <-> domain mapping.
@MainActor
final class PersistenceTests: XCTestCase {
    /// Held for the duration of each test so the in-memory store outlives its context.
    private var container: ModelContainer?

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        return container.mainContext
    }

    func testSeederCreatesDefaultsExactlyOnce() throws {
        let context = try makeContext()

        DefaultDataSeeder.seedIfNeeded(in: context)
        DefaultDataSeeder.seedIfNeeded(in: context)

        let categories = try context.fetch(FetchDescriptor<CategoryRecord>())
        let expected = DefaultDataSeeder.defaultCategories.reduce(0) { $0 + 1 + $1.children.count }
        XCTAssertEqual(categories.count, expected)

        let accounts = try context.fetch(FetchDescriptor<AccountRecord>())
        XCTAssertEqual(accounts.map(\.name), ["Cash"])
        XCTAssertEqual(accounts.first?.accountType, .cash)

        let settings = try context.fetch(FetchDescriptor<AppSettingsRecord>())
        XCTAssertEqual(settings.count, 1)
        XCTAssertTrue(settings[0].hasSeededDefaults)
        XCTAssertEqual(settings[0].lastUsedAccountId, accounts.first?.id)

        // Exactly two levels: every child's parent is top-level.
        let byId = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        for child in categories {
            guard let parentId = child.parentId else { continue }
            XCTAssertNil(byId[parentId]?.parentId, "\(child.name) is nested more than two levels")
        }
    }

    func testSeederDoesNotReseedAfterUserArchivesEverything() throws {
        let context = try makeContext()
        DefaultDataSeeder.seedIfNeeded(in: context)
        for category in try context.fetch(FetchDescriptor<CategoryRecord>()) {
            context.delete(category)
        }
        try context.save()

        DefaultDataSeeder.seedIfNeeded(in: context)
        XCTAssertEqual(try context.fetch(FetchDescriptor<CategoryRecord>()).count, 0)
    }

    func testTransactionMappingRoundTripsIncludingReceipt() throws {
        _ = try makeContext() // SwiftData needs a live container for the type before unmanaged @Model use.
        let record = TransactionRecord(
            date: Date(timeIntervalSince1970: 1_790_000_000),
            amount: Decimal(string: "87.43")!,
            typeRaw: TransactionType.expense.rawValue,
            categoryId: UUID(),
            merchant: "Whole Foods",
            accountId: UUID(),
            notes: "weekly shop",
            receiptId: UUID(),
            receiptFileName: "abc.jpg",
            receiptCreatedAt: Date(timeIntervalSince1970: 1_790_000_100),
            receiptOCRText: "TOTAL 87.43",
            tags: ["groceries", "family"]
        )

        let domain = record.toDomain()
        XCTAssertEqual(domain.amount, Decimal(string: "87.43")!)
        XCTAssertEqual(domain.type, .expense)
        XCTAssertEqual(domain.receipt?.fileName, "abc.jpg")
        XCTAssertEqual(domain.tags, ["groceries", "family"])

        let back = TransactionRecord(domain)
        XCTAssertEqual(back.toDomain(), domain)
    }

    func testTransactionWithoutReceiptMapsToNil() throws {
        _ = try makeContext()
        let record = TransactionRecord(amount: 5, typeRaw: "income", accountId: UUID())
        XCTAssertNil(record.toDomain().receipt)
        XCTAssertEqual(record.toDomain().type, .income)
    }

    func testAccountAndCategoryMappingRoundTrip() throws {
        _ = try makeContext()
        let account = AccountRecord(name: "Visa", typeRaw: "creditCard", openingBalance: -150, sortOrder: 2)
        XCTAssertEqual(AccountRecord(account.toDomain()).toDomain(), account.toDomain())
        XCTAssertEqual(account.toDomain().type, .creditCard)

        let category = CategoryRecord(name: "Coffee", parentId: UUID(), symbolName: "cup.and.saucer.fill",
                                      colorHex: "#34C759", sortOrder: 3)
        XCTAssertEqual(CategoryRecord(category.toDomain()).toDomain(), category.toDomain())
    }

    func testUnknownAccountTypeDegradesToOther() throws {
        _ = try makeContext()
        let account = AccountRecord(name: "Mystery", typeRaw: "crypto-wallet")
        XCTAssertEqual(account.accountType, .other)
    }

    func testMoneyParsing() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(Money.parse("$1,234.56", locale: us), Decimal(string: "1234.56"))
        XCTAssertEqual(Money.parse("-12", locale: us), Decimal(-12))
        XCTAssertNil(Money.parse("", locale: us))
        XCTAssertNil(Money.parse("-", locale: us))
        XCTAssertNil(Money.parse("1.2.3", locale: us))

        let de = Locale(identifier: "de_DE")
        XCTAssertEqual(Money.parse("1.234,56 €", locale: de), Decimal(string: "1234.56"))
    }
}
