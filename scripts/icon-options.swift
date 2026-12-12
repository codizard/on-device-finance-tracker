// Renders a contact sheet of app-icon CONCEPTS (not the shipping icon): variations on
// shield + "$" + chart, so we can pick the arrangement. Run: swift scripts/icon-options.swift /abs/out.png
import AppKit
import CoreGraphics

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-options.png"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF)/255, green: CGFloat((hex >> 8) & 0xFF)/255,
            blue: CGFloat(hex & 0xFF)/255, alpha: a)
}
let white = rgb(0xFFFFFF)
let green = rgb(0x0F6E50)

func tintedSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: CGColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: name) else { return nil }
    guard let sym = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) else { return nil }
    let img = NSImage(size: sym.size)
    img.lockFocus()
    sym.draw(at: .zero, from: NSRect(origin: .zero, size: sym.size), operation: .sourceOver, fraction: 1)
    NSColor(cgColor: color)?.set()
    NSRect(origin: .zero, size: sym.size).fill(using: .sourceAtop)
    img.unlockFocus()
    return img
}
func shield(_ ctx: CGContext, center: CGPoint, height: CGFloat, color: CGColor, filled: Bool) {
    let name = filled ? "shield.fill" : "shield"
    guard let img = tintedSymbol(name, pointSize: height, weight: .bold, color: color) else { return }
    let scale = height / img.size.height
    let w = img.size.width*scale, h = img.size.height*scale
    let r = CGRect(x: center.x - w/2, y: center.y - h/2, width: w, height: h)
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
    img.draw(in: r, from: NSRect(origin: .zero, size: img.size), operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
}
func dollar(_ ctx: CGContext, center: CGPoint, size: CGFloat, color: CGColor, weight: NSFont.Weight = .heavy) {
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
    let f = NSFont.systemFont(ofSize: size, weight: weight)
    let a = NSAttributedString(string: "$", attributes: [.font: f, .foregroundColor: NSColor(cgColor: color) ?? .black])
    let sz = a.size()
    a.draw(at: CGPoint(x: center.x - sz.width/2, y: center.y - sz.height/2 - f.descender/2))
    NSGraphicsContext.restoreGraphicsState()
}
func bars(_ ctx: CGContext, centerX: CGFloat, baseY: CGFloat, bw: CGFloat, gap: CGFloat, heights: [CGFloat], color: CGColor) {
    ctx.setFillColor(color)
    let total = bw*CGFloat(heights.count) + gap*CGFloat(heights.count-1)
    let start = centerX - total/2
    for (i,h) in heights.enumerated() {
        let x = start + CGFloat(i)*(bw+gap)
        ctx.addPath(CGPath(roundedRect: CGRect(x:x,y:baseY,width:bw,height:h), cornerWidth: bw*0.34, cornerHeight: bw*0.34, transform: nil))
    }
    ctx.fillPath()
}
func lineChart(_ ctx: CGContext, cx: CGFloat, cy: CGFloat, t: CGFloat, color: CGColor, filled: Bool) {
    let xs: [CGFloat] = [-0.17, -0.055, 0.06, 0.17]
    let ys: [CGFloat] = [-0.06, 0.0, -0.02, 0.1]
    let pts = zip(xs, ys).map { CGPoint(x: cx + $0*t, y: cy + $1*t) }
    if filled {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: pts[0].x, y: cy - 0.12*t))
        for q in pts { p.addLine(to: q) }
        p.addLine(to: CGPoint(x: pts.last!.x, y: cy - 0.12*t))
        p.closeSubpath()
        ctx.setFillColor(rgb(0x0F6E50, 0.35)); ctx.addPath(p); ctx.fillPath()
    }
    let line = CGMutablePath(); line.move(to: pts[0]); for q in pts.dropFirst() { line.addLine(to: q) }
    ctx.setStrokeColor(color); ctx.setLineWidth(t*0.03); ctx.setLineJoin(.round); ctx.setLineCap(.round)
    ctx.addPath(line); ctx.strokePath()
    ctx.setFillColor(color)
    ctx.fillEllipse(in: CGRect(x: pts.last!.x - t*0.028, y: pts.last!.y - t*0.028, width: t*0.056, height: t*0.056))
}
func donut(_ ctx: CGContext, center: CGPoint, radius: CGFloat, thickness: CGFloat, color: CGColor) {
    ctx.setStrokeColor(color); ctx.setLineWidth(thickness)
    ctx.strokeEllipse(in: CGRect(x: center.x-radius, y: center.y-radius, width: radius*2, height: radius*2))
}

