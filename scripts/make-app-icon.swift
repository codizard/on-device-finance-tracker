// Renders the app icon (App/Resources/Assets.xcassets/AppIcon.appiconset/*.png) with Core Graphics.
// Run on a Mac from the repo root: `swift scripts/make-app-icon.swift`
// No third-party art: a green gradient (Theme accent green family) with a shield (your money is
// private and protected — everything stays on the iPhone), a rising area chart (tracking spending,
// budgets and net worth over time) and a "$". iOS rounds the corners itself; the square is full bleed.
// Three 1024x1024 variants (iOS 18 single-size icon): Light (any), Dark, Tinted (grayscale on black).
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
    let top: CGColor
    let bottom: CGColor
    let shield: CGColor
    /// Chart line, "$" and area fill base colour.
    let mark: CGColor
    let shadow: Bool
}

let styles = [
    Style(file: "AppIcon.png", top: rgb(0x34E0A8), bottom: rgb(0x0F6E50),
          shield: rgb(0xFFFFFF), mark: rgb(0x0F6E50), shadow: true),
    Style(file: "AppIcon-Dark.png", top: rgb(0x1A2621), bottom: rgb(0x080C0A),
          shield: rgb(0x34E0A8), mark: rgb(0x08130E), shadow: true),
    Style(file: "AppIcon-Tinted.png", top: rgb(0x000000), bottom: rgb(0x000000),
          shield: rgb(0xFFFFFF), mark: rgb(0x000000), shadow: false),
]

func tintedSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: CGColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: name) else { return nil }
    guard let symbol = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) else { return nil }
    let image = NSImage(size: symbol.size)
    image.lockFocus()
    symbol.draw(at: .zero, from: NSRect(origin: .zero, size: symbol.size), operation: .sourceOver, fraction: 1)
    NSColor(cgColor: color)?.set()
    NSRect(origin: .zero, size: symbol.size).fill(using: .sourceAtop)
    image.unlockFocus()
    return image
}

func render(_ style: Style) throws {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw NSError(domain: "icon", code: 1)
    }
    let s = CGFloat(size)
    let cx = s * 0.5

    // Background gradient.
    let gradient = CGGradient(colorsSpace: space, colors: [style.bottom, style.top] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: s, y: s), options: [])

    // Shield with a soft shadow.
    guard let shield = tintedSymbol("shield.fill", pointSize: s * 0.5, weight: .bold, color: style.shield) else {
        throw NSError(domain: "icon", code: 4)
    }
    let targetH = s * 0.66
    let scale = targetH / shield.size.height
    let w = shield.size.width * scale
    let h = shield.size.height * scale
    let shieldRect = CGRect(x: cx - w / 2, y: s * 0.5 - h / 2, width: w, height: h)
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    if style.shadow {
        let sh = NSShadow()
        sh.shadowColor = NSColor(cgColor: rgb(0x00180F, 0.28))
        sh.shadowOffset = NSSize(width: 0, height: -s * 0.013)
        sh.shadowBlurRadius = s * 0.03
        sh.set()
    }
    shield.draw(in: shieldRect, from: NSRect(origin: .zero, size: shield.size), operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    // Rising area chart inside the shield.
    let pts = [
        CGPoint(x: s * 0.375, y: s * 0.445),
        CGPoint(x: s * 0.45,  y: s * 0.475),
        CGPoint(x: s * 0.545, y: s * 0.46),
        CGPoint(x: s * 0.625, y: s * 0.535),
    ]
    let baseY = s * 0.40
    // Area fill (translucent).
    let area = CGMutablePath()
    area.move(to: CGPoint(x: pts.first!.x, y: baseY))
    pts.forEach { area.addLine(to: $0) }
    area.addLine(to: CGPoint(x: pts.last!.x, y: baseY))
    area.closeSubpath()
    ctx.setFillColor(style.mark.copy(alpha: 0.28) ?? style.mark)
    ctx.addPath(area)
    ctx.fillPath()
    // Line.
    let line = CGMutablePath()
    line.move(to: pts.first!)
    pts.dropFirst().forEach { line.addLine(to: $0) }
    ctx.setStrokeColor(style.mark)
    ctx.setLineWidth(s * 0.022)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.addPath(line)
    ctx.strokePath()
    // End marker (the latest point).
    ctx.setFillColor(style.mark)
    let dot = s * 0.026
    ctx.fillEllipse(in: CGRect(x: pts.last!.x - dot, y: pts.last!.y - dot, width: dot * 2, height: dot * 2))

    // "$" high-left in the shield.
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let font = NSFont.systemFont(ofSize: s * 0.15, weight: .heavy)
    let dollar = NSAttributedString(string: "$", attributes: [
        .font: font, .foregroundColor: NSColor(cgColor: style.mark) ?? .black,
    ])
    let dollarSize = dollar.size()
    dollar.draw(at: CGPoint(x: s * 0.44 - dollarSize.width / 2,
                            y: s * 0.60 - dollarSize.height / 2 - font.descender / 2))
    NSGraphicsContext.restoreGraphicsState()

    guard let image = ctx.makeImage() else { throw NSError(domain: "icon", code: 2) }
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "icon", code: 3) }
    let url = URL(fileURLWithPath: out).appendingPathComponent(style.file)
    try png.write(to: url)
    print("wrote \(url.path)")
}

for style in styles { try render(style) }
