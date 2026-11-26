import XCTest

/// Guardrail GR-13: a store written by a newer build is not opened; the app shows only a calm
/// full-screen message with no action at all (no reset, no "start fresh"). `-UITestNewerStore` runs
/// the real generation check against a throwaway "generation 99" suite and a temp store path, so the
/// simulator's real store and its `storeGeneration` marker are never touched.
final class NewerStoreTests: FinanceUITestCase {
    func testNewerStoreShowsOnlyTheCalmRefusal() {
        launch(newerStore: true)
        wait(id("newerStore.title"), timeout: 10)
        XCTAssertEqual(id("newerStore.message").label,
                       "Nothing has been changed. Your data was saved by a newer version of My Private Tally. Install that version to open it.")
        // Nothing else: no tabs, no onboarding, no buttons (so nothing that could reset the store).
        XCTAssertEqual(app.tabBars.count, 0)
        XCTAssertEqual(app.buttons.count, 0, "the refusal screen offers no action")
        XCTAssertEqual(app.textFields.count, 0)
        snap("01-newer-store")
    }

    /// The largest Dynamic Type still shows the message (the screen scrolls) and still offers no action.
    func testNewerStoreLargestTextIsReadable() {
        launch(contentSize: "UICTContentSizeCategoryAccessibilityXXXL", newerStore: true)
        let message = wait(id("newerStore.message"), timeout: 10)
        XCTAssertTrue(message.exists)
        XCTAssertEqual(app.buttons.count, 0)
        snap("02-newer-store-largest-text")
        // The whole message is reachable by scrolling.
        app.scrollViews.firstMatch.swipeUp()
        XCTAssertLessThanOrEqual(id("newerStore.message").frame.maxY, app.windows.firstMatch.frame.maxY,
                                 "the end of the message is on screen after scrolling")
        snap("03-newer-store-largest-text-scrolled")
    }
}
