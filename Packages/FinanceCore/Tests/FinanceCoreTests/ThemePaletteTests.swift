import XCTest
@testable import FinanceCore

/// THEME-6 / THEME-8: contrast in every combination, no exceptions.
final class ThemePaletteTests: XCTestCase {
    func testEveryTextValueMeetsItsTarget() {
        for (name, c) in ThemePalette.allColors {
            for bg in ThemePalette.lightBackgrounds {
                XCTAssertGreaterThanOrEqual(Contrast.ratio(c.light, bg), 4.5, "\(name) light on \(bg)")
                XCTAssertGreaterThanOrEqual(Contrast.ratio(c.icLight, bg), 7, "\(name) IC light on \(bg)")
            }
            for bg in ThemePalette.darkBackgrounds {
                XCTAssertGreaterThanOrEqual(Contrast.ratio(c.dark, bg), 4.5, "\(name) dark on \(bg)")
                XCTAssertGreaterThanOrEqual(Contrast.ratio(c.icDark, bg), 7, "\(name) IC dark on \(bg)")
            }
        }
    }

    func testWhiteGlyphOnEveryFill() {
        for (name, c) in ThemePalette.allColors {
            XCTAssertGreaterThanOrEqual(Contrast.ratio("#FFFFFF", c.fillHex(increasedContrast: false)), 3, name)
            XCTAssertGreaterThanOrEqual(Contrast.ratio("#FFFFFF", c.fillHex(increasedContrast: true)), 3, name)
        }
    }

    /// Negative control: today's light green as text fails the target (so the test has teeth).
    func testOldLightGreenWouldFail() {
        XCTAssertLessThan(Contrast.ratio("#1EA67A", "#FFFFFF"), 4.5)
        XCTAssertLessThan(Contrast.ratio("#34C759", "#FFFFFF"), 4.5)
    }

    func testContrastFunction() {
        XCTAssertEqual(Contrast.ratio("#000000", "#FFFFFF"), 21, accuracy: 0.01)
        XCTAssertEqual(Contrast.ratio("#FFFFFF", "#FFFFFF"), 1, accuracy: 0.001)
        XCTAssertEqual(Contrast.ratio("#777777", "#FFFFFF"), 4.48, accuracy: 0.02)
        XCTAssertEqual(Contrast.ratio("nope", "#FFFFFF"), 1)
    }

    func testStoredChoicesReadSafely() {
        XCTAssertEqual(AppearanceChoice.stored(nil), .system)
        XCTAssertEqual(AppearanceChoice.stored("dark"), .dark)
        XCTAssertEqual(AppearanceChoice.stored("Dark"), .system)
        XCTAssertEqual(AccentChoice.stored(nil), .green)
        XCTAssertEqual(AccentChoice.stored("teal"), .teal)
        XCTAssertEqual(AccentChoice.stored("orange"), .green, "a removed or unknown accent reads as the default")
        // Pinned raw values (GR-9: they are stored).
        XCTAssertEqual(AppearanceChoice.allCases.map(\.rawValue), ["system", "light", "dark"])
        XCTAssertEqual(AccentChoice.allCases.map(\.rawValue), ["green", "blue", "indigo", "purple", "teal", "graphite"])
    }

    /// THEME-3 (unit half): what Settings writes, and that it reads back.
    func testStoredValues() {
        XCTAssertNil(AppearanceChoice.system.storedValue)
        XCTAssertEqual(AppearanceChoice.dark.storedValue, "dark")
        XCTAssertNil(AccentChoice.green.storedValue)
        XCTAssertEqual(AccentChoice.teal.storedValue, "teal")
        for c in AppearanceChoice.allCases { XCTAssertEqual(AppearanceChoice.stored(c.storedValue), c) }
        for c in AccentChoice.allCases { XCTAssertEqual(AccentChoice.stored(c.storedValue), c) }
    }

    func testGlyphOnEveryCuratedFillIsReadable() {
        XCTAssertEqual(curated.count, 13)
        for hex in curated {
            let glyph = CategoryColorContrast.glyphHex(onFill: hex)
            XCTAssertGreaterThanOrEqual(Contrast.ratio(glyph, hex), 3, "\(hex) with \(glyph)")
        }
        XCTAssertEqual(CategoryColorContrast.glyphHex(onFill: "#FFCC00"), "#000000", "black on yellow")
        XCTAssertEqual(CategoryColorContrast.glyphHex(onFill: "#007AFF"), "#FFFFFF")
    }

    private let curated = CategoryColorContrast.curated

    func testCategoryRenderVariantReachesThreeToOne() {
        for hex in curated {
            let light = CategoryColorContrast.renderHex(hex, dark: false)
            let dark = CategoryColorContrast.renderHex(hex, dark: true)
            XCTAssertGreaterThanOrEqual(Contrast.ratio(light, "#FFFFFF"), 3, "\(hex) light → \(light)")
            XCTAssertGreaterThanOrEqual(Contrast.ratio(dark, "#1C1C1E"), 3, "\(hex) dark → \(dark)")
        }
        // A colour that already passes is drawn as stored.
        XCTAssertEqual(CategoryColorContrast.renderHex("#007AFF", dark: false), "#007AFF")
        // Malformed stays as is (the app draws gray for it).
        XCTAssertEqual(CategoryColorContrast.renderHex("zz", dark: true), "zz")
    }
}
