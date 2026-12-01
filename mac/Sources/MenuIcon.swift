import AppKit

/// Menu bar glyph matching the app icon.
/// On (`travelling: true`): the mouse with a dotted trail to a cursor (its route to the other computer).
/// Off: just the mouse, drawn large and centred so it is easy to see.
enum MenuIcon {
    static let size: CGFloat = 18

    static func image(travelling: Bool) -> NSImage {
        // Drawn on a 24-unit grid, y pointing down, then scaled to the menu bar size.
        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let t = NSAffineTransform()
            t.scale(by: size / 24)
            t.concat()
            NSColor.black.set()
            if travelling {
                mouse(NSRect(x: 2, y: 6, width: 10, height: 16), wheel: NSRect(x: 6, y: 9, width: 2, height: 3.6))
                // Dotted trail rising from the mouse...
                for (x, y) in [(12.1, 4.2), (15.7, 2.4)] as [(CGFloat, CGFloat)] {
                    NSBezierPath(ovalIn: NSRect(x: x - 1.4, y: y - 1.4, width: 2.8, height: 2.8)).fill()
                }
                // ...to a cursor pointer (tip at top-left, like the app icon)
                let pts: [(CGFloat, CGFloat)] = [(17.8, 1.2), (17.8, 10.6), (19.8, 8.7), (21.2, 11.8),
                                                 (22.8, 11.1), (21.4, 8.1), (23.9, 8.0)]
                let c = NSBezierPath()
                c.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
                for p in pts.dropFirst() { c.line(to: NSPoint(x: p.0, y: p.1)) }
                c.close()
                c.fill()
            } else {
                mouse(NSRect(x: 6.5, y: 2, width: 11, height: 20), wheel: NSRect(x: 11, y: 5.6, width: 2, height: 4.2))
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = travelling ? "FlowSwitch on" : "FlowSwitch off"
        return img
    }

    private static func mouse(_ body: NSRect, wheel: NSRect) {
        let p = NSBezierPath(roundedRect: body, xRadius: body.width / 2, yRadius: body.width / 2)
        p.lineWidth = 2
        p.stroke()
        NSBezierPath(roundedRect: wheel, xRadius: wheel.width / 2, yRadius: wheel.width / 2).fill()
    }
}
