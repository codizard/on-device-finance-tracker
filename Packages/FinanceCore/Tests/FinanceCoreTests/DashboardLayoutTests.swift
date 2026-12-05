import XCTest
@testable import FinanceCore

/// DASH-11 (docs/requirements/THEMES_AND_DASHBOARD.md §5) and PORT-19: the Dashboard layout's
/// storage rules, one test per rule.
final class DashboardLayoutTests: XCTestCase {
    private func ids(_ l: DashboardLayout) -> [String] { l.entries.map(\.id) }

    // MARK: Default (DASH-10)

    func testDefaultIsTodaysOrderAllShown() {
        let l = DashboardLayout.default
        // Every card shown but the optional ones (P3's Performance, FORECAST1's Cash ahead, SUBS1, INSIGHT1, HOUSE1: off by default).
        XCTAssertEqual(l.visibleCards, DashboardCard.allCases.filter { $0 != .performance && $0 != .cashAhead && $0 != .subscriptions && $0 != .whatChanged && $0 != .household })
        XCTAssertEqual(l.cards.map(\.card), DashboardCard.allCases)
        XCTAssertFalse(l.isShown(.performance))
        XCTAssertFalse(l.isShown(.cashAhead))
        XCTAssertFalse(l.isShown(.subscriptions))
        XCTAssertFalse(l.isShown(.household))
        XCTAssertEqual(DashboardCard.allCases.map(\.rawValue),
                       ["review", "scanReceipt", "month", "comparison", "upcoming", "topCategories", "accounts",
                        "investments", "performance", "cashAhead", "subscriptions", "whatChanged", "household"],
                       "pinned stored ids (GR-9)")
        XCTAssertEqual(DashboardLayout.decode(nil), .default)
    }

    // MARK: DASH-11 rules

    /// Rule: undecodable data → the default layout.
    func testUndecodableDataReadsAsDefault() {
        for raw in ["", "not json", "[]", "{}", #"{"id":"month"}"#, "42", "[{\"id\":", "null"] {
            XCTAssertEqual(DashboardLayout.decode(raw), .default, raw)
        }
    }

    /// Rule: unknown ids are ignored on read.
    func testUnknownIdsAreIgnoredOnRead() {
        let json = #"[{"id":"month","shown":true},{"id":"futureCard","shown":true},{"id":"accounts","shown":true}]"#
        let l = DashboardLayout.decode(json)
        XCTAssertFalse(l.cards.contains { $0.card.rawValue == "futureCard" })
        XCTAssertFalse(l.visibleCards.map(\.rawValue).contains("futureCard"))
        XCTAssertEqual(l.cards.count, DashboardCard.allCases.count)
    }

    /// Rule: writing keeps unknown entries in place (a downgrade then upgrade loses nothing), also
    /// after the user reorders, hides and resets.
    func testWritingKeepsUnknownEntriesInPlace() {
        let json = #"[{"id":"month","shown":true},{"id":"futureCard","shown":false},{"id":"accounts","shown":true}]"#
        var l = DashboardLayout.decode(json)
        let slot = ids(l).firstIndex(of: "futureCard")
        XCTAssertNotNil(slot)
        l.move(.accounts, by: -1)
        l.setShown(.month, false)
        XCTAssertEqual(ids(l).firstIndex(of: "futureCard"), slot)
        l.resetToDefault()
        XCTAssertEqual(ids(l).firstIndex(of: "futureCard"), slot)
        let reread = DashboardLayout.decode(l.encoded())
        let future = reread.entries.first { $0.id == "futureCard" }
        XCTAssertEqual(future?.shown, false, "the newer version's choice survives")
        XCTAssertEqual(ids(reread).firstIndex(of: "futureCard"), slot)
    }

