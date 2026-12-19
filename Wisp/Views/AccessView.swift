import SwiftUI
import UniformTypeIdentifiers

struct AccessView: View {
    let requiresPIN: Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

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
    @State private var movingBack = false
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
                    .background(LinearGradient(colors: [Color(white: 0.98), Color(white: 0.91)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 25))
            }
            .padding(16)
            .frame(maxWidth: 600)
            #endif
            GeometryReader { geometry in
                let compact = geometry.size.height < 700
                VStack(spacing: 0) {
                    if let progress = page.progress {
                        navigation(progress)
                            .frame(maxWidth: 390)
                            .padding(.horizontal, 26)
                            .transition(.opacity)
                    }
                    GeometryReader { viewport in
                        step(compact: compact, height: viewport.size.height)
                            .id(page)
                            .transition(pageTransition)
                    }
                }
                .padding(.top, compact ? 6 : 16)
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

    private func step(compact: Bool, height: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 0) {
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
            .padding(.bottom, compact ? 10 : 24)
            .frame(maxWidth: .infinity, minHeight: height)
        }
    }

    private struct StepAppearance: ViewModifier {
        let offset: CGFloat

        func body(content: Content) -> some View {
            content.offset(x: offset).opacity(offset == 0 ? 1 : 0.55)
        }
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        let fromLeading = movingBack != (layoutDirection == .rightToLeft)
        // Retire the old step immediately, including any key or PIN controls.
        let arrival = StepAppearance(offset: fromLeading ? -16 : 16)
        return .asymmetric(insertion: .modifier(active: arrival, identity: StepAppearance(offset: 0)),
                           removal: .identity)
    }

    private func go(to next: Page) {
        movingBack = (next.progress?.step ?? 0) < (page.progress?.step ?? 0)
        withAnimation(WispMotion.navigation.animation(reduceMotion: reduceMotion)) {
            page = next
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
                    .background(WispStyle.surface, in: Circle())
            }
            .buttonStyle(.wispPress).accessibilityLabel("Back")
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
                    WispBadge("lock.fill")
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
                WispBadge("key.fill")
                heading("Save your recovery key", "Write it down or save it in a password manager. You’ll need it if you forget your PIN or restore a backup.")
                RecoveryKeyCard(key: recovery)
                Text("Wisp can’t show this key again after setup.")
                    .font(.footnote).foregroundStyle(WispStyle.secondary).multilineTextAlignment(.center)
            case .key(let flow):
                WispBadge(flow == .restore ? "archivebox.fill" : "key.fill")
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
                .contentTransition(.opacity)
                .wispAnimation(.feedback, value: error)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func recoveryFields(_ flow: Flow) -> some View {
        switch flow {
        case .restore:
            heading("Restore a backup", "Select your encrypted .wisp file and enter its recovery key.")
            secondary(file == nil ? "Select a Wisp backup" : "Backup selected", icon: "archivebox") { picker = true }
                .contentTransition(.opacity)
                .wispAnimation(.change, value: file != nil)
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
                primary("Next") { go(to: .options) }
                secondary("Restore encrypted backup", icon: "arrow.counterclockwise") { go(to: .key(.restore)) }
                if library.cloudAvailable {
                    secondary("Join existing iCloud vault", icon: "icloud") { go(to: .key(.cloud)) }
                }
            case .welcome:
                primary("Unlock Wisp", enabled: !requiresPIN || digits.count == 4) {
                    let pin = requiresPIN ? digits : nil
                    clearPIN()
                    Task { await library.access(.unlock, pin: pin) }
                }
                secondary("Use recovery key", icon: "key") {
                    clearPIN()
                    go(to: .key(.recover))
                }
            case .options:
                primary("Next", enabled: canCreate) {
                    if recovery.isEmpty { recovery = DocumentVault.newRecoveryKey() }
                    go(to: .key(.create))
                }
            case .key(.create):
                primary("I’ve saved my key") { go(to: .pin(.create)) }
            case .key(let flow):
                primary("Recover", enabled: !input.isEmpty && (flow != .restore || file != nil)) {
                    go(to: .pin(flow))
                }
            case .pin(let flow):
                primary("Next", enabled: digits.count == 4) {
                    firstPIN = digits
                    digits = ""
                    go(to: .confirm(flow))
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
            Group {
                if library.busy { ProgressView().controlSize(.small).tint(WispStyle.secondary) }
                else { Text(title) }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
        .keyboardShortcut(.defaultAction)
        .disabled(!enabled)
    }

    private func secondary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.callout.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.wispPress)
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
        case .key(.create): go(to: .options)
        case .options, .key:
            input = ""
            recovery = ""
            file = nil
            go(to: .welcome)
        case .pin(let flow): go(to: .key(flow))
        case .confirm(let flow): go(to: .pin(flow))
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
