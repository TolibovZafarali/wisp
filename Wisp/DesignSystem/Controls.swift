import SwiftUI

extension View {
    func wispPanel() -> some View {
        self.foregroundStyle(.black).tint(.black).background(.white)
            .preferredColorScheme(.light)
            #if os(macOS)
            .frame(minWidth: 490, idealWidth: 550, minHeight: 470, idealHeight: 620)
            #else
            .presentationBackground(.white)
            #endif
    }

    func plainMenu() -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
    }
}

struct SelectionIndicator: View {
    let selected: Bool

    var body: some View {
        ZStack {
            Image(systemName: "circle").foregroundStyle(Color(white: 0.54))
                .opacity(selected ? 0 : 1)
            Image(systemName: "checkmark.circle.fill").foregroundStyle(WispStyle.ink)
                .opacity(selected ? 1 : 0)
        }
        .font(.system(size: 23))
        .wispAnimation(.feedback, value: selected)
        .accessibilityHidden(true)
    }
}

struct CheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack {
                configuration.label.multilineTextAlignment(.leading)
                Spacer()
                SelectionIndicator(selected: configuration.isOn)
            }
            .frame(minHeight: WispStyle.minimumTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(.wispPress)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

struct SectionHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.title3.bold()).tracking(-0.35).padding(.top, 14).accessibilityAddTraits(.isHeader)
    }
}

struct LabeledField: View {
    let name: String
    @Binding var text: String
    init(_ name: String, _ text: Binding<String>) { self.name = name; _text = text }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.subheadline.weight(.medium)).foregroundStyle(WispStyle.secondary)
            TextField(name, text: $text).wispField()
        }
    }
}

struct ActionRow: View {
    let title: String
    let icon: String
    let action: () -> Void
    init(_ title: String, _ icon: String, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3.weight(.medium)).frame(width: 24)
                    .accessibilityHidden(true)
                Text(title).font(.body.weight(.semibold)).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(WispStyle.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(minHeight: 54).wispSurface()
        }.buttonStyle(.wispPress)
    }
}

struct PanelHeader: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.title.bold()).tracking(-0.7)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            MediaIcon("Close", "xmark", action: close)
        }
        .padding(.horizontal, WispStyle.Space.page)
        .padding(.vertical, 12)
    }
}

struct FormPanel<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: title) { dismiss() }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, WispStyle.Space.page)
                    .padding(.top, 4).padding(.bottom, 24)
            }.scrollDismissesKeyboard(.interactively)
        }.toggleStyle(CheckStyle()).wispPanel()
    }
}

struct QuietMessage: View {
    let title: String
    let message: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(message).foregroundStyle(WispStyle.secondary).fixedSize(horizontal: false, vertical: true)
        }.wispCard()
    }
}
