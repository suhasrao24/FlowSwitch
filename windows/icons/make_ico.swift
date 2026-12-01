// Builds the Windows .ico files from the same drawings as the Mac app.
// Compiled together with ../../mac/Sources/MenuIcon.swift (see build.sh).
// Usage: make_ico <out-dir> <app-icon-renderer>
import AppKit

let outDir = CommandLine.arguments[1]
let appRenderer = CommandLine.arguments[2]   // compiled mac/icon/make_icon.swift

func png(_ size: Int, draw: (CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// ICO container holding PNG-compressed images (supported since Windows Vista).
func writeICO(_ images: [(Int, Data)], to path: String) {
    var d = Data([0, 0, 1, 0, UInt8(images.count), 0])
    var offset = 6 + 16 * images.count
    for (size, data) in images {
        let dim = UInt8(size >= 256 ? 0 : size)
        d += [dim, dim, 0, 0, 1, 0, 32, 0]
        d += withUnsafeBytes(of: UInt32(data.count).littleEndian) { Data($0) }
        d += withUnsafeBytes(of: UInt32(offset).littleEndian) { Data($0) }
        offset += data.count
    }
    for (_, data) in images { d += data }
    try! d.write(to: URL(fileURLWithPath: path))
}

/// Tray glyph: the menu bar drawing recoloured, optionally with an orange warning dot.
func glyph(size: Int, travelling: Bool, color: NSColor, warn: Bool) -> Data {
    png(size) { s in
        let img = MenuIcon.image(travelling: travelling)
        // fit the 20x18 drawing into the square, centred
        let w = s, h = s * 18 / 20
        let rect = NSRect(x: 0, y: (s - h) / 2, width: w, height: h)
        img.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        if warn {
            let r = s * 0.22
            let dot = NSRect(x: s - 2 * r - s * 0.02, y: s * 0.02, width: 2 * r, height: 2 * r)
            NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1).set()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

let traySizes = [16, 20, 24, 32, 40, 48, 64]
for (name, color) in [("dark", NSColor.white), ("light", NSColor.black)] {
    writeICO(traySizes.map { ($0, glyph(size: $0, travelling: true, color: color, warn: false)) }, to: "\(outDir)/on_\(name).ico")
    writeICO(traySizes.map { ($0, glyph(size: $0, travelling: false, color: color.withAlphaComponent(0.55), warn: false)) }, to: "\(outDir)/off_\(name).ico")
    writeICO(traySizes.map { ($0, glyph(size: $0, travelling: false, color: color, warn: true)) }, to: "\(outDir)/warn_\(name).ico")
}

// App icon (Explorer, Start menu, taskbar), rendered by the Mac icon script
var appImages: [(Int, Data)] = []
for s in [16, 24, 32, 48, 64, 128, 256] {
    let tmp = NSTemporaryDirectory() + "flowswitch_app_\(s).png"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: appRenderer)
    p.arguments = [tmp, String(s)]
    p.standardOutput = FileHandle.nullDevice
    try! p.run(); p.waitUntilExit()
    appImages.append((s, try! Data(contentsOf: URL(fileURLWithPath: tmp))))
    try? FileManager.default.removeItem(atPath: tmp)
}
writeICO(appImages, to: "\(outDir)/app.ico")
print("icons written to \(outDir)")
