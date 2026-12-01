import AppKit

/// Menu bar glyph matching the app icon: a mouse with a dotted trail travelling up.
/// `travelling: false` draws the mouse without its trail (switching off).
enum MenuIcon {
    static func image(travelling: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            NSColor.black.set()
            // Mouse body
            let body = NSBezierPath(roundedRect: NSRect(x: 1.75, y: 1.5, width: 7.5, height: 11), xRadius: 3.75, yRadius: 3.75)
            body.lineWidth = 1.5
            body.stroke()
            // Scroll wheel
            NSBezierPath(roundedRect: NSRect(x: 4.75, y: 7.8, width: 1.5, height: 2.8), xRadius: 0.75, yRadius: 0.75).fill()
            if travelling {
                // Dotted trail rising from the mouse...
                for (x, y) in [(6.8, 15.4), (10.2, 16.6)] as [(CGFloat, CGFloat)] {
                    NSBezierPath(ovalIn: NSRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2)).fill()
                }
                // ...to a small cursor pointer (tip at top-left, like the app icon)
                let c = NSBezierPath()
                let pts: [(CGFloat, CGFloat)] = [(13.4, 17.4), (13.4, 8.6), (15.3, 10.5), (16.7, 7.4),
                                                 (18.2, 8.1), (16.8, 11.1), (19.4, 11.1)]
                c.move(to: NSPoint(x: pts[0].0, y: pts[0].1))
                for p in pts.dropFirst() { c.line(to: NSPoint(x: p.0, y: p.1)) }
                c.close()
                c.fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = travelling ? "FlowSwitch on" : "FlowSwitch off"
        return img
    }
}
