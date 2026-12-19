import SwiftUI

enum WispMotion: CaseIterable {
    case feedback, change, navigation

    func animation(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        switch self {
        case .feedback: return .easeOut(duration: 0.13)
        case .change: return .easeInOut(duration: 0.20)
        case .navigation: return .timingCurve(0.22, 0.80, 0.24, 1, duration: 0.26)
        }
    }
}

extension View {
    func wispAnimation<Value: Equatable>(_ motion: WispMotion, value: Value) -> some View {
        modifier(WispAnimation(motion: motion, value: value))
    }

    func wispPressed(_ pressed: Bool) -> some View {
        modifier(WispPressEffect(pressed: pressed))
    }
}

private struct WispAnimation<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let motion: WispMotion
    let value: Value

    func body(content: Content) -> some View {
        content.animation(motion.animation(reduceMotion: reduceMotion), value: value)
    }
}

private struct WispPressEffect: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pressed: Bool

    func body(content: Content) -> some View {
        content.animation(WispMotion.feedback.animation(reduceMotion: reduceMotion)) { label in
            label.opacity(pressed ? 0.72 : 1)
                .scaleEffect(pressed && !reduceMotion ? 0.982 : 1)
        }
    }
}

struct WispPressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? 1 : 0.45)
            .wispAnimation(.feedback, value: enabled)
            .wispPressed(configuration.isPressed)
    }
}

extension ButtonStyle where Self == WispPressStyle {
    static var wispPress: Self { WispPressStyle() }
}
