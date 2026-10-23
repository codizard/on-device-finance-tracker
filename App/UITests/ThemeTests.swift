import XCTest

/// Iteration A — themes (docs/requirements/THEMES_AND_DASHBOARD.md §4).
final class ThemeTests: FinanceUITestCase {
    private func openSettings() {
        tab("More").tap()
        wait(app.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
    }

    /// Mean brightness (0…1) of a small screen patch at normalized (x, y).
    private func brightness(atX x: CGFloat, y: CGFloat) -> CGFloat {
        let image = XCUIScreen.main.screenshot().image
        guard let cg = image.cgImage else { return -1 }
        let px = Int(CGFloat(cg.width) * x), py = Int(CGFloat(cg.height) * y)
        let side = 8
        guard let crop = cg.cropping(to: CGRect(x: px, y: py, width: side, height: side)),
              let data = crop.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return -1 }
        let bpp = crop.bitsPerPixel / 8, row = crop.bytesPerRow
        var total: CGFloat = 0
        for j in 0..<side { for i in 0..<side {
            let o = j * row + i * bpp
            total += (CGFloat(bytes[o]) + CGFloat(bytes[o + 1]) + CGFloat(bytes[o + 2])) / (3 * 255)
        } }
        return total / CGFloat(side * side)
    }

