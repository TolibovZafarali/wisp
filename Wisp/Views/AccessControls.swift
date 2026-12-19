import SwiftUI

struct AccessButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 17, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(enabled ? Color.white : Color(white: 0.45))
            .background(enabled ? Color.black : Color(white: 0.91), in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct SetupOption: ToggleStyle {
    let symbol: String
    let detail: String

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 21, weight: .medium))
                    .frame(width: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    configuration.label.font(.body.weight(.semibold))
                    Text(detail).font(.subheadline).foregroundStyle(WispStyle.secondary)
                        .accessibilityHidden(true)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 23)).foregroundStyle(configuration.isOn ? .black : Color(white: 0.67))
                    .accessibilityHidden(true)
            }
            .padding(16)
            .background(configuration.isOn ? Color(white: 0.975) : .white, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(configuration.isOn ? .black : Color(white: 0.86), lineWidth: configuration.isOn ? 1.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(detail))
    }
}

struct PINPad: View {
    @Binding var digits: String
    let compact: Bool

    private var size: CGFloat { compact ? 52 : 68 }

    var body: some View {
        VStack(spacing: compact ? 12 : 22) {
            HStack(spacing: 22) {
                ForEach(0..<4) { index in
                    Circle().fill(index < digits.count ? .black : Color(white: 0.87))
                        .frame(width: 15, height: 15)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("PIN")
            .accessibilityValue("\(digits.count) of 4 digits entered")
            .privacySensitive()
            Grid(horizontalSpacing: compact ? 30 : 37, verticalSpacing: compact ? 8 : 13) {
                ForEach(0..<3) { row in
                    GridRow {
                        ForEach(1...3, id: \.self) { column in
                            number(3 * row + column)
                        }
                    }
                }
                GridRow {
                    Color.clear.frame(width: size, height: size).accessibilityHidden(true)
                    number(0)
                    Button {
                        if !digits.isEmpty { digits.removeLast() }
                    } label: {
                        Image(systemName: "delete.left").font(.system(size: 23, weight: .medium))
                            .frame(width: size, height: size).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Backspace")
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(digits.isEmpty)
                }
            }
        }
    }

    private func number(_ n: Int) -> some View {
        Button {
            guard digits.count < 4 else { return }
            digits.append(String(n))
        } label: {
            Text(verbatim: String(n))
                .font(.system(size: compact ? 24 : 29, weight: .medium, design: .rounded))
                .frame(width: size, height: size)
                .background(Color(white: 0.955), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: [])
        .disabled(digits.count == 4)
    }
}

struct RecoveryKeyCard: View {
    @Environment(Library.self) private var library
    let key: String
    @State private var copied = false

    private var lines: String {
        let blocks = key.split(separator: "-")
        return stride(from: 0, to: blocks.count, by: 2)
            .map { blocks[$0..<min($0 + 2, blocks.count)].joined(separator: "-") }.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: lines)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .lineSpacing(7).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 24).privacySensitive()
                .accessibilityIdentifier("setupRecoveryKey")
            Divider().padding(.horizontal, 20)
            Button {
                copied = PrivateClipboard.copy(key)
                if !copied { library.notice = "Couldn’t copy the key. Try again or write it down." }
            } label: {
                Label(copied ? "Copied for 2 minutes" : "Copy recovery key",
                      systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                copied = false
            }
        }
        .background(Color(white: 0.965), in: RoundedRectangle(cornerRadius: 20))
    }
}
