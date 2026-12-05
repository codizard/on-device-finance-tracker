import XCTest

/// SORT1 "Sort uncategorized" (PRODUCT.md, SORT1 as built): a Monarch-layout file with no categories →
/// the import result's "Sort 9 without a category…" → the screen (progress, groups biggest first) →
/// Choose… a category for the biggest group → the Undo banner → Undo → expand a group and untick a row
/// → Skip → the Dashboard line and the Transactions row. Written, not yet run (run it and look at the
/// screenshots).
final class SortUncategorizedUITests: FinanceUITestCase {
    /// Nine uncategorized expenses in the seeded Cash account: 5 at Joe's Diner, 3 at Acme Hardware, 1 at Zed Co.
    private func uncategorizedFile() -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = c
        f.timeZone = c.timeZone
        f.dateFormat = "yyyy-MM-dd"
        let rows: [(Int, String, String)] = [
            (1, "Joe's Diner", "-12.50"), (3, "JOE'S DINER", "-18.00"), (5, "Joe’s Diner", "-9.75"),
            (8, "Joe's Diner", "-22.40"), (12, "joe's diner", "-15.00"),
            (2, "Acme Hardware", "-41.10"), (6, "ACME HARDWARE", "-12.99"), (9, "Acme Hardware", "-7.25"),
            (4, "Zed Co", "-3.00"),
        ]
        let lines = rows.map { r in
            "\(f.string(from: c.date(byAdding: .day, value: -r.0, to: Date())!)),\(r.1),,Cash,,,\(r.2),"
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sort-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("monarch-uncategorized.csv")
        let text = (["Date,Merchant,Category,Account,Original Statement,Notes,Amount,Tags"] + lines).joined(separator: "\n") + "\n"
        XCTAssertNoThrow(try text.write(to: url, atomically: true, encoding: .utf8))
        return url.path
    }

    private func scrollTo(_ element: XCUIElement) {
        let limit = app.windows.firstMatch.frame.maxY - 120
        for _ in 0..<12 where !(element.exists && element.isHittable && element.frame.maxY < limit) { app.swipeUp() }
    }

    func testSortAfterImportChooseUndoUntickSkipAndEntryPoints() {
        launch(importFile: uncategorizedFile())
        tab("More").tap()
        wait(app.buttons["Import / Export"]).tap()
        wait(app.navigationBars["Import / Export"])
        let row = id("importExport.importFile")
        scrollTo(row)
        wait(row).tap()
        wait(app.navigationBars["Import from Monarch"], timeout: 10)
        id("importPreview.import").tap()
        waitGone(app.navigationBars["Import from Monarch"], timeout: 30)

        // The import result offers exactly its own uncategorized rows.
        let sortLink = id("importExport.sortUncategorized")
        scrollTo(sortLink)
        XCTAssertEqual(wait(sortLink).label, "Sort 9 without a category…")
        snap("01-import-result-sort-link")
        sortLink.tap()

        wait(app.navigationBars["Sort Uncategorized"])
        XCTAssertEqual(wait(id("sort.progress")).label, "0 of 9 sorted")
        let titles = app.staticTexts.matching(identifier: "sort.groupTitle")
        XCTAssertTrue(wait(titles.element(boundBy: 0)).label.hasPrefix("Joe's Diner · 5 ·"), titles.element(boundBy: 0).label)
        XCTAssertTrue(titles.element(boundBy: 1).label.hasPrefix("Acme Hardware · 3 ·"), titles.element(boundBy: 1).label)
        snap("02-sort-screen-groups-biggest-first")

        // Choose… → the entry form's picker → Restaurants: one batch, the Undo banner.
        app.buttons.matching(identifier: "sort.choose").element(boundBy: 0).tap()
        wait(app.buttons["Restaurants"]).tap()
        let message = wait(id("bulk.undoMessage"))
        XCTAssertEqual(message.label, "Sorted 5 transactions into Restaurants.")
        XCTAssertEqual(id("sort.progress").label, "5 of 9 sorted")
        snap("03-sorted-group-undo-banner")
        id("bulk.undo").tap()
        waitGone(id("bulk.undoMessage"))
        XCTAssertEqual(wait(id("sort.progress")).label, "0 of 9 sorted")
        snap("04-after-undo")

        // Expand Acme Hardware and untick one row: its buttons apply to the other two.
        app.buttons.matching(identifier: "sort.expand").element(boundBy: 1).tap()
        let rows = app.buttons.matching(identifier: "bulk.row")
        wait(rows.element(boundBy: 0)).tap()
        XCTAssertTrue(app.staticTexts["2 of 3 ticked"].exists)
        snap("05-expanded-one-unticked")

        // Skip the biggest group for this visit.
        app.buttons.matching(identifier: "sort.skip").element(boundBy: 0).tap()
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Joe's Diner")).firstMatch.exists)
        snap("06-after-skip")

        // Entry points: the Dashboard line (≥ 5 uncategorized) and the Transactions row.
        tab("Dashboard").tap()
        let line = wait(id("dashboard.sortLine"))
        XCTAssertEqual(line.label, "9 transactions have no category — sort them")
        snap("07-dashboard-line")
        tab("Transactions").tap()
        XCTAssertTrue(wait(id("transactions.sortUncategorized")).label.hasPrefix("Sort 9 without a category"))
        snap("08-transactions-row")
    }
}
