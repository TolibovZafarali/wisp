import SwiftUI

struct WispButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @ScaledMetric(relativeTo: .body) private var largeTitleSize: CGFloat = 17

    private var foreground: Color {
        guard enabled else { return Color(white: 0.43) }
        return primary ? WispStyle.paper : WispStyle.ink
    }

    private var background: Color {
        guard enabled else { return Color(white: 0.91) }
        return primary ? WispStyle.ink : WispStyle.surface
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(size == .large ? .system(size: largeTitleSize, weight: .semibold) : .body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: size == .large ? 54 : 44)
            .background(background, in: Capsule())
            .contentShape(Capsule())
            .wispAnimation(.change, value: enabled)
            .wispPressed(configuration.isPressed)
    }
}
