// Renders the app icon (App/Resources/Assets.xcassets/AppIcon.appiconset/*.png) with Core Graphics.
// Run on a Mac from the repo root: `swift scripts/make-app-icon.swift`
// No third-party art: a green square (Theme accent green family, #1EA67A) with three white rising
// bars and a "$" coin above them. iOS rounds the corners itself, so the square is full bleed and opaque.
// Three 1024x1024 variants (iOS 18 single-size icon): Light (any), Dark, Tinted (grayscale glyph on
// black; the system tints it).
import AppKit
import CoreGraphics

let size = 1024
let out = "App/Resources/Assets.xcassets/AppIcon.appiconset"

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

struct Style {
    let file: String
    /// Background gradient, top to bottom.
    let top: CGColor
    let bottom: CGColor
    /// Chart line, coin rim and the faint grid.
    let glyph: CGColor
    let coinFill: CGColor
    let coinMark: CGColor
    let grid: CGColor
}

let styles = [
    Style(file: "AppIcon.png", top: rgb(0x26D19A), bottom: rgb(0x177D5C), glyph: rgb(0xFFFFFF),
          coinFill: rgb(0xFFFFFF), coinMark: rgb(0x1EA67A), grid: rgb(0xFFFFFF, 0.18)),
    Style(file: "AppIcon-Dark.png", top: rgb(0x16201C), bottom: rgb(0x0A0F0D), glyph: rgb(0x26D19A),
          coinFill: rgb(0x26D19A), coinMark: rgb(0x0A0F0D), grid: rgb(0x26D19A, 0.16)),
    Style(file: "AppIcon-Tinted.png", top: rgb(0x000000), bottom: rgb(0x000000), glyph: rgb(0xFFFFFF),
          coinFill: rgb(0xFFFFFF), coinMark: rgb(0x000000), grid: rgb(0xFFFFFF, 0.16)),
]

func render(_ style: Style) throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw NSError(domain: "icon", code: 1)
    }
    let s = CGFloat(size)

    // Background (Core Graphics' origin is bottom-left: "top" is drawn at y = s).
    let gradient = CGGradient(colorsSpace: space, colors: [style.bottom, style.top] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: s), options: [])

    // Three rising bars, rounded.
    ctx.setFillColor(style.glyph)
    let barWidth = s * 0.15
    let gap = s * 0.06
    let baseY = s * 0.17
    let heights: [CGFloat] = [0.18, 0.29, 0.40]
    for (i, h) in heights.enumerated() {
        let x = s * 0.215 + CGFloat(i) * (barWidth + gap)
        let rect = CGRect(x: x, y: baseY, width: barWidth, height: s * h)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: barWidth * 0.3, cornerHeight: barWidth * 0.3, transform: nil))
    }
    ctx.fillPath()
    // A faint baseline under the bars.
    ctx.setFillColor(style.grid)
    ctx.fill(CGRect(x: s * 0.18, y: baseY - s * 0.045, width: s * 0.64, height: s * 0.02))

    // A coin with "$" above the tallest bar: money, going up.
    let center = CGPoint(x: s * 0.71, y: s * 0.75)
    let radius = s * 0.13
    ctx.setFillColor(style.coinFill)
    ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ctx.setStrokeColor(style.coinMark)
    ctx.setLineWidth(s * 0.014)
    let inner = radius * 0.78
    ctx.strokeEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let font = NSFont.systemFont(ofSize: radius * 1.25, weight: .heavy)
    let text = NSAttributedString(string: "$", attributes: [
        .font: font, .foregroundColor: NSColor(cgColor: style.coinMark) ?? .black,
    ])
    let textSize = text.size()
    text.draw(at: CGPoint(x: center.x - textSize.width / 2, y: center.y - textSize.height / 2 - font.descender / 2))
    NSGraphicsContext.restoreGraphicsState()

    guard let image = ctx.makeImage() else { throw NSError(domain: "icon", code: 2) }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "icon", code: 3) }
    let url = URL(fileURLWithPath: out).appendingPathComponent(style.file)
    try png.write(to: url)
    print("wrote \(url.path)")
}

for style in styles { try render(style) }
