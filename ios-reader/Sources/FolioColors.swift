import SwiftUI
import UIKit

enum FolioColors {
    static let surface = adaptive(light: 0xF8F6F1, dark: 0x171D1C)
    static let raised = adaptive(light: 0xEDEAE2, dark: 0x29322F)
    static let accent = adaptive(light: 0x2C6155, dark: 0xA0D1B8)
    static let accentFill = adaptive(light: 0xD8E6DB, dark: 0x25483D)
    static let accentInk = adaptive(light: 0x173D30, dark: 0xD1EBDE)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x0C382C)
    static let selected = adaptive(light: 0xE4E8DE, dark: 0x304338)
    static let ink = adaptive(light: 0x222D29, dark: 0xE0EAE5)
    static let muted = adaptive(light: 0x65716B, dark: 0xB8C3BD)
    static let border = adaptive(light: 0xDCDDD3, dark: 0x3D4844)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}
