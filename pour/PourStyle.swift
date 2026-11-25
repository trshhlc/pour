import SwiftUI

enum PourStyle {
    static let interactionAnimation = Animation.easeInOut(duration: 0.16)
    static let contentAnimation = Animation.easeInOut(duration: 0.2)
    static let font = Font.system(size: 13)
    static let accent = Color(red: 1, green: 0.36, blue: 0.75)
    static let deploy = Color(red: 0.24, green: 0.94, blue: 0.48)
    static let task = Color(red: 0.35, green: 0.78, blue: 0.98)
    static let pending = Color(red: 1, green: 0.8, blue: 0.32)
    static let primary = Color(red: 0.93, green: 0.93, blue: 0.95)
    static let secondary = Color(red: 0.58, green: 0.58, blue: 0.62)
}
