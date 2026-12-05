import Foundation
import SwiftData

/// Seeds the spec §5 default categories and a default "Cash" account exactly once per install.
/// Guarded by `AppSettingsRecord.hasSeededDefaults`, so a user who deletes/archives defaults never
/// sees them come back. A restored backup sets its own settings row and is never re-seeded.
enum DefaultDataSeeder {
    struct SeedCategory {
        let name: String
        let symbolName: String
        let colorHex: String
        let children: [SeedCategory]

        init(_ name: String, _ symbolName: String, _ colorHex: String, children: [SeedCategory] = []) {
            self.name = name
            self.symbolName = symbolName
            self.colorHex = colorHex
            self.children = children
        }
    }

    /// Spec §5 list. "Income" is an addition so income transactions have somewhere to go; "Other" >
    /// "Childcare" was added in F1 (user feedback: day care had nowhere to go).
    static let defaultCategories: [SeedCategory] = [
        SeedCategory("Housing", "house.fill", "#5856D6", children: [
            SeedCategory("Mortgage", "building.columns.fill", "#5856D6"),
            SeedCategory("HOA", "person.3.fill", "#5856D6"),
            SeedCategory("Utilities", "bolt.fill", "#5856D6"),
        ]),
        SeedCategory("Food", "fork.knife", "#34C759", children: [
            SeedCategory("Groceries", "cart.fill", "#34C759"),
            SeedCategory("Restaurants", "fork.knife", "#34C759"),
            SeedCategory("Coffee", "cup.and.saucer.fill", "#34C759"),
        ]),
        SeedCategory("Transportation", "car.fill", "#007AFF", children: [
            SeedCategory("Gas", "fuelpump.fill", "#007AFF"),
            SeedCategory("Parking", "parkingsign.circle.fill", "#007AFF"),
            SeedCategory("Car Maintenance", "wrench.and.screwdriver.fill", "#007AFF"),
        ]),
        SeedCategory("Shopping", "bag.fill", "#FF9500"),
        SeedCategory("Entertainment", "film.fill", "#AF52DE"),
        SeedCategory("Healthcare", "cross.case.fill", "#FF3B30"),
        SeedCategory("Travel", "airplane", "#30B0C7"),
        SeedCategory("Subscriptions", "repeat", "#FF2D55"),
        // F1 (2026-10-23): a home for spending that fits nowhere else; Childcare covers daycare and
        // a nanny. New installs only: an existing store is never changed on launch (GR-1).
        SeedCategory("Other", "square.grid.2x2.fill", "#A2845E", children: [
            SeedCategory("Childcare", "figure.and.child.holdinghands", "#A2845E"),
        ]),
        SeedCategory("Income", "banknote.fill", "#32ADE6", children: [
            SeedCategory("Salary", "briefcase.fill", "#32ADE6"),
            SeedCategory("Other Income", "plus.circle.fill", "#32ADE6"),
        ]),
    ]

    /// Idempotent. Safe to call on every launch. Call with the main context.
    static func seedIfNeeded(in context: ModelContext) {
        let settings = AppSettingsRecord.fetchOrCreate(in: context)
        guard !settings.hasSeededDefaults else { return }

        for (parentIndex, parent) in defaultCategories.enumerated() {
            let parentRecord = CategoryRecord(
                name: parent.name,
                parentId: nil,
                symbolName: parent.symbolName,
                colorHex: parent.colorHex,
                sortOrder: parentIndex
            )
            context.insert(parentRecord)
            for (childIndex, child) in parent.children.enumerated() {
                context.insert(CategoryRecord(
                    name: child.name,
                    parentId: parentRecord.id,
                    symbolName: child.symbolName,
                    colorHex: child.colorHex,
                    sortOrder: childIndex
                ))
            }
        }

        let cash = AccountRecord(name: "Cash", typeRaw: "cash", openingBalance: 0, sortOrder: 0)
        context.insert(cash)
        settings.lastUsedAccountId = cash.id
        settings.hasSeededDefaults = true

        do {
            try context.save()
        } catch {
            // Discard the partial seed so the next launch retries cleanly.
            context.rollback()
            assertionFailure("Default data seeding failed: \(error)")
        }
    }
}
