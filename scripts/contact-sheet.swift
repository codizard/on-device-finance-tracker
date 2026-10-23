// Tiles screenshots into one labelled PNG so a whole flow can be reviewed in one look.
//   swift scripts/contact-sheet.swift <out.png> <img1.png> [img2.png ...]
// Each tile is 300 px wide with its file name underneath; 4 tiles per row.
import AppKit

let args = CommandLine.arguments.dropFirst()
guard args.count >= 2 else { print("usage: contact-sheet.swift out.png in1.png ..."); exit(1) }
let out = URL(fileURLWithPath: args.first!)
let inputs = args.dropFirst().map { URL(fileURLWithPath: $0) }

let tileWidth: CGFloat = 300, labelHeight: CGFloat = 28, gap: CGFloat = 12, perRow = 4
let images = inputs.compactMap { url in NSImage(contentsOf: url).map { (url, $0) } }
let tileHeight = images.map { tileWidth * $0.1.size.height / max($0.1.size.width, 1) }.max() ?? 600
let rows = (images.count + perRow - 1) / perRow
let columns = min(images.count, perRow)
let size = NSSize(width: CGFloat(columns) * (tileWidth + gap) + gap,
                  height: CGFloat(rows) * (tileHeight + labelHeight + gap) + gap)

let sheet = NSImage(size: size)
sheet.lockFocus()
NSColor(white: 0.9, alpha: 1).setFill()
NSRect(origin: .zero, size: size).fill()
let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)]
for (i, (url, image)) in images.enumerated() {
    let col = CGFloat(i % perRow), row = CGFloat(i / perRow)
    let x = gap + col * (tileWidth + gap)
    let top = size.height - gap - row * (tileHeight + labelHeight + gap)
    let h = tileWidth * image.size.height / max(image.size.width, 1)
    image.draw(in: NSRect(x: x, y: top - h, width: tileWidth, height: h))
    (url.deletingPathExtension().lastPathComponent as NSString)
        .draw(at: NSPoint(x: x, y: top - tileHeight - labelHeight + 6), withAttributes: attributes)
}
sheet.unlockFocus()
let rep = NSBitmapImageRep(data: sheet.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: out)
print("wrote \(out.path) (\(images.count) tiles)")
