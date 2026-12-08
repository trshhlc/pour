import SwiftUI

enum PourStyle {
    static let interactionAnimation = Animation.easeInOut(duration: 0.16)
    static let contentAnimation = Animation.easeInOut(duration: 0.2)
    static let font = Font.system(size: 13)
    static let detail = Font.system(size: 12)
    static let primary = Color(red: 0.93, green: 0.93, blue: 0.95)
    static let secondary = Color(red: 0.58, green: 0.58, blue: 0.62)
}

enum PourColor: UInt32 {
    case green = 0x30D158
    case red = 0xFF4245
    case yellow = 0xFFCC52
    case orange = 0xFF9230
    case cyan = 0x00D2E0

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(rawValue >> 16) / 255,
                green: CGFloat((rawValue >> 8) & 255) / 255,
                blue: CGFloat(rawValue & 255) / 255, alpha: 1)
    }

    var color: Color { Color(nsColor: nsColor) }
}
