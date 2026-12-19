import SwiftUI
import UniformTypeIdentifiers

struct AccessView: View {
    let requiresPIN: Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Flow {
        case create, restore, recover, cloud

        var finish: String {
            switch self {
            case .create: "Create vault"
            case .recover: "Reset PIN"
            case .restore: "Restore vault"
            case .cloud: "Join vault"
            }
        }
    }

    private enum Page: Hashable {
        case welcome, options, key(Flow), pin(Flow), confirm(Flow)

        var progress: (step: Int, total: Int)? {
            switch self {
            case .welcome: nil
            case .options: (1, 4)
            case .key(let flow): flow == .create ? (2, 4) : (1, 3)
            case .pin(let flow): flow == .create ? (3, 4) : (2, 3)
            case .confirm(let flow): flow == .create ? (4, 4) : (3, 3)
            }
        }
    }

    @State private var page = Page.welcome
    @State private var recovery = ""
    @State private var input = ""
    @State private var file: URL?
    @State private var picker = false
    @State private var settings = Preferences(biometrics: false, localModel: false)
    @State private var enableCloud = false
    @State private var digits = ""
    @State private var firstPIN = ""
    @State private var mismatch = false

    private var locked: Bool { library.phase == .locked }
    private var canCreate: Bool { settings.biometrics && settings.localModel }

    var body: some View {
        HStack(spacing: 0) {
            #if os(macOS)
            GeometryReader { proxy in
                VaultArtwork().frame(width: min(proxy.size.width * 0.88, 510))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LinearGradient(colors: [Color(red: 0.97, green: 0.97, blue: 1),
                                                         Color(red: 0.91, green: 0.9, blue: 0.99)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 25))
            }
            .padding(16)
            .frame(maxWidth: 600)
            #endif
            GeometryReader { geometry in
                let compact = geometry.size.height < 700
                ScrollView {
                    VStack(spacing: 0) {
                        if let progress = page.progress { navigation(progress) }
                        Spacer(minLength: compact ? 10 : 24)
                        content(compact: compact)
                        #if os(iOS)
                        Spacer(minLength: compact ? 22 : 34)
                        #else
                        Color.clear.frame(height: compact ? 20 : 36)
                        #endif
                        actions
                        #if os(macOS)
                        Spacer(minLength: 14)
                        #endif
                    }
                    .frame(maxWidth: 390)
                    .padding(.horizontal, 26)
                    .padding(.top, compact ? 6 : 16)
                    .padding(.bottom, compact ? 10 : 24)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
                .id(page)
                .transition(reduceMotion ? .identity : .opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: page)
            }
        }
        .disabled(library.busy)
        .onChange(of: scenePhase) { _, next in
            #if os(macOS)
            guard next != .active else { return }
            #else
            guard next == .background else { return }
            #endif
            clearPIN()
            input = ""
            switch page {
            case .pin(let flow), .confirm(let flow):
                page = flow == .create ? .pin(flow) : .key(flow)
            default: break
            }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.data]) { selection in
            switch selection {
            case .success(let url): file = url
            case .failure(let error): file = nil; library.report(error)
            }
        }
    }

