import XCTest

/// BULK1 "Change many at once" (PRODUCT.md, BULK1 as built): Select mode on the transactions list
/// (search results: "Select All N" selects exactly what the search shows), the bottom bar's Tags →
/// Add a Tag with its one Undo banner, a transfer refused for Account with the reason listed, the
/// Delete confirmation with count and totals (cancelled), "Apply to similar" from a detail with its
/// preview and Undo, and the review queue's Select sheet. Sample data: many Starbucks expenses, one
/// "Transfer to Brokerage" transfer; `reviewItem` flags one sample transaction.
final class BulkEditUITests: FinanceUITestCase {
    private func search(_ text: String) {
        let field = app.searchFields.firstMatch
        if !field.exists { app.swipeDown() }
        wait(field).tap()
        field.typeText(text)
    }

    /// A toolbar button by id. SwiftUI wraps a toolbar item in an "Other" carrying the button's id
    /// (a platform artefact, not two controls), so an `.any` query finds two: ask for the Button.
    private func toolbarButton(_ identifier: String) -> XCUIElement { app.buttons[identifier] }

    /// The first transaction row of the list (not the "All / Needs Review" picker row or the
    /// "N results" row, which are cells too).
    private func firstRow(_ merchant: String) -> XCUIElement {
        app.cells.containing(NSPredicate(format: "label == %@", merchant)).firstMatch
    }

    func testSelectSearchResultsTagThenUndo() {
        launch(sampleData: true)
        tab("Transactions").tap()
        wait(app.navigationBars["Transactions"])
        search("Starbucks")
        // While the search field is active iOS hides the navigation bar, so Select, Select All N and
        // Done sit in the "N results" row (BULK1: Select also on search results).
        let results = wait(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", " results")).firstMatch)
        let count = Int(results.label.split(separator: " ").first ?? "") ?? -1
        XCTAssertGreaterThan(count, 1, results.label)
        wait(app.buttons["search.select"]).tap()
        let selectAll = wait(app.buttons["search.selectAll"])
        XCTAssertEqual(selectAll.label, "Select All \(count)", "exactly the rows the search shows")
        XCTAssertTrue(app.buttons["search.done"].exists)
        snap("01-select-mode-search-results")
        selectAll.tap()
        _ = waitLabel(app.buttons["search.selectAll"], equals: "Deselect All")
        snap("02-all-shown-selected")

        wait(id("bulk.tags")).tap()
        wait(app.buttons["Add a Tag…"]).tap()
        // The alert's TextField doesn't carry its SwiftUI identifier into the system alert: the alert's field.
        let tagField = wait(app.alerts.textFields.firstMatch)
        tagField.typeText("coffee-run")
        snap("03-add-tag-alert")
        app.alerts.buttons["Add"].tap()
        let message = wait(id("bulk.undoMessage"))
        XCTAssertTrue(message.label.contains("#coffee-run"), message.label)
        snap("04-undo-banner-after-tag")
        wait(id("bulk.undo")).tap()
        waitGone(id("bulk.undoMessage"))
        snap("05-after-undo")
        // The finished change ended Select mode (the results row offers Select again).
        wait(app.buttons["search.select"])
    }

    func testTransferRefusedForAccountAndDeleteConfirmation() {
        launch(sampleData: true)
        tab("Transactions").tap()
        wait(app.navigationBars["Transactions"])
        search("Brokerage")
        wait(app.buttons["search.select"]).tap()
        wait(app.buttons["search.selectAll"]).tap()
        wait(id("bulk.account")).tap()
        // Any account: the transfer is refused whatever the choice.
        let firstAccount = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Checking")).firstMatch
        wait(firstAccount).tap()
        let alert = wait(app.alerts.firstMatch)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "one transfer at a time")).firstMatch.exists,
                      "the skipped row is listed with its reason")
        snap("06-transfer-refused-alert")
        alert.buttons["OK"].tap()
        // A finished bulk change ends Select mode (the results row offers Select again).
        wait(app.buttons["search.select"])

        // Delete: count and totals, "can't be undone"; cancelled here.
        // Leave the search and pick two rows of the whole list.
        app.buttons["Cancel"].firstMatch.tap()
        wait(toolbarButton("transactions.select")).tap()
        let rows = app.buttons.matching(identifier: "bulk.row")
        wait(rows.element(boundBy: 0)).tap()
        rows.element(boundBy: 1).tap()
        wait(id("bulk.delete")).tap()
        let confirm = wait(app.buttons["bulk.confirmDelete"])
        XCTAssertTrue(confirm.label.contains("2 transactions"), confirm.label)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "can't be undone")).firstMatch.exists)
        snap("07-delete-confirmation")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["2 Selected"].exists, "cancelled: nothing deleted, still selected")
        wait(toolbarButton("bulk.done")).tap()
        wait(app.navigationBars["Transactions"])
    }

    func testApplyToSimilarWithPreviewAndUndo() {
        launch(sampleData: true)
        tab("Transactions").tap()
        wait(app.navigationBars["Transactions"])
        search("Starbucks")
        wait(firstRow("Starbucks")).tap()
        let button = id("detail.applyToSimilar")
        for _ in 0..<6 where !(button.exists && button.isHittable) { app.swipeUp() }
        XCTAssertTrue(wait(button).label.contains("Starbucks"), button.label)
        snap("08-detail-apply-to-similar")
        button.tap()
        wait(app.navigationBars["Apply to Similar"])
        XCTAssertFalse(toolbarButton("similar.apply").isEnabled, "nothing to apply before a category is chosen")
        wait(id("similar.category")).tap()
        wait(app.navigationBars["Category"])
        // Restaurants is a child of Food, below the fold of the picker's lazy list.
        let restaurants = topList.buttons["Restaurants"]
        scrollListTo(restaurants)
        restaurants.tap()
        wait(app.navigationBars["Apply to Similar"])
        XCTAssertTrue(wait(id("similar.category")).label.contains("Restaurants"), id("similar.category").label)
        snap("09-similar-preview")
        let apply = wait(toolbarButton("similar.apply"))
        XCTAssertTrue(apply.isEnabled)
        // Every Starbucks expense is a Coffee one in the sample set: all of them change.
        let previewRows = app.descendants(matching: .any).matching(identifier: "similar.row").count
        XCTAssertGreaterThan(previewRows, 1)
        XCTAssertTrue(apply.label.hasPrefix("Change "), apply.label)
        apply.tap()
        waitGone(app.navigationBars["Apply to Similar"])
        let message = wait(id("bulk.undoMessage"))
        XCTAssertTrue(message.label.contains("Changed the category"), message.label)
        snap("10-similar-undo-banner")
        id("bulk.undo").tap()
        waitGone(id("bulk.undoMessage"))
    }

    func testReviewQueueSelectMarkReviewed() {
        launch(sampleData: true, reviewItem: true)
        wait(id("dashboard.card.review")).tap()
        wait(toolbarButton("review.select")).tap()
        wait(toolbarButton("bulk.selectAll")).tap()
        snap("11-review-select")
        wait(id("bulk.markReviewed")).tap()
        wait(app.staticTexts["All caught up"])
        let message = wait(id("bulk.undoMessage"))
        XCTAssertTrue(message.label.contains("reviewed"), message.label)
        snap("12-review-marked-with-undo")
        id("bulk.undo").tap()
        waitGone(id("bulk.undoMessage"))
        XCTAssertTrue(wait(app.buttons.matching(identifier: "bulk.row").firstMatch).exists, "back in the queue")
        toolbarButton("bulk.done").tap()
    }
}
