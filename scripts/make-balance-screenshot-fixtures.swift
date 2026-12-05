// Renders the balance screenshots used by the A4 tests (App/TestFixtures/balance-*.png).
// Run on a Mac: `swift scripts/make-balance-screenshot-fixtures.swift` from the repo root.
// Synthetic phone screens (828 × 1792, like an iPhone screenshot): made-up names and numbers, no real
// user data. Real on-device Vision OCR runs on them in the app and UI tests
// (`-UITestBalanceScreenshot`, `BalanceScreenshotServiceTests`).
import AppKit

struct Row {
    var text: String
    var size: CGFloat = 34
    var weight: NSFont.Weight = .regular
    var gapBefore: CGFloat = 18
    var secondary = false
}

struct Screen {
    let file: String
    let dark: Bool
    let header: String
    let rows: [Row]
}

func t(_ s: String, _ size: CGFloat = 34, _ w: NSFont.Weight = .regular, gap: CGFloat = 18, secondary: Bool = false) -> Row {
    Row(text: s, size: size, weight: w, gapBefore: gap, secondary: secondary)
}

let screens = [
    // Several accounts (batch): two titles are the sample data's account names (exact-name match),
    // the savings title isn't (listed under "Also on the screenshot").
    Screen(file: "balance-chase-overview.png", dark: false, header: "Accounts", rows: [
        t("Good afternoon", 40, .semibold, gap: 30),
        t("Bank accounts", 30, .semibold, gap: 50, secondary: true),
        t("CHECKING", 32, .semibold, gap: 30), t("$4,512.20", 52, .bold, gap: 10), t("Available balance", 28, gap: 6, secondary: true),
        t("TOTAL SAVINGS (...5678)", 32, .semibold, gap: 50), t("$10,250.00", 52, .bold, gap: 10),
        t("Available balance", 28, gap: 6, secondary: true),
        t("Credit cards", 30, .semibold, gap: 60, secondary: true),
        t("CREDIT CARD", 32, .semibold, gap: 30), t("$803.10", 52, .bold, gap: 10), t("Current balance", 28, gap: 6, secondary: true),
        t("$4,196.90", 36, .semibold, gap: 24), t("Available credit", 28, gap: 6, secondary: true),
    ]),
    // One card (Dark): only "Current balance" may fill; every other amount is excluded or a chip.
    Screen(file: "balance-card-dark.png", dark: true, header: "Credit Card", rows: [
        t("Credit Card ...2468", 34, .semibold, gap: 30),
        t("Current balance", 30, gap: 40, secondary: true), t("$1,203.10", 64, .bold, gap: 8),
        t("Statement balance", 30, gap: 40, secondary: true), t("$950.00", 40, .semibold, gap: 8),
        t("Minimum payment due", 30, gap: 40, secondary: true), t("$35.00", 40, .semibold, gap: 8),
        t("Available credit", 30, gap: 40, secondary: true), t("$7,796.90", 40, .semibold, gap: 8),
        t("Credit limit", 30, gap: 40, secondary: true), t("$9,000.00", 40, .semibold, gap: 8),
        t("As of 10/20/2026", 26, gap: 50, secondary: true),
    ]),
    // Investments (batch, Update Values): the brokerage's per-account balances and a total.
    Screen(file: "balance-fidelity-summary.png", dark: false, header: "Portfolio", rows: [
        t("Total balance", 30, gap: 40, secondary: true), t("$153,210.44", 60, .bold, gap: 8),
        t("Today's change +$1,234.56 (+0.81%)", 28, gap: 12, secondary: true),
        t("Brokerage", 34, .semibold, gap: 60), t("Balance $98,765.43", 32, gap: 10),
        t("401(k)", 34, .semibold, gap: 40), t("Balance $54,444.99", 32, gap: 10),
        t("As of Oct 22, 2026", 26, gap: 60, secondary: true),
    ]),
]

let size = NSSize(width: 828, height: 1792)
let outDir = URL(fileURLWithPath: "App/TestFixtures")

/// Draws at exactly 828 × 1792 pixels (an NSImage would double that on a Retina Mac).
func render(_ file: String, _ draw: () -> Void) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(file))
    print("wrote", file)
}

for screen in screens {
  render(screen.file) {
    let background = screen.dark ? NSColor(white: 0.0, alpha: 1) : NSColor(white: 1, alpha: 1)
    let primary = screen.dark ? NSColor(white: 0.96, alpha: 1) : NSColor(white: 0.07, alpha: 1)
    let secondary = screen.dark ? NSColor(white: 0.62, alpha: 1) : NSColor(white: 0.40, alpha: 1)
    background.setFill()
    NSRect(origin: .zero, size: size).fill()
    // Status bar and a coloured header band, like a bank app.
    let status: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30, weight: .semibold), .foregroundColor: primary]
    ("9:41" as NSString).draw(at: NSPoint(x: 60, y: size.height - 70), withAttributes: status)
    NSColor(calibratedRed: 0.07, green: 0.29, blue: 0.62, alpha: 1).setFill()
    NSRect(x: 0, y: size.height - 210, width: size.width, height: 110).fill()
    let headerAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40, weight: .bold), .foregroundColor: NSColor.white]
    (screen.header as NSString).draw(at: NSPoint(x: 48, y: size.height - 180), withAttributes: headerAttrs)
    var y = size.height - 230
    for row in screen.rows {
        let font = NSFont.systemFont(ofSize: row.size, weight: row.weight)
        y -= row.gapBefore + font.ascender - font.descender
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: row.secondary ? secondary : primary]
        (row.text as NSString).draw(at: NSPoint(x: 48, y: y), withAttributes: attrs)
    }
  }
}

// Not a finance screen (ACC-34): a landscape photo with a caption, no amounts.
render("balance-not-finance.png") {
    NSGradient(starting: NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.35, alpha: 1),
               ending: NSColor(calibratedRed: 0.36, green: 0.42, blue: 0.75, alpha: 1))!
        .draw(in: NSRect(origin: .zero, size: size), angle: 90)
    NSColor(calibratedRed: 0.18, green: 0.24, blue: 0.30, alpha: 1).setFill()
    let mountains = NSBezierPath()
    mountains.move(to: NSPoint(x: 0, y: 0))
    mountains.line(to: NSPoint(x: 0, y: 600))
    mountains.line(to: NSPoint(x: 250, y: 900))
    mountains.line(to: NSPoint(x: 420, y: 700))
    mountains.line(to: NSPoint(x: 620, y: 1050))
    mountains.line(to: NSPoint(x: 828, y: 750))
    mountains.line(to: NSPoint(x: 828, y: 0))
    mountains.close()
    mountains.fill()
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 56, weight: .bold), .foregroundColor: NSColor.white]
    ("Weekend hike" as NSString).draw(at: NSPoint(x: 60, y: 1500), withAttributes: attrs)
    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 34), .foregroundColor: NSColor.white]
    ("Sunrise at the ridge" as NSString).draw(at: NSPoint(x: 60, y: 1430), withAttributes: small)
}