typealias Concept = (CGContext, CGRect) -> Void
let concepts: [(String, Concept)] = [
    ("1", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        dollar(ctx, center: CGPoint(x:r.midX, y:r.midY+t*0.11), size: t*0.17, color: green)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.14, bw: t*0.05, gap: t*0.028, heights: [t*0.06,t*0.095,t*0.13], color: green) }),
    ("2", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.1, bw: t*0.055, gap: t*0.03, heights: [t*0.09,t*0.14,t*0.19], color: green)
        dollar(ctx, center: CGPoint(x:r.midX+t*0.11, y:r.midY+t*0.16), size: t*0.12, color: green) }),
    ("3", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.16, bw: t*0.06, gap: t*0.032, heights: [t*0.12,t*0.2,t*0.28], color: green)
        dollar(ctx, center: CGPoint(x:r.midX-t*0.13, y:r.midY+t*0.16), size: t*0.11, color: green) }),
    ("4", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        dollar(ctx, center: CGPoint(x:r.midX, y:r.midY+t*0.04), size: t*0.26, color: green)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.18, bw: t*0.038, gap: t*0.022, heights: [t*0.04,t*0.06,t*0.08], color: green) }),
    ("5", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        lineChart(ctx, cx: r.midX, cy: r.midY-t*0.02, t: t, color: green, filled: false)
        dollar(ctx, center: CGPoint(x:r.midX, y:r.midY+t*0.16), size: t*0.12, color: green) }),
    ("6", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        lineChart(ctx, cx: r.midX, cy: r.midY-t*0.04, t: t, color: green, filled: true)
        dollar(ctx, center: CGPoint(x:r.midX-t*0.12, y:r.midY+t*0.15), size: t*0.12, color: green) }),
    ("7", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        dollar(ctx, center: CGPoint(x:r.midX-t*0.1, y:r.midY+t*0.02), size: t*0.19, color: green)
        bars(ctx, centerX: r.midX+t*0.12, baseY: r.midY-t*0.06, bw: t*0.035, gap: t*0.02, heights: [t*0.07,t*0.11,t*0.15], color: green) }),
    ("8", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        donut(ctx, center: CGPoint(x:r.midX,y:r.midY+t*0.03), radius: t*0.15, thickness: t*0.05, color: green)
        dollar(ctx, center: CGPoint(x:r.midX, y:r.midY+t*0.03), size: t*0.15, color: green) }),
    ("9", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.12, bw: t*0.05, gap: t*0.028, heights: [t*0.08,t*0.12,t*0.17], color: green)
        lineChart(ctx, cx: r.midX, cy: r.midY+t*0.02, t: t*0.9, color: green, filled: false) }),
    ("10", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.76, color: white, filled: false)
        dollar(ctx, center: CGPoint(x:r.midX, y:r.midY+t*0.1), size: t*0.15, color: white)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.13, bw: t*0.048, gap: t*0.026, heights: [t*0.06,t*0.09,t*0.12], color: white) }),
    ("11", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        // coin ($) above a 3-bar chart
        ctx.setFillColor(green); ctx.fillEllipse(in: CGRect(x:r.midX-t*0.1, y:r.midY+t*0.05, width:t*0.2, height:t*0.2))
        dollar(ctx, center: CGPoint(x:r.midX, y:r.midY+t*0.15), size: t*0.14, color: white)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.15, bw: t*0.045, gap: t*0.025, heights: [t*0.05,t*0.08,t*0.11], color: green) }),
    ("12", { ctx, r in let t=r.width; shield(ctx, center: CGPoint(x:r.midX,y:r.midY), height: t*0.74, color: white, filled: true)
        bars(ctx, centerX: r.midX, baseY: r.midY-t*0.14, bw: t*0.07, gap: t*0.03, heights: [t*0.14,t*0.22,t*0.3], color: rgb(0x0F6E50,0.28))
        dollar(ctx, center: CGPoint(x:r.midX, y:r.midY+t*0.0), size: t*0.24, color: green) }),
]

let cols = 4, rows = 3
let tile: CGFloat = 340, gap: CGFloat = 28, margin: CGFloat = 28
let sheetW = Int(margin*2 + CGFloat(cols)*tile + CGFloat(cols-1)*gap)
let sheetH = Int(margin*2 + CGFloat(rows)*tile + CGFloat(rows-1)*gap)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: sheetW, height: sheetH, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
ctx.setFillColor(rgb(0x0E1512)); ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

for (idx, concept) in concepts.enumerated() {
    let col = idx % cols, row = idx / cols
    let x = margin + CGFloat(col)*(tile+gap)
    let y = CGFloat(sheetH) - margin - tile - CGFloat(row)*(tile+gap)
    let r = CGRect(x: x, y: y, width: tile, height: tile)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: tile*0.22, cornerHeight: tile*0.22, transform: nil)); ctx.clip()
    let grad = CGGradient(colorsSpace: space, colors: [rgb(0x0F6E50), rgb(0x34E0A8)] as CFArray, locations: [0,1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x:r.minX,y:r.minY), end: CGPoint(x:r.maxX,y:r.maxY), options: [])
    concept.1(ctx, r)
    ctx.restoreGState()
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ns
    let f = NSFont.systemFont(ofSize: tile*0.1, weight: .bold)
    let a = NSAttributedString(string: concept.0, attributes: [.font: f, .foregroundColor: NSColor.white.withAlphaComponent(0.92)])
    a.draw(at: CGPoint(x: r.minX + tile*0.06, y: r.maxY - tile*0.17))
    NSGraphicsContext.restoreGraphicsState()
}

let image = ctx.makeImage()!
let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: outPath))
print("wrote \(outPath)")
