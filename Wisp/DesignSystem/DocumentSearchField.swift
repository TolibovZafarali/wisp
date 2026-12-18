import SwiftUI

struct DocumentSearchField: View {
    @Binding var query: String
    @FocusState.Binding var focused: Bool

    var body: some View {
        HStack(spacing: WispStyle.Space.fieldGap) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: WispStyle.Icon.search, weight: .medium))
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
        }
        .padding(.horizontal, WispStyle.Space.fieldInset)
        .padding(.vertical, WispStyle.Space.fieldGap)
        .frame(minHeight: WispStyle.fieldHeight)
        .wispOutline()
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}
