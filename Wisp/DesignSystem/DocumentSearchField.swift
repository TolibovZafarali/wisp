import SwiftUI

struct DocumentSearchField: View {
    @Binding var query: String
    @FocusState.Binding var focused: Bool

    var body: some View {
        HStack(spacing: WispStyle.Space.fieldGap) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: WispStyle.Icon.search, weight: .medium))
                .foregroundStyle(focused ? WispStyle.ink : WispStyle.secondary)
                .wispAnimation(.feedback, value: focused)
                .accessibilityHidden(true)

            TextField(
                "Search documents",
                text: $query,
                prompt: Text("Search documents").foregroundStyle(WispStyle.secondary)
            )
            .font(WispStyle.Typography.search)
            .textFieldStyle(.plain)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .writingToolsBehavior(.disabled)
            .focused($focused)
            .onSubmit { focused = false }
            .accessibilityIdentifier("documentSearch")

            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 17))
                        .foregroundStyle(WispStyle.secondary)
                        .frame(width: WispStyle.minimumTap, height: WispStyle.minimumTap)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.wispPress)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, WispStyle.Space.fieldInset + 2)
        .padding(.trailing, query.isEmpty ? WispStyle.Space.fieldInset : 4)
        .padding(.vertical, 4)
        .frame(minHeight: WispStyle.fieldHeight)
        .background(WispStyle.surface, in: Capsule())
        .overlay {
            Capsule().strokeBorder(WispStyle.ink, lineWidth: WispStyle.outline)
                .opacity(focused ? 1 : 0)
                .wispAnimation(.feedback, value: focused)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}
