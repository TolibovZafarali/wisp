import SwiftUI
import UniformTypeIdentifiers

struct AccessView: View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    enum Step { case welcome, key, verify, restore, recover, cloud }
    @State private var step = Step.welcome
    @State private var recovery = ""
    @State private var input = ""
    @State private var file: URL?
    @State private var picker = false
    @State private var settings = Preferences()
    @State private var enableCloud = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Wisp").font(.system(size: 42, weight: .bold))
                if step == .welcome {
                    if library.phase == .setup {
                        QuietMessage(title: "Your private document vault", message: "Keep documents encrypted on this device. Use Face ID, Touch ID or your device passcode to open Wisp.")
                        Toggle("Use biometrics when available", isOn: $settings.biometrics)
                        Toggle("Organize with the on-device model", isOn: $settings.localModel)
                        if library.cloudAvailable { Toggle("Sync with private iCloud", isOn: $enableCloud) }
                        primary("Create vault") { recovery = DocumentVault.newRecoveryKey(); step = .key }
                        ActionRow("Restore encrypted backup", "arrow.clockwise") { step = .restore }
                        if library.cloudAvailable {
                            ActionRow("Join existing iCloud vault", "icloud") { step = .cloud }
                        }
                    } else {
                        QuietMessage(title: "Vault locked", message: "Authenticate on this device to view your documents.")
                        primary("Unlock Wisp") { Task { await library.access(.unlock) } }
                        ActionRow("Use recovery key", "key") { step = .recover }
                    }
                } else {
                    if step == .key {
                        QuietMessage(title: "Keep this key safe", message: "Record it offline, separate from your backups. You’ll need it to restore your library. Wisp cannot retrieve it for you.")
                        Text(recovery).font(.system(.title3, design: .monospaced).bold())
                            .fixedSize(horizontal: false, vertical: true).padding(16).wispOutline().privacySensitive()
                        primary("I’ve saved my key") { input = ""; step = .verify }
                    } else {
                        SectionHeading(step == .verify ? "Confirm your recovery key" : "Recover your vault")
                        if step == .restore {
                            ActionRow(file == nil ? "Select a Wisp backup" : "Backup selected", "archivebox") { picker = true }
                        }
                        SecureField("Recovery key", text: $input).privacySensitive().autocorrectionDisabled().wispField()
                        Text("Enter all 64 characters. Spaces and hyphens are optional.").font(.footnote).foregroundStyle(WispStyle.secondary)
                        primary(step == .verify ? "Secure my vault" : "Recover") {
                            let code = input
                            let mode: Library.Access
                            switch step {
                            case .verify:
                                let plain = VaultSecrets.normalizedRecoveryKey(code)
                                guard plain == VaultSecrets.normalizedRecoveryKey(recovery) else { library.report(LibraryError.key); return }
                                mode = .create(recovery, settings)
                            case .restore:
                                guard let file else { return }
                                mode = .restore(file, code)
                            case .cloud: mode = .join(code)
                            default: mode = .recover(code)
                            }
                            Task {
                                await library.access(mode)
                                if enableCloud, step == .verify, library.phase == .open { library.setSync(true) }
                            }
                        }.disabled(input.isEmpty || (step == .restore && file == nil))
                    }
                    Button("Back") {
                        step = step == .verify ? .key : .welcome
                        input = ""
                        if step == .welcome { recovery = ""; file = nil }
                    }.buttonStyle(.plain)
                }
                if library.busy { ProgressView() }
            }
            .toggleStyle(CheckStyle()).disabled(library.busy)
            .padding(26).frame(maxWidth: 474, alignment: .leading)
            .frame(maxWidth: .infinity).padding(.top, 24)
        }
        .onChange(of: scenePhase) { _, next in
            #if os(macOS)
            if next == .inactive && step == .key {
                recovery = ""
                step = .welcome
            }
            #endif
            guard next == .background else { return }
            input = ""
            if step == .key || step == .verify {
                recovery = ""
                step = .welcome
            }
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.data]) { selection in
            switch selection {
            case .success(let url): file = url
            case .failure(let error): file = nil; library.report(error)
            }
        }
    }

    private func primary(_ text: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(text).frame(maxWidth: .infinity) }.buttonStyle(MediaButtonStyle(primary: true))
    }
}
