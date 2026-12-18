import SwiftUI

extension View {
    func wispField() -> some View {
        textFieldStyle(.plain).autocorrectionDisabled().writingToolsBehavior(.disabled).padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minHeight: WispStyle.minimumTap).wispOutline()
    }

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

struct CheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack {
                configuration.label.multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square").font(.title3)
            }
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

struct SectionHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.title3.bold()).padding(.top, 14).accessibilityAddTraits(.isHeader)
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
                Image(systemName: icon).frame(width: 22)
                Text(title).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.medium))
            }
            .frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct FormPanel<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                MediaIcon("Close", "xmark") { dismiss() }
            }.padding(.horizontal, 22).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 13) { content() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(22)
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
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 22)
    }
}
