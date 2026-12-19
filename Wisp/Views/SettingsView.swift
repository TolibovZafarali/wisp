import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct SettingsView: View {
    @Environment(Library.self) private var library
    @State private var section: SettingsSection?

    var body: some View {
        FormPanel(title: "Settings") {
            VStack(spacing: 10) {
                ForEach(SettingsSection.allCases) { item in
                    ActionRow(item.rawValue, item.icon) { section = item }
                }
            }
            Button { library.lock() } label: {
                Label("Lock Wisp", systemImage: "lock.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
            .padding(.top, 8)
            if let notice = library.notice { settingsNote(notice) }
        }
        .sheet(item: $section) { item in
            SettingsDetail(section: item)
        }
    }
}

private enum SettingsSection: String, Identifiable, CaseIterable {
    case security = "Security & privacy"
    case storage = "Storage & iCloud"
    case recovery = "Backup & recovery"
    case organization = "Organization"
    case scanning = "Scanning"
    case reminders = "Reminders"
    case general = "General & export"

    var id: Self { self }
    var icon: String {
        switch self {
        case .security: "lock.shield"
        case .storage: "internaldrive"
        case .recovery: "key"
        case .organization: "folder"
        case .scanning: "doc.viewfinder"
        case .reminders: "bell"
        case .general: "square.and.arrow.up"
        }
    }
}

private struct SettingsDetail: View {
    let section: SettingsSection
    @Environment(Library.self) private var library
    @State private var operation: Task<Void, Never>?
    @State private var notice: String?
    @State private var key = ""
    @State private var name = ""
    @State private var bytes: Int64?
    @State private var picking = false
    @State private var fileAction = FileAction.backup
    @State private var confirmExport = false
    @State private var confirmRestoredSync = false
    @State private var reminderAuthorization: UNAuthorizationStatus?
    @State private var allVersions = false
    @State private var includeDeleted = false
    @State private var supportedLanguages: [String]?
    @State private var modelAvailable: Bool?

    private enum FileAction { case backup, verify, export }

    var body: some View {
        FormPanel(title: section.rawValue) {
            Group {
                switch section {
                case .security: security
                case .storage: storage
                case .recovery: recovery
                case .organization: organization
                case .scanning: scanning
                case .reminders: reminders
                case .general: general
                }
            }
        }
        .disabled(operation != nil)
        .interactiveDismissDisabled(operation != nil)
        .safeAreaInset(edge: .bottom) {
            if let text = notice ?? library.notice {
                HStack(spacing: 12) {
                    if operation != nil { ProgressView().controlSize(.small) }
                    settingsNote(text).contentTransition(.opacity)
                    Spacer(minLength: 0)
                    if operation == nil {
                        MediaIcon("Dismiss message", "xmark") {
                            if notice != nil { notice = nil } else { library.notice = nil }
                        }
                    }
                }
                .wispCard()
                .wispAnimation(.feedback, value: operation != nil)
                .padding(.horizontal, WispStyle.Space.page).padding(.vertical, 8)
                .background(WispStyle.paper)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: fileAction == .verify ? [.data] : [.folder]) { result in
            switch result {
            case .success(let url): use(url, for: fileAction)
            case .failure: notice = "Couldn’t open this location. Check file access and try again."
            }
        }
        .confirmationDialog("Create an unencrypted ZIP?", isPresented: $confirmExport, titleVisibility: .visible) {
            Button("Choose folder") { pick(.export) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Anyone with access to the destination can read the exported documents.")
        }
        .confirmationDialog("Sync the restored library?", isPresented: $confirmRestoredSync, titleVisibility: .visible) {
            Button("Enable sync") { library.setSync(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Check the signed-in iCloud account first. Cloud deletions can apply immediately, even during the recovery period. Keep the backup and export any versions you need before syncing.")
        }
        .task {
            switch section {
            case .storage:
                bytes = await library.vault.storageBytes()
            case .scanning:
                supportedLanguages = await Task.detached { DocumentProcessor.supportedLanguages }.value
            case .organization:
                modelAvailable = await Task.detached { Organizer.isModelAvailable }.value
            case .reminders:
                if !library.fixture {
                    reminderAuthorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                }
            default: break
            }
        }
        .onDisappear {
            operation?.cancel()
            key = ""
            name = ""
        }
    }

    @ViewBuilder private var security: some View {
        Toggle("Use biometrics when available", isOn: preference(\.biometrics))
            .toggleStyle(SetupOption(symbol: "faceid", detail: "Your device passcode or password is available if biometric authentication fails."))
        HStack {
            Text("Lock after inactivity").fontWeight(.medium)
            Spacer()
            Menu {
                ForEach([1, 2, 5, 10, 15, 30], id: \.self) { minutes in
                    Button(interval(minutes)) { change { $0.lockMinutes = minutes } }
                }
            } label: {
                MenuValue(interval(library.preferences.lockMinutes))
                    .contentTransition(.opacity)
                    .wispAnimation(.feedback, value: library.preferences.lockMinutes)
            }
            .plainMenu()
            .accessibilityLabel("Lock after inactivity")
            .accessibilityValue(interval(library.preferences.lockMinutes))
        }
        Toggle("Hide document thumbnails", isOn: preference(\.hideThumbnails))
        settingsNote("Wisp hides your documents when you leave the app. Check your recovery key in Backup & recovery.")
    }

    private func interval(_ value: Int) -> String {
        value == 1 ? "1 minute" : "\(value) minutes"
    }

    @ViewBuilder private var storage: some View {
        HStack(spacing: 12) {
            Label("Local vault", systemImage: "internaldrive")
                .font(.body.weight(.semibold))
            Spacer()
            if let bytes {
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .font(.title2.bold()).tracking(-0.5)
                    .contentTransition(.opacity)
            }
            else { ProgressView().controlSize(.small) }
        }
        .wispCard()
        .wispAnimation(.change, value: bytes)
        ActionRow("Check vault integrity", "checkmark.shield") {
            perform("Checking encrypted files…") {
                try await library.vault.verifyIntegrity()
                return "All stored files passed the integrity check."
            }
        }
        ActionRow("Reclaim unused space", "internaldrive") {
            perform("Checking unused files…") {
                try await library.vault.compact()
                bytes = await library.vault.storageBytes()
                return "Unused files removed. Saved versions are intact."
            }
        }
        settingsNote("Wisp checks the vault before removing unused files. Documents in Recently Deleted remain recoverable.")
        SectionHeading("Private iCloud")
        if library.cloudAvailable {
            Toggle("Sync on this device", isOn: Binding(get: { library.syncEnabled }, set: { enabled in
                if enabled && library.restoredAt != nil { confirmRestoredSync = true }
                else { library.setSync(enabled) }
            }))
            if library.syncEnabled {
                ActionRow("Sync now", "arrow.triangle.2.circlepath") {
                    perform("Syncing…") {
                        await library.synchronize()
                        bytes = await library.vault.storageBytes()
                        return nil
                    }
                }.disabled(library.syncing)
                if !library.syncMessage.isEmpty { settingsNote(library.syncMessage) }
                settingsNote("Sync checks for changes. Verify a separate encrypted backup to test recovery.")
            }
            settingsNote("Enable sync here on the first device. On a fresh installation on another device, choose Join existing iCloud vault and enter the same recovery key. Keep a separate backup.")
        } else {
            settingsNote("This build stores your vault locally. Private sync requires an iCloud-enabled build.")
        }
    }

    @ViewBuilder private var recovery: some View {
        Button { pick(.backup) } label: {
            Label("Create encrypted backup", systemImage: "archivebox").frame(maxWidth: .infinity)
        }
        .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
        settingsNote("Choose a folder outside Wisp. Backups include your library, original files, previous versions and Recently Deleted.")
        SectionHeading("Verify your key or backup")
        SecureField("Recovery key", text: $key)
            .privacySensitive()
            .autocorrectionDisabled()
            .wispField()
        settingsNote("Enter the 64 characters you saved. Spaces and hyphens are optional.")
        Group {
            ActionRow("Check vault key", "key") {
                let entered = key
                key = ""
                perform("Checking key…") {
                    guard await library.vault.verifyRecoveryKey(entered) else { throw LibraryError.key }
                    return "This recovery key matches your vault."
                }
            }
            ActionRow("Check a backup file", "checkmark.seal") { pick(.verify) }
        }
        .disabled(key.trimmed.isEmpty)
        SectionHeading("Recover your library")
        settingsNote("Keep the key offline, separate from your backup. Wisp can’t recover a lost key.")
        settingsNote("If this device loses access, choose Use recovery key on the lock screen. To restore on a fresh installation, choose Restore encrypted backup before creating a vault. Select the .wisp file and enter its key.")
        settingsNote("Verify your backup and open your restored documents before removing the old installation. For copies you can open independently, use General & export.")
    }

    @ViewBuilder private var organization: some View {
        Toggle("Organize with the on-device model", isOn: preference(\.localModel))
            .toggleStyle(SetupOption(symbol: "folder", detail: "Help name and file documents on this device."))
        if library.preferences.localModel && modelAvailable == false {
            settingsNote("The model is unavailable. Wisp uses local rules and can retry when the model is ready.")
        }
        VStack(spacing: 12) {
            Toggle("File documents automatically", isOn: preference(\.automaticFiling))
            if library.preferences.automaticFiling {
                Toggle("Create subfolders", isOn: preference(\.useSubfolders))
            }
        }
        .wispAnimation(.change, value: library.preferences.automaticFiling)
        Toggle("Name documents automatically", isOn: preference(\.automaticNaming))
        Toggle("Check for similar documents", isOn: preference(\.detectSimilar))
        SectionHeading("Family members")
        settingsNote("Add distinct names as they appear on your documents. You can change the owner on each document.")
        ForEach(library.preferences.family, id: \.self) { member in
            HStack {
                Text(member)
                Spacer()
                MediaIcon("Remove \(member)", "minus.circle") {
                    change { $0.family.removeAll { $0 == member } }
                }
            }
        }
        HStack {
            TextField("Name", text: $name)
                .autocorrectionDisabled().wispField()
                .onSubmit(addMember)
            MediaIcon("Add family member", "plus") { addMember() }.disabled(name.trimmed.isEmpty)
        }
        if !library.preferences.filingRules.isEmpty {
            SectionHeading("Remembered folders")
            ForEach(library.preferences.filingRules.keys.sorted(), id: \.self) { key in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(key.split(separator: "\u{1f}").joined(separator: " · "))
                        settingsNote(library.state.path(library.preferences.filingRules[key]))
                    }
                    Spacer()
                    MediaIcon("Forget folder preference", "minus.circle") {
                        change { $0.filingRules.removeValue(forKey: key) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var scanning: some View {
        MediaPicker(title: "Color", value: preference(\.color))
        MediaPicker(title: "Export format", value: preference(\.format))
        MediaPicker(title: "PDF quality", value: preference(\.quality))
        settingsNote("Scans are saved as PDF. The export format applies when you export from the viewer. For a custom maximum, enter the size when you save the scan.")
        if let supportedLanguages {
            SectionHeading("Text recognition")
            let names = ["en": "English", "ru": "Russian", "uz": "Uzbek"]
            let preferred = ["en", "ru", "uz"]
            let available = preferred.filter(supportedLanguages.contains).compactMap { names[$0] }
            let missing = preferred.filter { !supportedLanguages.contains($0) }.compactMap { names[$0] }
            if !available.isEmpty { settingsNote("Preferred scan languages include " + available.formatted(.list(type: .and)) + ".") }
            if !missing.isEmpty { settingsNote("Unavailable for scans on this device — " + missing.joined(separator: ", ") + ". Digital text remains searchable.") }
        }
    }

    @ViewBuilder private var reminders: some View {
        Toggle("Expiration reminders", isOn: Binding(get: { library.preferences.reminders }, set: { enabled in
            perform(nil) {
                if enabled {
                    let granted = try await library.requestNotifications()
                    reminderAuthorization = granted ? .authorized : .denied
                    if !granted { return "Allow notifications for Wisp in system settings to receive reminders." }
                }
                try Task.checkCancellation()
                var settings = library.preferences
                settings.reminders = enabled
                if enabled && settings.reminderDays.isEmpty { settings.reminderDays = [30, 7, 1] }
                try await library.configure(settings)
                return nil
            }
        }))
        settingsNote("Alerts show a general message. Document names and details stay hidden.")
        if library.preferences.reminders {
            if reminderAuthorization == .notDetermined {
                ActionRow("Allow notifications on this device", "bell") {
                    perform(nil) {
                        let granted = try await library.requestNotifications()
                        reminderAuthorization = granted ? .authorized : .denied
                        if granted { library.refreshReminders() }
                        return nil
                    }
                }
            } else if reminderAuthorization == .denied {
                settingsNote("Allow notifications for Wisp in system settings to receive reminders.")
            }
            SectionHeading("Days before expiration")
            ForEach([90, 60, 30, 14, 7, 1], id: \.self) { day in
                Toggle(day == 1 ? "1 day" : "\(day) days", isOn: Binding(get: {
                    library.preferences.reminderDays.contains(day)
                }, set: { selected in
                    change { settings in
                        settings.reminderDays.removeAll { $0 == day }
                        if selected { settings.reminderDays.append(day) }
                        settings.reminderDays.sort(by: >)
                    }
                }))
            }
            if library.preferences.reminderDays.isEmpty {
                settingsNote("No default reminders are scheduled. Individual document schedules still apply.")
            }
            settingsNote("Reminders arrive at 9 a.m. local time. Wisp schedules the next 60 alerts when you open your vault.")
        }
    }

    @ViewBuilder private var general: some View {
        SectionHeading("Export documents")
        settingsNote("Create a ZIP of your current documents in their file formats. The ZIP is unencrypted and opens without Wisp. Store it somewhere private.")
        Toggle("Include previous versions", isOn: $allVersions)
        if !library.state.deleted.isEmpty {
            Toggle("Include Recently Deleted", isOn: $includeDeleted)
        }
        ActionRow("Export unencrypted ZIP", "square.and.arrow.up") { confirmExport = true }
            .disabled(includeDeleted ? library.state.documents.isEmpty : library.state.active.isEmpty)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                WispMark().frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("About Wisp").font(.title3.bold()).tracking(-0.5).accessibilityAddTraits(.isHeader)
                    if let version, let build { settingsNote("Version \(version) (\(build))") }
                }
            }
            settingsNote("Your documents are organized on this device. For a restorable copy of the entire vault, choose Backup & recovery.")
        }
        .wispCard().padding(.top, 14)
    }

    private func pick(_ action: FileAction) {
        notice = nil
        fileAction = action
        picking = true
    }

    private func use(_ url: URL, for action: FileAction) {
        let recovery = action == .verify ? key : ""
        key = ""
        let messages = [FileAction.verify: "Checking backup…", .backup: "Creating backup…", .export: "Exporting documents…"]
        perform(messages[action]) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let stamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
            switch action {
            case .verify:
                try await library.vault.verifyBackup(at: url, key: recovery)
                return "Backup verified with the supplied recovery key."
            case .backup:
                let target = url.appendingPathComponent("Wisp Backup \(stamp).wisp")
                try await library.vault.backup(to: target)
                return "Encrypted backup saved. Verify it with your recovery key."
            case .export:
                let target = url.appendingPathComponent("Wisp Documents \(stamp).zip")
                let documents = includeDeleted ? library.state.documents : library.state.active
                let entries = try await Self.archiveEntries(documents, allVersions: allVersions)
                try await library.vault.exportArchive(entries: entries, to: target)
                return "Unencrypted ZIP saved. Keep it in a private location."
            }
        }
    }

    @concurrent
    private static func archiveEntries(_ documents: [Document], allVersions: Bool) async throws -> [(String, UUID)] {
        try documents.flatMap { document -> [(String, UUID)] in
            try Task.checkCancellation()
            let versions = allVersions ? document.versions : Array(document.versions.suffix(1))
            let prefix = document.deleted == nil ? "" : "Deleted – "
            let base = DocumentTitle.exportStem(document.title)
            return versions.enumerated().map { index, file in
                let suffix = versions.count > 1 ? " – v\(index + 1)" : ""
                return (prefix + base + suffix + "." + file.ext, file.id)
            }
        }
    }

    private func preference<Value>(_ key: WritableKeyPath<Preferences, Value>) -> Binding<Value> {
        Binding(get: { library.preferences[keyPath: key] }, set: { value in
            change { $0[keyPath: key] = value }
        })
    }

    private func addMember() {
        let member = name.trimmed
        guard !member.isEmpty, member.count <= 60, member == member.safeLabel,
              !library.preferences.family.contains(where: { $0.localizedCaseInsensitiveCompare(member) == .orderedSame })
        else { notice = "Enter a distinct name of up to 60 characters."; return }
        perform(nil) {
            var settings = library.preferences
            settings.family.append(member)
            try await library.configure(settings)
            name = ""
            return nil
        }
    }

    private func change(_ edit: @escaping (inout Preferences) -> Void) {
        perform(nil) {
            var settings = library.preferences
            edit(&settings)
            try await library.configure(settings)
            return nil
        }
    }

    private func perform(_ message: String?, operation work: @escaping @MainActor () async throws -> String?) {
        guard operation == nil else { return }
        notice = message
        let token = library.session
        operation = Task {
            defer { operation = nil }
            do {
                try library.requireOpen(token)
                let result = try await work()
                try library.requireOpen(token)
                notice = result
            } catch is CancellationError {
                notice = nil
            } catch {
                guard library.session == token else { return }
                notice = error is LibraryError || error is VaultError
                    ? error.localizedDescription : "Couldn’t complete this action. Check permissions and available space."
            }
        }
    }
}

private func settingsNote(_ text: String) -> some View {
    Text(text).font(.subheadline).foregroundStyle(WispStyle.secondary)
        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
}