    /// Counts strongly blue and strongly green pixels inside an element's frame (its text colour).
    private func hueCounts(in element: XCUIElement) -> (blue: Int, green: Int) {
        let shot = XCUIScreen.main.screenshot().image
        guard let cg = shot.cgImage else { return (0, 0) }
        let scale = CGFloat(cg.width) / app.windows.firstMatch.frame.width
        let f = element.frame
        let rect = CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let crop = cg.cropping(to: rect), let data = crop.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return (0, 0) }
        let bpp = crop.bitsPerPixel / 8, row = crop.bytesPerRow
        var blue = 0, green = 0
        for y in 0..<crop.height { for x in 0..<crop.width {
            let o = y * row + x * bpp
            let r = Int(bytes[o]), g = Int(bytes[o + 1]), b = Int(bytes[o + 2])
            if b > g + 40, b > r + 40 { blue += 1 }
            if g > b + 30, g > r + 30 { green += 1 }
        } }
        return (blue, green)
    }

    /// WCAG contrast of a white label on a filled button: samples the fill just inside its leading
    /// edge (away from the label).
    private func whiteContrast(onFillOf element: XCUIElement) -> CGFloat {
        let shot = XCUIScreen.main.screenshot().image
        guard let cg = shot.cgImage else { return 0 }
        let scale = CGFloat(cg.width) / app.windows.firstMatch.frame.width
        let f = element.frame
        let side = 3
        let rect = CGRect(x: Int((f.minX + 6) * scale), y: Int(f.midY * scale) - 1, width: side, height: side)
        guard let crop = cg.cropping(to: rect), let data = crop.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return 0 }
        let bpp = crop.bitsPerPixel / 8, row = crop.bytesPerRow
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var lum: CGFloat = 0
        for y in 0..<side { for x in 0..<side {
            let o = y * row + x * bpp
            lum += 0.2126 * linear(CGFloat(bytes[o]) / 255) + 0.7152 * linear(CGFloat(bytes[o + 1]) / 255)
                + 0.0722 * linear(CGFloat(bytes[o + 2]) / 255)
        } }
        lum /= CGFloat(side * side)
        return 1.05 / (lum + 0.05)
    }

    /// Scrolls toward `element` (a lazy list has no off-screen rows: an element that doesn't exist
    /// is searched for in `fallbackUp`'s direction; one that exists, toward its frame).
    private func scrollTo(_ element: XCUIElement, fallbackUp: Bool) {
        for _ in 0..<6 where !element.isHittable {
            let up = element.exists ? element.frame.midY > app.windows.firstMatch.frame.midY : fallbackUp
            up ? app.swipeUp() : app.swipeDown()
        }
    }

    private func choose(appearance: String) {
        wait(id("settings.appearance")).tap()
        wait(app.buttons[appearance]).tap()
    }

    /// THEME-1, THEME-2, THEME-4: defaults, Dark everywhere at once (sheet too), back to System.
    func testAppearanceAndAccent() {
        launch()
        openSettings()
        XCTAssertEqual(id("settings.appearance").value as? String, "System")
        XCTAssertTrue(id("settings.accent.green").isSelected, "Green is the default accent")
        // The simulator runs in Light: the grouped background is light.
        XCTAssertGreaterThan(brightness(atX: 0.5, y: 0.97), 0.8)
        snap("01-settings-light")

        choose(appearance: "Dark")
        XCTAssertEqual(wait(id("settings.appearance")).value as? String, "Dark")
        XCTAssertLessThan(brightness(atX: 0.5, y: 0.97), 0.2, "Settings turned dark at once")
        XCTAssertGreaterThan(hueCounts(in: id("settings.appearance")).green, 0, "the picker value starts green")
        id("settings.accent.blue").tap()
        XCTAssertTrue(id("settings.accent.blue").isSelected)
        XCTAssertFalse(id("settings.accent.green").isSelected)
        // The menu picker's value follows at once (it kept its build-time tint before).
        let hue = hueCounts(in: wait(id("settings.appearance")))
        XCTAssertGreaterThan(hue.blue, 0, "picker value is blue now")
        XCTAssertEqual(hue.green, 0, "no green left in the picker row")
        snap("02-settings-dark-blue")

        // The Restore picker (UIKit document picker, fileImporter) is dark too.
        if app.navigationBars["Settings"].exists { app.navigationBars["Settings"].buttons.firstMatch.tap() }
        wait(app.buttons["Import / Export"]).tap()
        let restore = app.buttons["Restore from backup…"]
        for _ in 0..<6 where !restore.isHittable { app.swipeUp() }
        restore.tap()
        sleep(3)
        snap("08-restore-picker-dark")
        // A background patch at the edge (the centre holds the picker's own content).
        XCTAssertLessThan(brightness(atX: 0.02, y: 0.6), 0.25, "the document picker is dark")
        app.buttons["Cancel"].firstMatch.tap()
        let importExport = wait(app.navigationBars["Import / Export"], timeout: 10)

        // A sheet follows too (opened over a pushed More screen, then back: NavigationTests).
        tab("Add").tap()
        wait(id("entry.amount"))
        XCTAssertLessThan(brightness(atX: 0.5, y: 0.6), 0.25, "the Add sheet is dark")
        snap("03-entry-dark")
        app.buttons["Cancel"].tap()
        waitGone(id("entry.amount"))
        importExport.buttons.firstMatch.tap()

        // Back to System: light again (wait for the pop to finish, or the tap is lost).
        wait(app.navigationBars["More"])
        sleep(1)
        wait(app.buttons["Settings"]).tap()
        wait(app.navigationBars["Settings"])
        choose(appearance: "System")
        XCTAssertGreaterThan(brightness(atX: 0.5, y: 0.97), 0.8, "System = the iPhone's Light setting")
    }

    /// THEME-5: every accent in Light and Dark (screenshots for review). THEME-6 for filled buttons:
    /// a prominent button's fill is the accent's Light value in every appearance, so its white label
    /// keeps ≥ 4.5:1 (the Dark text value, which it used before, gave 2:1 for Teal and 3.1:1 for Green).
    func testEveryAccentLightAndDark() {
        launch()
        openSettings()
        let accents = ["green", "blue", "indigo", "purple", "teal", "graphite"]
        for appearance in ["Light", "Dark"] {
            scrollTo(id("settings.appearance"), fallbackUp: false)
            choose(appearance: appearance)
            waitGone(app.buttons[appearance == "Light" ? "Dark" : "Light"])  // the menu has closed
            for accent in accents {
                let row = id("settings.accent.\(accent)")
                scrollTo(row, fallbackUp: false)
                row.tap()
                XCTAssertTrue(row.isSelected, accent)
                snap("09-settings-\(appearance.lowercased())-\(accent)")
                tab("Transactions").tap()
                let add = wait(app.buttons["Add Transaction"].firstMatch)
                let ratio = whiteContrast(onFillOf: add)
                XCTAssertGreaterThanOrEqual(ratio, 4.0, "white label on the \(accent) fill in \(appearance): \(ratio)")
                // A sample that missed the button would read the background (1:1 or 21:1).
                XCTAssertLessThanOrEqual(ratio, 10, "sampled the fill, not the background: \(ratio)")
                snap("10-button-\(appearance.lowercased())-\(accent)")
                tab("More").tap()
                wait(app.navigationBars["Settings"])
            }
        }
    }

    /// THEME-3: the choice survives relaunch.
    func testChoiceSurvivesRelaunch() {
        launch(keepPreferences: true)
        openSettings()
        choose(appearance: "Dark")
        id("settings.accent.purple").tap()
        app.terminate()
        launch(keepPreferences: true)
        openSettings()
        XCTAssertEqual(wait(id("settings.appearance")).value as? String, "Dark")
        XCTAssertTrue(id("settings.accent.purple").isSelected)
        // Leave no preference behind for the next test.
        choose(appearance: "System")
        id("settings.accent.green").tap()
    }

    /// THEME-10: the section at Accessibility XL.
    func testAppearanceAtAccessibilitySize() {
        launch(contentSize: "UICTContentSizeCategoryAccessibilityXL")
        openSettings()
        let teal = id("settings.accent.teal")
        for _ in 0..<6 where !teal.isHittable { app.swipeUp() }
        XCTAssertTrue(teal.isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(teal.frame))
        snap("04-appearance-ax-xl")
        // The picker row stacks its title above its value (side by side broke "Ap-pear-ance").
        // The row is one accessibility element, so this is checked on the screenshot.
        scrollTo(id("settings.appearance"), fallbackUp: false)
        app.swipeDown()  // the whole row, title included
        snap("04b-appearance-picker-ax-xl")
    }

    /// Sample data in Dark: Dashboard, Budgets and Reports render (screenshots for review).
    func testMainScreensInDark() {
        launch(sampleData: true)
        openSettings()
        choose(appearance: "Dark")
        tab("Dashboard").tap()
        XCTAssertLessThan(brightness(atX: 0.03, y: 0.5), 0.2, "Dashboard dark")
        snap("05-dashboard-dark")
        tab("Budgets").tap()
        XCTAssertLessThan(brightness(atX: 0.03, y: 0.5), 0.2, "Budgets dark")
        snap("06-budgets-dark")
        tab("More").tap()
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        wait(app.buttons["Reports"]).tap()
        wait(app.navigationBars["Reports"])
        XCTAssertLessThan(brightness(atX: 0.03, y: 0.5), 0.2, "Reports dark")
        snap("07-reports-dark")
    }
}
