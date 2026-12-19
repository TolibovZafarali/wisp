import Foundation
import Observation
import CryptoKit

typealias DocumentVault = Vault<LibraryState>

@Observable @MainActor
final class Library {
    enum Phase { case checking, setup, locked, open }
    let vault: DocumentVault
    let fixture: Bool
    private(set) var generation = 0
    private(set) var state = LibraryState() { didSet { generation += 1 } }
    private(set) var phase = Phase.checking
    private(set) var session = UUID()
    var notice: String?
    var processing: String?
    var activity: String?
    @ObservationIgnored private var activityInstant = ContinuousClock.now
    @ObservationIgnored var lastActivity = Date() { didSet { activityInstant = .now } }
    private(set) var restoredAt: Date?
    var syncEnabled = false
    var syncMessage = ""
    var busy = false
    var preferences: Preferences { state.preferences }

    @ObservationIgnored var worker: Task<Void, Never>?
    @ObservationIgnored private var importing = 0
    @ObservationIgnored private var locking: Task<Void, Never>?
    @ObservationIgnored private var transferJob: Task<LibraryState, Error>?
    @ObservationIgnored var notifications: Task<Void, Never>?
    @ObservationIgnored var nextReminderRefresh = Date.distantFuture
    @ObservationIgnored var syncJob: Task<Void, Never>?
    @ObservationIgnored var waiting: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var writing = false
    @ObservationIgnored var requestedPasswords: [UUID: String] = [:]
    @ObservationIgnored var lastRetry = Date.distantPast
    private(set) var syncing = false
    @ObservationIgnored var shareImporting = false
    @ObservationIgnored var lastSync = Date.distantPast

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-WispFixtures") {
            fixture = true
            vault = DocumentVault(testDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            return
        }
        #endif
        fixture = false
        vault = DocumentVault()
    }

    #if DEBUG
    @ObservationIgnored var directionsAvailable: Bool?

    init(testDirectory: URL) {
        fixture = true
        vault = DocumentVault(testDirectory: testDirectory)
    }
    #endif

    var cloudAvailable: Bool { !fixture && DocumentVault.cloudConfigured }
    private var storedBiometrics: Bool { UserDefaults.standard.object(forKey: "useBiometrics") as? Bool ?? true }

    func start() async {
        guard phase == .checking, !busy else { return }
        busy = true
        defer { busy = false }
        if !fixture { TemporaryOutput.clean() }
        #if DEBUG
        if fixture {
            do {
                if ProcessInfo.processInfo.arguments.contains("-WispWelcome") {
                    phase = .setup
                    return
                }
                let examples = try await makeFixtures()
                try await vault.create(initial: .init(), recoveryKey: DocumentVault.newRecoveryKey())
                var sample = LibraryState()
                for (var item, payload) in examples {
                    let id = try await vault.store(payload)
                    item.versions = [FileVersion(id: id, filename: item.title + ".pdf",
                                                 hash: FileIO.digest(payload), byteCount: payload.count)]
                    item.folderID = sample.folders.first { $0.name == item.folder }?.id
                    sample.documents.append(item)
                }
                if ProcessInfo.processInfo.arguments.contains("-WispEmpty") {
                    sample = LibraryState()
                } else if ProcessInfo.processInfo.arguments.contains("-WispReview") {
                    var copy = sample.documents[0]
                    copy.id = UUID()
                    copy.sampleKind = .file
                    copy.title = "Insurance copy"
                    copy.favoriteOrder = nil
                    copy.needsReview = true
                    copy.similarID = sample.documents[0].id
                    sample.documents[2].deleted = .now
                    sample.documents.append(copy)
                }
                try await vault.save(sample)
                try opened(sample)
            } catch { report(error); phase = .setup }
            return
        }
        #endif
        phase = vault.exists ? .locked : .setup
    }

    enum Access {
        case create(String, Preferences), unlock, recover(String), restore(URL, String), join(String)
    }

    func access(_ mode: Access, pin: String? = nil) async {
        guard !busy, phase != .open else { return }
        busy = true
        notice = nil
        defer { busy = false }
        let token = session
        do {
            await locking?.value
            guard token == session else { return }
            let loaded: LibraryState
            switch mode {
            case .create(let key, let settings):
                loaded = LibraryState(preferences: settings)
                try await vault.create(initial: loaded, recoveryKey: key, biometrics: settings.biometrics, pin: pin)
            case .unlock: loaded = try await vault.unlock(biometrics: storedBiometrics, pin: pin)
            case .recover(let key): loaded = try await vault.recover(key: key, biometrics: storedBiometrics, pin: pin)
            case .restore(let file, let key):
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                loaded = try await vault.restore(from: file, key: key, pin: pin)
            case .join(let key):
                guard cloudAvailable else { throw LibraryError.unavailable }
                loaded = try await vault.joinCloud(key: key, pin: pin)
            }
            if !fixture {
                switch mode {
                case .create, .restore: UserDefaults.standard.set(false, forKey: "syncEnabled")
                case .join: UserDefaults.standard.set(true, forKey: "syncEnabled")
                default: break
                }
            }
            guard token == session else {
                await vault.lock()
                phase = vault.exists ? .locked : .setup
                return
            }
            try opened(loaded)
        } catch {
            await vault.lock()
            phase = vault.exists ? .locked : .setup
            if token == session { report(error) }
        }
    }

    private func opened(_ loaded: LibraryState) throws {
        state = try loaded.checked()
        session = UUID()
        lastActivity = .now
        phase = .open
        if !fixture {
            if UserDefaults.standard.bool(forKey: "unfinishedImport") {
                notice = "An import was interrupted. Check Recent and retry any missing items. The sources are unchanged."
                UserDefaults.standard.removeObject(forKey: "unfinishedImport")
            }
            syncEnabled = cloudAvailable && UserDefaults.standard.bool(forKey: "syncEnabled")
            UserDefaults.standard.set(preferences.biometrics, forKey: "useBiometrics")
        }
        restoredAt = vault.files.restoredAt
        let token = session
        Task {
            guard token == session else { return }
            if let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: .now),
               state.documents.contains(where: { ($0.deleted ?? .distantFuture) <= cutoff && $0.problem != "Deletion conflict" }) {
                if let end = LibraryState.restoreGraceEnd(restoredAt), Date.now < end {
                    notice = "Check Recently Deleted. Automatic removal is paused until " + end.formatted() + " after this restore."
                } else {
                    do {
                        try await update { $0.expire(restoredAt: restoredAt) }
                        try requireOpen(token)
                        try await vault.compact()
                    } catch { if session == token { report(error) } }
                }
            }
            guard token == session else { return }
            await drainInbox()
            guard token == session else { return }
            retryWork()
            refreshReminders()
            if syncEnabled { await synchronize() }
        }
    }

    func beginImport() {
        importing += 1
        if !fixture { UserDefaults.standard.set(true, forKey: "unfinishedImport") }
    }

    func endImport(_ token: UUID) {
        guard token == session else { return }
        importing = max(0, importing - 1)
        if importing == 0 && !fixture { UserDefaults.standard.removeObject(forKey: "unfinishedImport") }
    }

    func lock() {
        guard phase == .open || busy else { return }
        session = UUID()
        importing = 0
        worker?.cancel()
        worker = nil
        syncJob?.cancel()
        transferJob?.cancel()
        syncMessage = ""
        notifications?.cancel()
        nextReminderRefresh = .distantFuture
        requestedPasswords.removeAll()
        restoredAt = nil
        #if os(macOS)
        PrivateClipboard.clearIfOwned()
        #endif
        activity = nil
        processing = nil
        notice = nil
        phase = vault.exists ? .locked : .setup
        state = LibraryState()
        if !fixture { TemporaryOutput.clean() }
        locking = Task { await vault.lock() }
    }

    private var expired: Bool {
        let timeout = preferences.lockMinutes * 60
        let elapsed = Date().timeIntervalSince(lastActivity)
        return elapsed < 0 || elapsed >= Double(timeout) || activityInstant.duration(to: .now) >= .seconds(timeout)
    }

    func recordActivity() {
        guard phase == .open else { return }
        // A late first input must not reset a timeout missed during sleep or a blocked event loop.
        if expired { lock() } else { lastActivity = .now }
    }

    func tick() {
        guard phase == .open else { return }
        if expired { lock(); return }
        if Date.now >= nextReminderRefresh { refreshReminders() }
        if Date().timeIntervalSince(lastRetry) > 90 { retryWork() }
        if syncEnabled && Date().timeIntervalSince(lastSync) > 120 { Task { await synchronize() } }
    }

    func report(_ error: Error) {
        if error is CancellationError { return }
        if error is LibraryError || error is VaultError || error is ExtractionError || error is MediaFailure {
            notice = error.localizedDescription
        } else if (error as NSError).code == NSFileWriteOutOfSpaceError {
            notice = LibraryError.storage.localizedDescription
        } else {
            notice = "The operation could not be completed. Check access and available space, then try again."
        }
    }

    func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        let token = session
        Task {
            guard token == session else { return }
            do { try await operation() }
            catch { if session == token { report(error) } }
        }
    }

    func acquireWrite() async {
        if !writing { writing = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func releaseWrite() {
        if waiting.isEmpty { writing = false }
        else { waiting.removeFirst().resume() }
    }

    func requireOpen(_ token: UUID) throws {
        try Task.checkCancellation()
        guard phase == .open, session == token else { throw LibraryError.locked }
    }

    /// Serialize read-modify-write through the entire actor hop. Publish only after the atomic catalog commit.
    func update(_ change: (inout LibraryState) throws -> Void) async throws {
        let token = session
        // Local writes take priority. The sync journal retains interrupted uploads for the next attempt.
        transferJob?.cancel()
        await acquireWrite()
        defer { releaseWrite() }
        try requireOpen(token)
        var draft = state
        try change(&draft)
        guard draft != state else { return }
        let allowance = fixture ? nil : CommitAllowance()
        defer { allowance?.finish() }
        try await vault.save(draft)
        guard phase == .open, session == token else { return }
        state = draft
        scheduleSync()
    }

    func configure(_ settings: Preferences) async throws {
        try await update { state in
            if settings.localModel != state.preferences.localModel {
                for i in state.documents.indices where !state.documents[i].confirmed {
                    let retry = settings.localModel && !state.documents[i].pages.isEmpty && state.documents[i].problem == nil
                    if state.documents[i].modelPending != retry {
                        state.documents[i].modelPending = retry
                        state.documents[i].revision.advance()
                    }
                }
            }
            state.preferences = settings
        }
        if !fixture { UserDefaults.standard.set(settings.biometrics, forKey: "useBiometrics") }
        refreshReminders()
        retryWork()
    }

    func change(_ ids: Set<UUID>, _ action: @escaping (inout Document) -> Void) {
        perform {
            try await self.update { $0.change(ids, action) }
            self.refreshReminders()
            if self.state.active.contains(where: { ids.contains($0.id) && $0.pending }) { self.retryWork() }
        }
    }

    func favorite(_ id: UUID) {
        perform {
            try await self.update { state in
                let order = Date().timeIntervalSince1970
                state.change([id]) {
                    $0.favoriteOrder = $0.favorite ? nil : order
                    $0.filingRequest?.favoriteChanged = true
                }
                if let i = state.folders.firstIndex(where: { $0.id == id }) {
                    state.folders[i].favoriteOrder = state.folders[i].favoriteOrder == nil ? order : nil
                    state.folders[i].revision.advance()
                }
            }
        }
    }

    func reorder(_ ordered: [UUID]) {
        perform {
            try await self.update { state in
                for (i, id) in ordered.enumerated() {
                    state.change([id]) { $0.favoriteOrder = Double(i) }
                    if let j = state.folders.firstIndex(where: { $0.id == id }) {
                        state.folders[j].favoriteOrder = Double(i)
                        state.folders[j].revision.advance()
                    }
                }
            }
        }
    }

    func saveDetails(_ edited: Document, remember: Bool) async throws {
        try await update { state in
            guard let existing = state.document(edited.id), existing.deleted == nil,
                  existing.revision.id == edited.revision.id else { throw LibraryError.busy }
            guard edited.folderID == nil || state.folder(edited.folderID) != nil else { throw LibraryError.folder }
            let folder = state.path(edited.folderID)
            state.change([edited.id]) { item in
                item.title = edited.title.trimmed
                item.folderID = edited.folderID
                item.folder = folder.isEmpty ? "Unfiled" : folder
                item.metadata = edited.metadata
                item.metadata.expirationNeedsConfirmation = false
                item.reminderDays = edited.reminderDays
                item.filingRequest = nil
                item.filingOverrides = nil
                item.confirmed = true
                item.modelPending = false
                item.needsReview = item.similarID != nil
                item.problem = nil
            }
            if remember, !edited.metadata.type.isEmpty {
                state.preferences.filingRules[LibraryState.rule(edited.metadata)] = edited.folderID
            }
        }
        refreshReminders()
    }

    func move(_ ids: Set<UUID>, to folder: UUID?) async throws {
        try await update { state in
            guard folder == nil || state.folder(folder) != nil else { throw LibraryError.folder }
            let path = state.path(folder)
            state.change(ids) { item in
                item.folderID = folder
                item.folder = path.isEmpty ? "Unfiled" : path
                item.keepFolder = true
                item.filingRequest?.folderChanged = true
                item.needsReview = item.similarID != nil || item.metadata.expirationNeedsConfirmation || item.problem != nil
            }
        }
    }

    func duplicate(_ id: UUID) {
        perform {
            try await self.update { state in
                guard var copy = state.document(id) else { throw LibraryError.missing }
                copy.id = UUID()
                copy.revision = Revision()
                copy.title += " copy"
                copy.opened = nil
                copy.created = Date()
                copy.favoriteOrder = nil
                copy.filingRequest = nil
                state.documents.insert(copy, at: 0)
            }
            self.refreshReminders()
        }
    }

    func purge(_ ids: Set<UUID>) {
        perform {
            try await self.update { $0.purge(ids) }
            try await self.vault.compact()
            self.refreshReminders()
        }
    }

    func setSync(_ enabled: Bool) {
        guard cloudAvailable else { return }
        syncEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "syncEnabled")
        syncJob?.cancel()
        if enabled { scheduleSync() }
        else { transferJob?.cancel(); syncMessage = "" }
    }

    private func scheduleSync() {
        guard syncEnabled && !syncing else { return }
        syncJob?.cancel()
        syncJob = Task {
            do { try await Task.sleep(for: .seconds(3)); await synchronize() } catch { }
        }
    }

    func synchronize() async {
        guard cloudAvailable, syncEnabled, !syncing, phase == .open else { return }
        let token = session
        syncing = true
        lastSync = .now
        syncMessage = "Syncing…"
        defer { syncing = false; transferJob = nil }
        await acquireWrite()
        defer { releaseWrite() }
        do {
            try requireOpen(token)
            guard syncEnabled else { return }
            let transfer = Task { try await vault.synchronize(merge: LibraryState.merge) }
            transferJob = transfer
            let result = try await transfer.value
            guard session == token else { return }
            let merged = try result.checked()
            if merged != state { state = merged }
            guard syncEnabled else { return }
            lastSync = .now
            syncMessage = "Last synced " + lastSync.formatted(date: .omitted, time: .shortened)
            refreshReminders()
            retryWork()
        } catch {
            if session == token && syncEnabled {
                if transferJob?.isCancelled == true {
                    syncMessage = "Local changes are waiting to sync."
                    return
                }
                let reason = (error as? VaultError)?.localizedDescription ?? "Couldn’t reach iCloud."
                syncMessage = "Sync paused. " + reason + " Wisp will retry."
            }
        }
    }
}
