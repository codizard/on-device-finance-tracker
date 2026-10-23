import XCTest
import SwiftUI
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// A stored preference this build doesn't understand (written by a newer build, or damaged) reads as
/// the default, and is NOT rewritten until the user chooses (THEMES_AND_DASHBOARD.md §6 rules,
/// DASH-11). Rewriting it on read would lose a newer build's choice after a downgrade then upgrade.
/// The screens that read these keys are rendered for real, in a window, and the raw values compared.
@MainActor
final class PreferencesNotRewrittenTests: XCTestCase {
    private let keys = [Theme.accentKey, Theme.appearanceKey, DashboardLayoutStore.key]
    private var saved: [String: Any] = [:]
    private var window: UIWindow?

    override func setUp() {
        super.setUp()
        for key in keys { saved[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        for key in keys { UserDefaults.standard.set(saved[key], forKey: key) }
        Theme.applyToWindows()
        super.tearDown()
    }

    /// Renders the Dashboard, its editor and Settings (every reader of these keys) and applies the
    /// theme to the windows, as a launch does.
    private func renderReaders() throws {
        let container = try PersistenceController.makeInMemoryContainer()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let readers = VStack {
            NavigationStack { DashboardView() }
            NavigationStack { SettingsView() }
            DashboardEditView()
        }
        .modelContainer(container)
        window.rootViewController = UIHostingController(rootView: readers)
        window.isHidden = false
        self.window = window
        Theme.applyToWindows()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        window.layoutIfNeeded()
    }

    func testUnknownAccentAndAppearanceAreNotRewritten() throws {
        UserDefaults.standard.set("orange", forKey: Theme.accentKey)
        UserDefaults.standard.set("sepia", forKey: Theme.appearanceKey)
        XCTAssertEqual(Theme.storedAccent, .green, "an unknown accent reads as the default")
        XCTAssertEqual(Theme.storedAppearance, .system, "an unknown appearance reads as the default")

        try renderReaders()

        XCTAssertEqual(UserDefaults.standard.string(forKey: Theme.accentKey), "orange")
        XCTAssertEqual(UserDefaults.standard.string(forKey: Theme.appearanceKey), "sepia")
    }

    func testUndecodableDashboardLayoutIsNotRewritten() throws {
        let damaged = #"[{"id":"month","shown":tru"#
        UserDefaults.standard.set(damaged, forKey: DashboardLayoutStore.key)
        XCTAssertEqual(DashboardLayout.decode(damaged), .default, "reads as the default layout")

        try renderReaders()

        XCTAssertEqual(UserDefaults.standard.string(forKey: DashboardLayoutStore.key), damaged)
    }

    func testLayoutFromANewerBuildIsNotRewrittenOnRead() throws {
        // Readable but not in this build's shape: an unknown card, an unknown field, no investments.
        let newer = #"[{"id":"widgetStack","shown":true,"size":2},{"id":"accounts","shown":false}]"#
        UserDefaults.standard.set(newer, forKey: DashboardLayoutStore.key)

        try renderReaders()

        XCTAssertEqual(UserDefaults.standard.string(forKey: DashboardLayoutStore.key), newer,
                       "normalizing on read (investments inserted, review first) is not written back")
    }
}
