import XCTest
import FinanceCore
@testable import FinanceTracker

/// `CategoryGuesser` rules match categories by name. If a default category is renamed in the seed,
/// its rule would silently stop working; this test makes that a failure instead.
final class CategoryRulesSeedTests: XCTestCase {
    func testEveryRuleTargetsADefaultCategory() {
        let seeded = DefaultDataSeeder.defaultCategories.flatMap { [$0.name] + $0.children.map(\.name) }
        for name in CategoryGuesser.ruleCategoryNames {
            XCTAssertTrue(seeded.contains(name), "rule category \"\(name)\" is not in the default seed")
        }
    }
}
