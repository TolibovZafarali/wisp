import SwiftUI

enum WispStyle {
    static let paper = Color.white
    static let ink = Color.black
    static let surface = Color(white: 0.96)
    static let secondary = Color(white: 0.31)
    static let separator = Color(white: 0.88)

    static let radius: CGFloat = 18
    static let outline: CGFloat = 1.25

    static var rectangle: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

extension View {
    func wispSurface() -> some View {
        background(WispStyle.surface, in: WispStyle.rectangle)
            .contentShape(WispStyle.rectangle)
    }

    func wispField() -> some View {
        modifier(WispFieldStyle())
    }
}

private struct WispFieldStyle: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).autocorrectionDisabled().writingToolsBehavior(.disabled)
            .focused($focused)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(minHeight: 48)
            .background(WispStyle.surface, in: WispStyle.rectangle)
            .overlay {
                WispStyle.rectangle.strokeBorder(WispStyle.ink, lineWidth: WispStyle.outline)
                    .opacity(focused ? 1 : 0)
                    .wispAnimation(.feedback, value: focused)
                    .allowsHitTesting(false)
            }
            .contentShape(WispStyle.rectangle)
            .onTapGesture { focused = true }
    }
}

struct WispMark: View {
    var body: some View {
        Image("InkStar").resizable().scaledToFit()
            .foregroundStyle(WispStyle.ink)
            .accessibilityHidden(true)
    }
}

struct WispWordmark: View {
    let size: CGFloat

    var body: some View {
        HStack(spacing: 9) {
            WispMark().frame(width: size, height: size)
            Text("Wisp").font(.system(size: size, weight: .bold)).tracking(-0.9)
                .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
        }
    }
}
