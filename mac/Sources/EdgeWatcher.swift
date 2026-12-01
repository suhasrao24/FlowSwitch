import AppKit

/// Watches for the cursor being pushed against one outer screen edge.
/// Event-driven: macOS only calls us when the mouse moves, so idle cost is zero.
/// Uses a read-only global monitor: it can observe movement but cannot block or alter it.
final class EdgeWatcher {
    var edge: Edge = .bottom
    var resistance: Resistance = .light
    var isActive: () -> Bool = { false }
    var onTrigger: () -> Void = {}
    var onAnyMove: () -> Void = {}

    private var monitor: Any?
    private var pushed: CGFloat = 0
    private var lastPush = Date.distantPast
    private var quietUntil = Date.distantPast

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] e in
            self?.handle(e)
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        pushed = 0
    }

    /// Ignore edge pushes for a moment (after switching, or right after the mouse comes back).
    func pause(for seconds: TimeInterval) {
        quietUntil = Date().addingTimeInterval(seconds)
        pushed = 0
    }

    private func handle(_ e: NSEvent) {
        onAnyMove()
        let now = Date()
        guard isActive(), now >= quietUntil else { pushed = 0; return }

        let push = pushAmount(e)
        guard push > 0, atOuterEdge(NSEvent.mouseLocation) else { pushed = 0; return }

        if now.timeIntervalSince(lastPush) > 0.3 { pushed = 0 }   // pushes must be continuous
        lastPush = now
        pushed += push
        if pushed >= resistance.distance {
            pushed = 0
            onTrigger()
        }
    }

    /// Movement toward the configured edge (AppKit: deltaY > 0 means moving down).
    private func pushAmount(_ e: NSEvent) -> CGFloat {
        switch edge {
        case .bottom: return e.deltaY
        case .top: return -e.deltaY
        case .left: return -e.deltaX
        case .right: return e.deltaX
        }
    }

    /// True when the cursor sits on the chosen edge of its screen and no other display
    /// continues past that edge (so edges shared between two Mac displays never trigger).
    private func atOuterEdge(_ p: NSPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) }) else {
            return false
        }
        let f = screen.frame
        let tol: CGFloat = 1.5
        let beyond: NSPoint
        switch edge {
        case .bottom:
            guard p.y <= f.minY + tol else { return false }
            beyond = NSPoint(x: p.x, y: f.minY - 3)
        case .top:
            guard p.y >= f.maxY - tol else { return false }
            beyond = NSPoint(x: p.x, y: f.maxY + 3)
        case .left:
            guard p.x <= f.minX + tol else { return false }
            beyond = NSPoint(x: f.minX - 3, y: p.y)
        case .right:
            guard p.x >= f.maxX - tol else { return false }
            beyond = NSPoint(x: f.maxX + 3, y: p.y)
        }
        return !NSScreen.screens.contains { $0.frame.contains(beyond) }
    }
}
