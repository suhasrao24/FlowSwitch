// Renders the FlowSwitch app icon: a mouse whose dotted trail travels up to a cursor.
// Usage: swift make_icon.swift <out.png> [size]
import AppKit

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "icon_1024.png"
let S = CGFloat(args.count > 2 ? Double(args[2])! : 1024)

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: S / 1024, y: S / 1024)   // draw in a 1024 grid, y up

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r / 255, g / 255, b / 255, a])!
}

// Background tile (Apple icon grid: 824pt tile, ~185pt corner radius)
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0, 0, 0, 0.30))
ctx.addPath(tilePath); ctx.setFillColor(rgb(40, 60, 160)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let bg = CGGradient(colorsSpace: cs, colors: [rgb(28, 196, 220), rgb(56, 92, 236), rgb(98, 52, 210)] as CFArray,
                    locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 180, y: 924), end: CGPoint(x: 860, y: 100), options: [])
// soft highlight at the top
let hi = CGGradient(colorsSpace: cs, colors: [rgb(255, 255, 255, 0.18), rgb(255, 255, 255, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(hi, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
ctx.restoreGState()

// Travel trail: dotted curve from the mouse up to the cursor
let start = CGPoint(x: 400, y: 600)
let end = CGPoint(x: 640, y: 770)
let trail = CGMutablePath()
trail.move(to: start)
trail.addCurve(to: end, control1: CGPoint(x: 395, y: 740), control2: CGPoint(x: 520, y: 790))
ctx.saveGState()
ctx.addPath(trail)
ctx.setLineWidth(30)
ctx.setLineCap(.round)
ctx.setLineDash(phase: 0, lengths: [0.1, 58])
ctx.setStrokeColor(rgb(255, 255, 255, 0.85))
ctx.strokePath()
ctx.restoreGState()

// Mouse body (pill) with button split and scroll wheel
let body = CGRect(x: 275, y: 205, width: 250, height: 370)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 125, cornerHeight: 125, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(10, 20, 80, 0.35))
ctx.addPath(bodyPath); ctx.setFillColor(rgb(255, 255, 255)); ctx.fillPath()
ctx.restoreGState()
ctx.setStrokeColor(rgb(70, 100, 220, 0.55)); ctx.setLineWidth(12); ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: 400, y: 575)); ctx.addLine(to: CGPoint(x: 400, y: 525)); ctx.strokePath()
ctx.move(to: CGPoint(x: 400, y: 450)); ctx.addLine(to: CGPoint(x: 400, y: 410)); ctx.strokePath()
let wheel = CGRect(x: 383, y: 455, width: 34, height: 66)
ctx.addPath(CGPath(roundedRect: wheel, cornerWidth: 17, cornerHeight: 17, transform: nil))
ctx.setFillColor(rgb(56, 92, 236)); ctx.fillPath()

// Cursor arrow, tip at the end of the trail (classic pointer, defined y-down from the tip)
let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, 200), (48, 154), (86, 240), (122, 224), (85, 140), (148, 140)]
let tip = CGPoint(x: end.x + 20, y: end.y + 40)
let cursor = CGMutablePath()
for (i, p) in pts.enumerated() {
    let q = CGPoint(x: tip.x + p.0, y: tip.y - p.1)
    if i == 0 { cursor.move(to: q) } else { cursor.addLine(to: q) }
}
cursor.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(10, 20, 80, 0.35))
ctx.addPath(cursor); ctx.setFillColor(rgb(255, 255, 255)); ctx.fillPath()
ctx.restoreGState()
ctx.addPath(cursor); ctx.setLineJoin(.round); ctx.setLineWidth(14)
ctx.setStrokeColor(rgb(30, 40, 110)); ctx.strokePath()

let img = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
