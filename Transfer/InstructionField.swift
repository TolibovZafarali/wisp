import SwiftUI

struct InstructionField: View {
    @Binding var text: String
    let identifier: String

    static let limit = InstructionLimits.characters
    static func isValid(_ text: String) -> Bool { InstructionLimits.accepts(text) }

    private let label = "Instructions for AI (optional)"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(WispStyle.secondary)
                .accessibilityHidden(true)
            TextField(label, text: $text, prompt: Text("Tell Wisp how to organize this document…"), axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .writingToolsBehavior(.disabled)
                .privacySensitive()
                .accessibilityIdentifier(identifier)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(minHeight: 48)
                .background(WispStyle.surface, in: WispStyle.rectangle)
            if !Self.isValid(text) {
                Text(text.utf8.count > InstructionLimits.bytes
                     ? "Shorten the instructions to fit within 8 KB."
                     : "Use up to \(Self.limit) characters.")
                    .font(.footnote.weight(.medium)).foregroundStyle(.red)
            }
        }
        .foregroundStyle(.black)
        .tint(.black)
    }
}
