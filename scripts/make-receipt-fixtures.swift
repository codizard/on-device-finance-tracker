// Renders the receipt photos used by the UI tests (App/TestFixtures/*.png).
// Run on a Mac: `swift scripts/make-receipt-fixtures.swift` from the repo root.
// Each receipt is plain monospaced text on an off-white slip, slightly rotated like a real photo,
// so on-device Vision OCR has realistic (not perfect) input.
import AppKit

struct Receipt {
    let file: String
    let lines: [String]
}

let receipts = [
    Receipt(file: "receipt-grocery.png", lines: [
        "TRADER JOE'S",
        "1234 MAIN ST",
        "SEATTLE WA 98101",
        "",
        "10/04/2026  14:32",
        "",
        "BANANAS            1.29",
        "GREEK YOGURT       5.49",
        "SOURDOUGH BREAD    4.99",
        "COFFEE BEANS       9.96",
        "",
        "SUBTOTAL          21.73",
        "TAX                1.74",
        "TOTAL             23.47",
        "",
        "VISA ****1234     23.47",
        "CHANGE             0.00",
        "",
        "THANK YOU",
    ]),
    Receipt(file: "receipt-cafe.png", lines: [
        "BLUE BOTTLE COFFEE",
        "315 LINDEN ST",
        "",
        "Oct 3, 2026 8:15 AM",
        "",
        "LATTE              5.75",
        "CROISSANT          4.25",
        "",
        "SUBTOTAL          10.00",
        "TAX                1.03",
        "TIP                2.00",
        "AMOUNT DUE        13.03",
        "",
        "MASTERCARD        13.03",
    ]),
]

let size = NSSize(width: 900, height: 1500)
let font = NSFont.monospacedSystemFont(ofSize: 34, weight: .medium)
let outDir = URL(fileURLWithPath: "App/TestFixtures")

for receipt in receipts {
    let image = NSImage(size: size)
    image.lockFocus()
    NSColor(white: 0.35, alpha: 1).setFill()           // table under the slip
    NSRect(origin: .zero, size: size).fill()
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.translateBy(x: size.width / 2, y: size.height / 2)
    ctx.rotate(by: 0.015)                                // a little skew, like a hand-held photo
    ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
    NSColor(calibratedRed: 0.98, green: 0.97, blue: 0.94, alpha: 1).setFill()
    NSRect(x: 110, y: 60, width: 680, height: 1380).fill()
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(white: 0.1, alpha: 1)]
    var y: CGFloat = 1360
    for line in receipt.lines {
        (line as NSString).draw(at: NSPoint(x: 150, y: y), withAttributes: attributes)
        y -= 56
    }
    image.unlockFocus()
    let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(receipt.file))
    print("wrote", receipt.file)
}
