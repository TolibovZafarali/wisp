import SwiftUI

struct InstructionDisclosure<Title: View>: View {
    let expanded: Bool
    let instructions: String
    let toggle: () -> Void
    @ViewBuilder var title: () -> Title
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(WispMotion.change.animation(reduceMotion: reduceMotion)) { toggle() }
        } label: {
            HStack(spacing: 8) {
                title()
                Spacer()
                if !InstructionField.isValid(instructions) {
                    Text("Too long").font(.caption.bold()).foregroundStyle(.red)
                } else if !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Custom").font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(WispStyle.paper, in: Capsule())
                }
                Image(systemName: "chevron.down").font(.caption.bold())
                    .foregroundStyle(WispStyle.secondary).accessibilityHidden(true)
                    .rotationEffect(.degrees(expanded ? -180 : 0))
            }
            .padding(.vertical, 10).padding(.leading, 10).padding(.trailing, 16)
            .frame(minHeight: 48).wispSurface()
        }
        .buttonStyle(.wispPress)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}