    private func navigation(_ progress: (step: Int, total: Int)) -> some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 6) {
                ForEach(1...progress.total, id: \.self) { index in
                    Capsule().fill(index <= progress.step ? .black : Color(white: 0.88))
                        .frame(width: 28, height: 4)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(progress.step) of \(progress.total)")
            Button(action: back) {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(Color(white: 0.96), in: Circle())
            }
            .buttonStyle(.plain).accessibilityLabel("Back")
            .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private func content(compact: Bool) -> some View {
        VStack(spacing: compact ? 18 : 30) {
            switch page {
            case .welcome where !locked:
                #if os(iOS)
                VaultArtwork().frame(maxWidth: compact ? 206 : 310)
                #endif
                heading("Welcome to Wisp", "Scan, organize, and find your documents in one private vault.", large: true)
            case .welcome:
                if requiresPIN {
                    heading("Enter your PIN", "Use your four-digit Wisp PIN to unlock your vault.")
                    PINPad(digits: $digits, compact: compact)
                } else {
                    symbol("lock.fill")
                    heading("Vault locked", "Authenticate on this device to open Wisp.")
                }
            case .options:
                heading("Set up Wisp", "Select both options to continue. You can change them later in Settings.")
                VStack(spacing: 12) {
                    Toggle("Use biometrics when available", isOn: $settings.biometrics)
                        .toggleStyle(SetupOption(symbol: "faceid", detail: "Use Face ID or Touch ID for device authentication."))
                    Toggle("Organize with the on-device model", isOn: $settings.localModel)
                        .toggleStyle(SetupOption(symbol: "folder", detail: "Help name and file documents on this device."))
                    if library.cloudAvailable {
                        Toggle("Sync with private iCloud", isOn: $enableCloud)
                            .toggleStyle(SetupOption(symbol: "icloud", detail: "Optional. Keep your devices in sync."))
                    }
                }
            case .key(.create):
                symbol("key.fill")
                heading("Save your recovery key", "Write it down or save it in a password manager. You’ll need it if you forget your PIN or restore a backup.")
                RecoveryKeyCard(key: recovery)
                Text("Wisp can’t show this key again after setup.")
                    .font(.footnote).foregroundStyle(WispStyle.secondary).multilineTextAlignment(.center)
            case .key(let flow):
                symbol(flow == .restore ? "archivebox.fill" : "key.fill")
                recoveryFields(flow)
            case .pin, .confirm:
                if case .pin = page {
                    heading("Create a PIN", "Choose four digits to unlock Wisp on this device.")
                } else {
                    heading("Confirm your PIN", mismatch ? "PINs don’t match. Try again." : "Enter the same four digits again.", error: mismatch)
                }
                PINPad(digits: $digits, compact: compact)
                    .onChange(of: digits) { _, value in
                        if !value.isEmpty { mismatch = false }
                    }
            }
        }
    }

    private func heading(_ title: String, _ subtitle: String, large: Bool = false, error: Bool = false) -> some View {
        VStack(spacing: 12) {
            Text(title).font(large ? .largeTitle.bold() : .title.bold()).tracking(-0.8)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.body).foregroundStyle(error ? .red : WispStyle.secondary)
                .lineSpacing(3).frame(maxWidth: 334)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 28, weight: .medium))
            .frame(width: 72, height: 72)
            .background(Color(red: 0.94, green: 0.93, blue: 1), in: Circle())
            .accessibilityHidden(true)
    }

    @ViewBuilder private func recoveryFields(_ flow: Flow) -> some View {
        switch flow {
        case .restore:
            heading("Restore a backup", "Select your encrypted .wisp file and enter its recovery key.")
            secondary(file == nil ? "Select a Wisp backup" : "Backup selected", icon: "archivebox") { picker = true }
        case .cloud:
            heading("Join your iCloud vault", "Enter the recovery key you saved on your first device.")
        default:
            heading("Reset your PIN", "Enter your recovery key, then choose a new PIN for this device.")
        }
        VStack(alignment: .leading, spacing: 9) {
            SecureField("Recovery key", text: $input).privacySensitive().wispField()
            Text("Spaces and hyphens are optional.").font(.footnote).foregroundStyle(WispStyle.secondary)
        }
    }

    private var actions: some View {
        VStack(spacing: 8) {
            switch page {
            case .welcome where !locked:
                primary("Next") { page = .options }
                secondary("Restore encrypted backup", icon: "arrow.counterclockwise") { page = .key(.restore) }
                if library.cloudAvailable {
                    secondary("Join existing iCloud vault", icon: "icloud") { page = .key(.cloud) }
                }
            case .welcome:
                primary("Unlock Wisp", enabled: !requiresPIN || digits.count == 4) {
                    let pin = requiresPIN ? digits : nil
                    clearPIN()
                    Task { await library.access(.unlock, pin: pin) }
                }
                secondary("Use recovery key", icon: "key") {
                    clearPIN()
                    page = .key(.recover)
                }
            case .options:
                primary("Next", enabled: canCreate) {
                    if recovery.isEmpty { recovery = DocumentVault.newRecoveryKey() }
                    page = .key(.create)
                }
            case .key(.create):
                primary("I’ve saved my key") { page = .pin(.create) }
            case .key(let flow):
                primary("Recover", enabled: !input.isEmpty && (flow != .restore || file != nil)) {
                    page = .pin(flow)
                }
            case .pin(let flow):
                primary("Next", enabled: digits.count == 4) {
                    firstPIN = digits
                    digits = ""
                    page = .confirm(flow)
                }
            case .confirm(let flow):
                primary(flow.finish, enabled: digits.count == 4 && (flow != .create || canCreate)) {
                    finish(flow)
                }
            }
        }
    }

    private func primary(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if library.busy { ProgressView().controlSize(.small).tint(.white) }
            else { Text(title) }
        }
        .buttonStyle(AccessButtonStyle())
        .keyboardShortcut(.defaultAction)
        .disabled(!enabled)
    }

    private func secondary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.callout.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func clearPIN() {
        digits = ""
        firstPIN = ""
        mismatch = false
    }

    private func back() {
        clearPIN()
        switch page {
        case .welcome: break
        case .key(.create): page = .options
        case .options, .key:
            input = ""
            recovery = ""
            file = nil
            page = .welcome
        case .pin(let flow): page = .key(flow)
        case .confirm(let flow): page = .pin(flow)
        }
    }

    private func finish(_ flow: Flow) {
        guard digits.count == 4, digits == firstPIN else {
            digits = ""
            mismatch = true
            return
        }
        let mode: Library.Access
        switch flow {
        case .create:
            guard canCreate, !recovery.isEmpty else { return }
            mode = .create(recovery, settings)
        case .restore:
            guard let file else { return }
            mode = .restore(file, input)
        case .cloud: mode = .join(input)
        case .recover: mode = .recover(input)
        }
        let pin = digits
        clearPIN()
        input = ""
        Task { [enableCloud] in
            await library.access(mode, pin: pin)
            if library.phase == .open {
                if flow == .create && enableCloud { library.setSync(true) }
            } else {
                page = flow == .create ? .pin(flow) : .key(flow)
            }
        }
    }
}