    /// Rule (same promise, finer grain): fields and array elements this version can't read are written
    /// back unchanged, in place.
    func testWritingKeepsUnknownFieldsAndUnreadableElements() throws {
        let json = #"[{"id":"month","shown":false,"size":"large"},7,{"shown":true},{"id":"accounts","shown":true}]"#
        var l = DashboardLayout.decode(json)
        XCTAssertFalse(l.isShown(.month))
        l.move(.accounts, by: -1)
        let written = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(l.encoded().utf8)) as? [Any])
        let month = try XCTUnwrap(written.compactMap { $0 as? [String: Any] }.first { $0["id"] as? String == "month" })
        XCTAssertEqual(month["size"] as? String, "large")
        XCTAssertTrue(written.contains { ($0 as? Int) == 7 })
        XCTAssertTrue(written.contains { ($0 as? [String: Any]).map { $0["id"] == nil && $0["shown"] as? Bool == true } ?? false })
        XCTAssertEqual(DashboardLayout.decode(l.encoded()), l)
    }

    /// Same promise: a non-boolean `shown` (a newer build's meaning) reads as shown and is written back
    /// unchanged — until the user toggles that card (or resets).
    func testNonBooleanShownIsKeptUntilTheUserTogglesThatCard() throws {
        let json = #"[{"id":"accounts","shown":"compact"},{"id":"month","shown":"wide"}]"#
        var l = DashboardLayout.decode(json)
        XCTAssertTrue(l.isShown(.accounts), "reads as shown")
        func written(_ id: String) throws -> Any? {
            let array = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(l.encoded().utf8)) as? [[String: Any]])
            return array.first { $0["id"] as? String == id }?["shown"]
        }
        l.move(.accounts, by: -1)
        l.setShown(.upcoming, false)
        XCTAssertEqual(try written("accounts") as? String, "compact", "another edit keeps the raw value")
        l.setShown(.accounts, false)
        XCTAssertEqual(try written("accounts") as? Bool, false, "the user's toggle replaces it")
        XCTAssertEqual(try written("month") as? String, "wide")
        l.resetToDefault()
        XCTAssertEqual(try written("month") as? Bool, true, "Reset to Default shows every card")
    }

    /// Rule: a known id missing from storage (a card added later) is inserted at its default position, shown.
    func testMissingKnownCardIsInsertedAtItsDefaultPositionShown() {
        // An older layout without "comparison" and "topCategories" (as if added later).
        let json = #"[{"id":"accounts","shown":true},{"id":"month","shown":false},{"id":"upcoming","shown":true},{"id":"investments","shown":true}]"#
        let l = DashboardLayout.decode(json)
        XCTAssertEqual(l.cards.map(\.card),
                       [.review, .scanReceipt, .accounts, .month, .comparison, .upcoming, .topCategories, .investments,
                        .performance, .cashAhead, .subscriptions, .whatChanged, .household])
        XCTAssertTrue(l.isShown(.comparison))
        XCTAssertTrue(l.isShown(.topCategories))
        XCTAssertFalse(l.isShown(.month), "the user's choice is kept")
    }

    /// PORT-19: a layout saved before `investments` existed gets it right after `accounts`, shown.
    func testLayoutWithoutInvestmentsGetsItAfterAccountsShown() {
        let before = #"[{"id":"review","shown":true},{"id":"accounts","shown":false},{"id":"scanReceipt","shown":true},{"id":"month","shown":true},{"id":"comparison","shown":true},{"id":"upcoming","shown":true},{"id":"topCategories","shown":true}]"#
        let l = DashboardLayout.decode(before)
        let order = l.cards.map(\.card)
        XCTAssertEqual(order.firstIndex(of: .investments), order.firstIndex(of: .accounts).map { $0 + 1 })
        XCTAssertTrue(l.isShown(.investments))
        XCTAssertFalse(l.isShown(.accounts))
        XCTAssertEqual(DashboardLayout.default.cards.map(\.card).suffix(7), [.accounts, .investments, .performance, .cashAhead, .subscriptions, .whatChanged, .household],
                       "default position: after accounts")
    }

    /// Duplicate UNKNOWN ids are not ours to judge: every one is kept on write, in place.
    func testDuplicateUnknownIdsAreKept() {
        let json = #"[{"id":"futureCard","shown":true},{"id":"month","shown":true},{"id":"futureCard","shown":false}]"#
        var l = DashboardLayout.decode(json)
        l.setShown(.month, false)
        let reread = DashboardLayout.decode(l.encoded())
        XCTAssertEqual(reread.entries.filter { $0.id == "futureCard" }.map(\.shown), [true, false])
    }

    /// Rule: duplicates (known ids) → the first wins.
    func testDuplicatesFirstWins() {
        let json = #"[{"id":"month","shown":false},{"id":"upcoming","shown":true},{"id":"month","shown":true}]"#
        let l = DashboardLayout.decode(json)
        XCTAssertEqual(l.entries.filter { $0.id == "month" }.count, 1)
        XCTAssertFalse(l.isShown(.month))
        XCTAssertLessThan(ids(l).firstIndex(of: "month")!, ids(l).firstIndex(of: "upcoming")!)
    }

    /// Rule: `review` is forced first and shown.
    func testReviewIsForcedFirstAndShown() {
        let json = #"[{"id":"month","shown":false},{"id":"review","shown":false}]"#
        let l = DashboardLayout.decode(json)
        XCTAssertEqual(l.cards.first?.card, .review)
        XCTAssertTrue(l.isShown(.review))
        var edited = l
        edited.setShown(.review, false)
        XCTAssertTrue(edited.isShown(.review))
        XCTAssertFalse(edited.movableCards.contains(.review))
        edited.move(.scanReceipt, by: -1)
        edited.move(fromOffsets: IndexSet(integer: 3), toOffset: 0)
        XCTAssertEqual(edited.cards.first?.card, .review)
    }

    /// Rule: what is written reads back as the same layout.
    func testRoundTrip() {
        var l = DashboardLayout.default
        l.setShown(.comparison, false)
        l.move(.accounts, by: -5)
        XCTAssertEqual(DashboardLayout.decode(l.encoded()), l)
        XCTAssertTrue(l.encoded().contains(#"{"id":"comparison","shown":false}"#), "stored shape §6")
    }

    // MARK: Editor operations (DASH-3/4/8)

    func testMoveByAndBounds() {
        var l = DashboardLayout.default
        l.move(.accounts, by: -1)
        XCTAssertEqual(l.movableCards.suffix(8), [.accounts, .topCategories, .investments, .performance, .cashAhead, .subscriptions, .whatChanged, .household])
        XCTAssertTrue(l.canMove(.accounts, by: -1))
        for _ in 0..<10 { l.move(.accounts, by: -1) }
        XCTAssertEqual(l.movableCards.first, .accounts)
        XCTAssertFalse(l.canMove(.accounts, by: -1))
        l.move(.accounts, by: -1)
        XCTAssertEqual(l.movableCards.first, .accounts, "no move past the top")
        XCTAssertFalse(l.canMove(.household, by: 1))
        XCTAssertFalse(l.canMove(.review, by: 1), "the review card doesn't move")
    }

    func testMoveFromOffsetsLikeList() {
        var l = DashboardLayout.default   // movable: scan, month, comparison, upcoming, top, accounts, investments, performance, cashAhead, subscriptions, whatChanged, household
        l.move(fromOffsets: IndexSet(integer: 5), toOffset: 0)
        XCTAssertEqual(l.movableCards, [.accounts, .scanReceipt, .month, .comparison, .upcoming, .topCategories, .investments,
                                        .performance, .cashAhead, .subscriptions, .whatChanged, .household])
        l.move(fromOffsets: IndexSet(integer: 0), toOffset: 6)
        XCTAssertEqual(l.movableCards, [.scanReceipt, .month, .comparison, .upcoming, .topCategories, .accounts, .investments,
                                        .performance, .cashAhead, .subscriptions, .whatChanged, .household])
        l.move(fromOffsets: IndexSet([0, 1]), toOffset: 4)
        XCTAssertEqual(l.movableCards, [.comparison, .upcoming, .scanReceipt, .month, .topCategories, .accounts, .investments,
                                        .performance, .cashAhead, .subscriptions, .whatChanged, .household])
        l.move(fromOffsets: IndexSet(integer: 99), toOffset: 0)
        XCTAssertEqual(l.movableCards, [.comparison, .upcoming, .scanReceipt, .month, .topCategories, .accounts, .investments,
                                        .performance, .cashAhead, .subscriptions, .whatChanged, .household],
                       "an out-of-range offset changes nothing")
    }

    /// DASH-3 without drag: the rows' accessibility actions, and "Move up" on Accounts until it is the
    /// first movable card (XCUITest can't perform custom actions; the view maps each to `move(_:by:)`).
    func testAccessibilityMoveActions() {
        var l = DashboardLayout.default
        XCTAssertEqual(l.accessibilityMoves(for: .accounts).map(\.name), ["Move up", "Move down"])
        XCTAssertEqual(l.accessibilityMoves(for: .scanReceipt).map(\.name), ["Move down"], "first: no Move up")
        XCTAssertEqual(l.accessibilityMoves(for: .household).map(\.name), ["Move up"], "last: no Move down")
        XCTAssertTrue(l.accessibilityMoves(for: .review).isEmpty, "the review card doesn't move")
        while let up = l.accessibilityMoves(for: .accounts).first(where: { $0.name == "Move up" }) {
            l.move(.accounts, by: up.offset)
        }
        XCTAssertEqual(l.cards.map(\.card).prefix(2), [.review, .accounts], "right after the review card")
        let down = l.accessibilityMoves(for: .accounts).first { $0.name == "Move down" }
        l.move(.accounts, by: down!.offset)
        XCTAssertEqual(l.movableCards.prefix(2), [.scanReceipt, .accounts])
    }

    func testResetRestoresDefaultOrderAllShown() {
        var l = DashboardLayout.default
        l.move(.investments, by: -3)
        l.setShown(.scanReceipt, false)
        l.setShown(.upcoming, false)
        l.setShown(.performance, true)
        l.setShown(.cashAhead, true)
        l.setShown(.subscriptions, true)
        l.resetToDefault()
        XCTAssertEqual(l, .default)
        XCTAssertFalse(l.isShown(.performance), "Reset hides the optional card again")
        XCTAssertFalse(l.isShown(.cashAhead))
        XCTAssertFalse(l.isShown(.subscriptions))
    }

    /// P3: the optional Performance card is off by default, also when a stored layout (saved before
    /// it existed) lacks it — inserted after Investments, hidden. Turning it on is stored and kept.
    func testPerformanceCardIsHiddenUntilTurnedOn() {
        let before = #"[{"id":"review","shown":true},{"id":"investments","shown":true},{"id":"month","shown":false}]"#
        var l = DashboardLayout.decode(before)
        let order = l.cards.map(\.card)
        XCTAssertEqual(order.firstIndex(of: .performance), order.firstIndex(of: .investments).map { $0 + 1 })
        XCTAssertFalse(l.isShown(.performance))
        XCTAssertFalse(l.visibleCards.contains(.performance))
        XCTAssertTrue(l.isShown(.investments))
        XCTAssertFalse(l.isShown(.month), "the user's choice is kept")
        l.setShown(.performance, true)
        let reread = DashboardLayout.decode(l.encoded())
        XCTAssertTrue(reread.isShown(.performance))
        XCTAssertTrue(l.encoded().contains(#"{"id":"performance","shown":true}"#))
        XCTAssertTrue(DashboardCard.performance.isShownByDefault == false)
        XCTAssertTrue(DashboardCard.allCases.filter { $0 != .performance && $0 != .cashAhead && $0 != .subscriptions && $0 != .whatChanged && $0 != .household }.allSatisfy(\.isShownByDefault))
    }

    /// FORECAST1: the optional Cash ahead card is off by default, also in a stored layout saved before
    /// it existed (inserted after Performance, hidden); turning it on is stored and kept.
    func testCashAheadCardIsHiddenUntilTurnedOn() {
        let before = #"[{"id":"review","shown":true},{"id":"performance","shown":true},{"id":"month","shown":false}]"#
        var l = DashboardLayout.decode(before)
        let order = l.cards.map(\.card)
        XCTAssertEqual(order.firstIndex(of: .cashAhead), order.firstIndex(of: .performance).map { $0 + 1 })
        XCTAssertFalse(l.isShown(.cashAhead))
        XCTAssertTrue(l.isShown(.performance), "the user's choice is kept")
        l.setShown(.cashAhead, true)
        XCTAssertTrue(DashboardLayout.decode(l.encoded()).isShown(.cashAhead))
        XCTAssertTrue(l.encoded().contains(#"{"id":"cashAhead","shown":true}"#))
        XCTAssertFalse(DashboardCard.cashAhead.isShownByDefault)
        XCTAssertEqual(DashboardCard.cashAhead.displayName, "Cash ahead")
        XCTAssertEqual(DashboardCard.cashAhead.editorCaption, "Shows once you have a checking, savings or cash account")
    }

    /// SUBS1: the optional Subscriptions card is off by default, also in a stored layout saved before
    /// it existed (inserted after Cash ahead, hidden); turning it on is stored and kept.
    func testSubscriptionsCardIsHiddenUntilTurnedOn() {
        let before = #"[{"id":"review","shown":true},{"id":"cashAhead","shown":true},{"id":"month","shown":false}]"#
        var l = DashboardLayout.decode(before)
        let order = l.cards.map(\.card)
        XCTAssertEqual(order.firstIndex(of: .subscriptions), order.firstIndex(of: .cashAhead).map { $0 + 1 })
        XCTAssertFalse(l.isShown(.subscriptions))
        XCTAssertTrue(l.isShown(.cashAhead), "the user's choice is kept")
        l.setShown(.subscriptions, true)
        XCTAssertTrue(DashboardLayout.decode(l.encoded()).isShown(.subscriptions))
        XCTAssertTrue(l.encoded().contains(#"{"id":"subscriptions","shown":true}"#))
        XCTAssertFalse(DashboardCard.subscriptions.isShownByDefault)
        XCTAssertEqual(DashboardCard.subscriptions.displayName, "Subscriptions")
        XCTAssertEqual(DashboardCard.subscriptions.editorCaption, "Shows once a recurring charge is found")
    }

    func testEverythingHidden() {
        var l = DashboardLayout.default
        XCTAssertFalse(l.hidesEveryHideableCard)
        for c in l.movableCards { l.setShown(c, false) }
        XCTAssertTrue(l.hidesEveryHideableCard)
        XCTAssertEqual(l.visibleCards, [.review])
    }

    func testEditorCaptions() {
        XCTAssertEqual(DashboardCard.comparison.editorCaption, "Shows once you have transactions")
        XCTAssertEqual(DashboardCard.investments.editorCaption, "Shows once you have an investment account")
        XCTAssertEqual(DashboardCard.review.editorCaption, "Always shown when something needs a check")
        XCTAssertNil(DashboardCard.accounts.editorCaption)
        XCTAssertEqual(DashboardCard.investments.displayName, "Investments")
        XCTAssertEqual(DashboardCard.performance.displayName, "Investment performance")
        XCTAssertEqual(DashboardCard.performance.editorCaption, "Shows once you have holdings from a positions file")
    }

    /// INSIGHT1: the What changed card is optional like Performance — off by default, also when a
    /// stored layout (saved before it existed) lacks it (inserted after Performance, hidden), and
    /// after Reset; turning it on is stored and kept.
    func testWhatChangedCardIsHiddenUntilTurnedOn() {
        XCTAssertFalse(DashboardCard.whatChanged.isShownByDefault)
        XCTAssertEqual(DashboardCard.whatChanged.rawValue, "whatChanged", "pinned stored id (GR-9)")
        let before = #"[{"id":"review","shown":true},{"id":"performance","shown":true},{"id":"month","shown":false}]"#
        var l = DashboardLayout.decode(before)
        let order = l.cards.map(\.card)
        XCTAssertEqual(order.firstIndex(of: .whatChanged), order.firstIndex(of: .subscriptions).map { $0 + 1 })
        XCTAssertFalse(l.isShown(.whatChanged))
        XCTAssertFalse(DashboardLayout.default.isShown(.whatChanged))
        l.setShown(.whatChanged, true)
        XCTAssertTrue(DashboardLayout.decode(l.encoded()).isShown(.whatChanged))
        XCTAssertTrue(l.encoded().contains(#"{"id":"whatChanged","shown":true}"#))
        l.resetToDefault()
        XCTAssertFalse(l.isShown(.whatChanged), "Reset hides the optional card again")
        XCTAssertEqual(DashboardCard.whatChanged.editorCaption, "Shows after three months of history")
    }

    /// HOUSE1: the Household card is optional — off by default, also when a stored layout (saved before
    /// it existed) lacks it (inserted after What changed, hidden), and after Reset; turning it on is
    /// stored and kept.
    func testHouseholdCardIsHiddenUntilTurnedOn() {
        XCTAssertFalse(DashboardCard.household.isShownByDefault)
        XCTAssertEqual(DashboardCard.household.rawValue, "household", "pinned stored id (GR-9)")
        let before = #"[{"id":"review","shown":true},{"id":"whatChanged","shown":true},{"id":"month","shown":false}]"#
        var l = DashboardLayout.decode(before)
        let order = l.cards.map(\.card)
        XCTAssertEqual(order.firstIndex(of: .household), order.firstIndex(of: .whatChanged).map { $0 + 1 })
        XCTAssertFalse(l.isShown(.household))
        XCTAssertTrue(l.isShown(.whatChanged), "the user's choice is kept")
        XCTAssertFalse(DashboardLayout.default.isShown(.household))
        l.setShown(.household, true)
        XCTAssertTrue(DashboardLayout.decode(l.encoded()).isShown(.household))
        XCTAssertTrue(l.encoded().contains(#"{"id":"household","shown":true}"#))
        l.resetToDefault()
        XCTAssertFalse(l.isShown(.household), "Reset hides the optional card again")
        XCTAssertEqual(DashboardCard.household.displayName, "Household")
        XCTAssertEqual(DashboardCard.household.editorCaption, "Shows once your partner's name is set")
    }
}
