import SwiftUI

struct PourButtonStyle: ButtonStyle {
    enum Kind {
        case plain
        case icon
        case row
        case filled(Color)
        case outlined(Color)
    }

    let kind: Kind

    init(_ kind: Kind = .plain) {
        self.kind = kind
    }

    func makeBody(configuration: Configuration) -> some View {
        PourButtonBody(configuration: configuration, kind: kind)
    }
}

private struct PourButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PourButtonStyle.Kind
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var hovered: Bool { isHovered && isEnabled }
    private var pressed: Bool { configuration.isPressed && isEnabled }
    private var animation: Animation? { reduceMotion ? nil : PourStyle.interactionAnimation }

    var body: some View {
        configuration.label
            .padding(insets)
            .frame(width: iconSize, height: iconSize)
            .background(background, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7).strokeBorder(border, lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .brightness(hovered && !pressed ? 0.04 : 0)
            .opacity(isEnabled ? 1 : 0.36)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .onHover { isHovered = $0 }
            .animation(animation, value: isHovered)
            .animation(animation, value: configuration.isPressed)
            .animation(animation, value: isEnabled)
            .animation(animation, value: isFocused)
    }

    private var background: Color {
        switch kind {
        case .filled(let color):
            return color.opacity(pressed ? 0.76 : hovered ? 0.9 : 1)
        case .outlined(let color):
            return color.opacity(pressed ? 0.18 : hovered ? 0.11 : 0.045)
        case .plain, .icon, .row:
            return .white.opacity(pressed ? 0.12 : hovered ? 0.065 : 0)
        }
    }

    private var border: Color {
        if isFocused && isEnabled { return .white.opacity(0.45) }
        if case .outlined(let color) = kind {
            return color.opacity(hovered ? 0.55 : 0.28)
        }
        return .clear
    }

    private var iconSize: CGFloat? {
        if case .icon = kind { return 26 }
        return nil
    }

    private var insets: EdgeInsets {
        switch kind {
        case .icon:
            return EdgeInsets()
        case .row:
            return EdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
        case .filled, .outlined:
            return EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
        case .plain:
            return EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4)
        }
    }
}

struct PourFieldStyle: ViewModifier {
    var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(.white.opacity(isHovered && isEnabled ? 0.065 : 0.035), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        isFocused ? PourStyle.accent.opacity(0.65) : .white.opacity(isHovered ? 0.24 : 0.12),
                        lineWidth: 1
                    )
            }
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : PourStyle.interactionAnimation, value: isHovered)
            .animation(reduceMotion ? nil : PourStyle.interactionAnimation, value: isFocused)
            .animation(reduceMotion ? nil : PourStyle.interactionAnimation, value: isEnabled)
    }
}
