import Foundation

enum ReaderTapLayout: String, Codable, CaseIterable {
    case standard = "Default"
    case lShape = "L shaped"
    case kindle = "Kindle-ish"
    case edge = "Edge"
    case sides = "Right and Left"
    case disabled = "Disabled"

    enum Inversion: String, Codable, CaseIterable { case none, horizontal, vertical, both }
    enum Action { case previous, next, menu }

    func action(x: Double, y: Double, rtl: Bool, inversion: Inversion) -> Action {
        let a = inversion == .horizontal || inversion == .both ? 1 - x : x
        let b = inversion == .vertical || inversion == .both ? 1 - y : y
        switch self {
        case .disabled:
            return .menu
        case .lShape:
            if b < 0.33 || (a < 0.33 && b < 0.66) { return .previous }
            if b >= 0.66 || a >= 0.66 { return .next }
            return .menu
        case .kindle:
            if b < 0.33 { return .menu }
            return a < 0.33 ? .previous : .next
        case .edge:
            if a < 0.33 || a >= 0.66 { return .next }
            return b >= 0.66 ? .previous : .menu
        case .standard, .sides:
            if a < 0.33 { return rtl ? .next : .previous }
            if a >= 0.66 { return rtl ? .previous : .next }
            return .menu
        }
    }
}
