import Foundation

enum Edge: String, CaseIterable {
    case bottom, top, left, right
    var title: String { rawValue.capitalized }
}

enum Resistance: String, CaseIterable {
    case off, light, firm
    var title: String {
        switch self {
        case .off: return "Off (switch on touch)"
        case .light: return "Light"
        case .firm: return "Firm"
        }
    }
    /// How far (in points) you must keep pushing against the edge before it switches.
    var distance: CGFloat {
        switch self {
        case .off: return 0
        case .light: return 40
        case .firm: return 120
        }
    }
}

/// Persisted preferences (UserDefaults). Nothing else is stored anywhere.
final class Settings {
    private let d = UserDefaults.standard

    /// Deliberately not persisted: every launch (including at login) starts with switching off.
    var enabled = false
    /// Easy-Switch channel to send the mouse to (1-based, as printed on the mouse).
    var targetHost: Int {
        get { let v = d.integer(forKey: "targetHost"); return v == 0 ? 1 : v }
        set { d.set(newValue, forKey: "targetHost") }
    }
    var edge: Edge {
        get { Edge(rawValue: d.string(forKey: "edge") ?? "") ?? .bottom }
        set { d.set(newValue.rawValue, forKey: "edge") }
    }
    var resistance: Resistance {
        get { Resistance(rawValue: d.string(forKey: "resistance") ?? "") ?? .light }
        set { d.set(newValue.rawValue, forKey: "resistance") }
    }
}
