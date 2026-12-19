import CryptoKit
import Foundation
import LocalAuthentication

/// Serializes publication of encrypted catalogs. Cloud and authentication suspension points use
/// a session token so late responses cannot unlock a closed vault or replace more recent edits.
actor Vault<State: VaultState> {
    nonisolated let files: VaultFiles
    nonisolated var exists: Bool { files.exists }
    // A display hint only. Unlock always checks the authenticated binding.
    nonisolated var requiresPIN: Bool {
        exists && (try? VaultFiles.length(files.binding)) != UInt64(VaultBinding.legacySize)
    }
    let isFixture: Bool
    var session = UUID()
    var secrets: VaultSecrets?
    var current: VaultCatalog<State>?
    var syncing = false
    private var context: LAContext?
    private var pending: [UUID: UInt64] = [:]
    private var lease: FileHandle?

    init() {
        let directory = URL.applicationSupportDirectory
            .appendingPathComponent("Wisp", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
        self.files = VaultFiles(directory: directory)
        self.isFixture = false
    }

    #if DEBUG
    private var fixtureKey: (slot: UUID, master: SymmetricKey)?

    /// Test authentication lives only in memory. Production paths and a real keychain are never used.
    init(testDirectory: URL) {
        let directory = testDirectory.appendingPathComponent("WispTests", isDirectory: true)
        self.files = VaultFiles(directory: directory)
        self.isFixture = true
    }
    #endif

    static var cloudConfigured: Bool {
        #if WISP_CLOUD
        true
        #else
        false
        #endif
    }

    static func newRecoveryKey() -> String { VaultSecrets.newRecoveryKey() }

    func lock() {
        session = UUID()
        context?.invalidate()
        context = nil
        secrets = nil
        current = nil
        pending.removeAll()
        try? lease?.close()
        lease = nil
    }

    func checkSession(_ token: UUID) throws {
        try Task.checkCancellation()
        guard token == session else { throw VaultError.locked }
    }

    func unlocked() throws -> (VaultSecrets, VaultCatalog<State>) {
        guard let secrets, let current else { throw VaultError.locked }
        return (secrets, current)
    }

    private func authenticate(biometrics: Bool = true) async throws -> LAContext {
        lock()
        let token = session
        let auth = LAContext()
        context = auth
        #if DEBUG
        if isFixture { return auth }
        #endif
        do {
            try await VaultAccess.authenticate(auth, biometrics: biometrics)
            try checkSession(token)
            return auth
        } catch {
            endAuthentication(auth)
            throw error
        }
    }

    private func endAuthentication(_ auth: LAContext) {
        auth.invalidate()
        if context === auth { context = nil }
    }

    private func acquire(_ location: VaultFiles) throws -> FileHandle {
        let fd = Darwin.open(location.directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw VaultError.storage }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            _ = Darwin.close(fd)
            throw VaultError.changed
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func bind(_ keys: VaultSecrets, at destination: VaultFiles, using auth: LAContext,
                      pin: String?, replacing: Bool = false) throws -> UUID? {
        // Only isolated test fixtures create legacy bindings. Existing ones remain readable.
        guard pin != nil || isFixture else { throw VaultError.pinRequired }
        var previous: VaultBinding?
        if replacing {
            previous = try? VaultBinding.load(from: destination.binding, using: { _ in keys }).binding
            // Only an authenticated legacy binding may be recovered without enrolling a PIN.
            guard pin != nil || previous?.requiresPIN == false else { throw VaultError.pinRequired }
        }
        let binding = try VaultBinding(keys: keys, pin: pin)
        #if DEBUG
        if isFixture {
            try binding.save(to: destination.binding, keys: keys)
            fixtureKey = (binding.slot, keys.master)
            return nil
        }
        #endif
        try VaultAccess.install(keys.master, slot: binding.slot, context: auth)
        do {
            try binding.save(to: destination.binding, keys: keys)
        } catch {
            VaultAccess.remove(binding.slot)
            throw error
        }
        if let previous { VaultAccess.remove(previous.slot) }
        return binding.slot
    }

    private func deviceKey(_ auth: LAContext, header: VaultHeader, pin: String?) throws -> VaultSecrets {
        let (binding, keys) = try VaultBinding.load(from: files.binding) { slot in
            #if DEBUG
            if isFixture {
                guard let fixtureKey, slot == fixtureKey.slot else { throw VaultError.keyUnavailable }
                return VaultSecrets(header: header, master: fixtureKey.master)
            }
            #endif
            return VaultSecrets(header: header, master: try VaultAccess.read(slot, context: auth))
        }
        try binding.check(pin, keys: keys, at: files.binding)
        return keys
    }

    func create(initial: State, recoveryKey: String, biometrics: Bool = true, pin: String? = nil) async throws {
        guard !exists else { throw VaultError.alreadyExists }
        let auth = try await authenticate(biometrics: biometrics)
        defer { endAuthentication(auth) }
        do {
            let keys = try VaultSecrets.create(recovery: recoveryKey)
            let catalog = try VaultCatalog(state: initial, sizes: [:])
            let staged = try files.staging()
            defer { try? FileManager.default.removeItem(at: staged.directory) }
            try VaultFiles.write(keys.encode(catalog), to: staged.catalog)
            try install(staged, keys: keys, catalog: catalog, auth: auth, pin: pin)
        } catch { throw VaultError.safe(error) }
    }

    private func install(_ staged: VaultFiles, keys: VaultSecrets, catalog: VaultCatalog<State>,
                         auth: LAContext, pin: String?) throws {
        guard !exists else { throw VaultError.alreadyExists }
        let fileLock = try acquire(staged)
        let slot = try bind(keys, at: staged, using: auth, pin: pin)
        do {
            try Task.checkCancellation()
            try VaultFiles.publish(staged.directory, at: files.directory)
        } catch {
            if let slot { VaultAccess.remove(slot) }
            throw error
        }
        lease = fileLock
        secrets = keys
        current = catalog
    }

    func unlock(biometrics: Bool = true, pin: String? = nil) async throws -> State {
        let auth = try await authenticate(biometrics: biometrics)
        defer { endAuthentication(auth) }
        do {
            let fileLock = try acquire(files)
            let envelope = try VaultEnvelope.load(files)
            let keys = try deviceKey(auth, header: envelope.header, pin: pin)
            let catalog = try openCatalog(envelope, keys: keys)
            lease = fileLock
            secrets = keys
            current = catalog
            return catalog.state
        } catch { throw VaultError.safe(error) }
    }

    func recover(key: String, biometrics: Bool = true, pin: String? = nil) async throws -> State {
        let auth = try await authenticate(biometrics: biometrics)
        defer { endAuthentication(auth) }
        do {
            let fileLock = try acquire(files)
            let envelope = try VaultEnvelope.load(files)
            let keys = try VaultSecrets.recover(envelope.header, key: key)
            let catalog = try openCatalog(envelope, keys: keys)
            _ = try bind(keys, at: files, using: auth, pin: pin, replacing: true)
            lease = fileLock
            secrets = keys
            current = catalog
            return catalog.state
        } catch { throw VaultError.safe(error) }
    }

    private func openCatalog(_ envelope: VaultEnvelope, keys: VaultSecrets) throws -> VaultCatalog<State> {
        try files.checkObjectsDirectory()
        let catalog: VaultCatalog<State> = try keys.decode(envelope)
        if catalog.migratedFrom != nil {
            for (id, length) in catalog.sizes {
                try VaultBlob.read(files.object(id), id: id, secrets: keys, expected: length)
            }
            // Any validation, cancellation or storage failure leaves the previous catalog in place.
            try VaultFiles.write(keys.encode(catalog), to: files.catalog, replacing: true)
        }
        return catalog
    }

    func verifyRecoveryKey(_ key: String) -> Bool {
        guard let secrets, let recovered = try? VaultSecrets.recover(secrets.header, key: key) else { return false }
        return recovered.master == secrets.master
    }

    func store(_ data: Data) throws -> UUID {
        let (keys, _) = try unlocked()
        let id = UUID()
        var offset = data.startIndex
        do {
            try files.checkObjectsDirectory()
            pending[id] = try VaultBlob.write(to: files.object(id), id: id, secrets: keys, size: UInt64(data.count)) { count in
                defer { offset += count }
                return data.subdata(in: offset..<(offset + count))
            }
            return id
        } catch { throw VaultError.safe(error) }
    }

    func store(file: URL) throws -> UUID {
        try ingest(file: file).id
    }

    /// Hash exactly the bytes being sealed. A separate pass can see different file-provider data.
    func ingest(file: URL) throws -> (id: UUID, hash: SHA256.Digest, byteCount: Int) {
        let (keys, _) = try unlocked()
        let id = UUID()
        do {
            try files.checkObjectsDirectory()
            let size = try VaultFiles.length(file)
            let input = try FileHandle(vaultReading: file)
            defer { try? input.close() }
            var digest = SHA256()
            let encoded = try VaultBlob.write(to: files.object(id), id: id, secrets: keys, size: size) { count in
                let bytes = try input.vaultRead(count)
                digest.update(data: bytes)
                return bytes
            }
            try input.vaultRequireEnd()
            pending[id] = encoded
            return (id, digest.finalize(), Int(size))
        } catch { throw VaultError.safe(error) }
    }

    func read(_ id: UUID) throws -> Data {
        let (keys, catalog) = try unlocked()
        guard let expected = catalog.sizes[id] ?? pending[id] else { throw VaultError.damaged }
        var output = Data(capacity: Int(min(expected, 256 * 1_024 * 1_024)))
        do {
            try VaultBlob.read(files.object(id), id: id, secrets: keys, expected: expected) { output.append($0) }
            return output
        } catch { throw VaultError.safe(error) }
    }

    func save(_ state: State) throws {
        let (keys, catalog) = try unlocked()
        do {
            var sizes: [UUID: UInt64] = [:]
            for id in state.blobIDs {
                if let existing = catalog.sizes[id] {
                    sizes[id] = existing
                } else if let length = pending[id] {
                    try VaultBlob.read(files.object(id), id: id, secrets: keys, expected: length)
                    sizes[id] = length
                } else {
                    throw VaultError.damaged
                }
            }
            let updated = try VaultCatalog(state: state, sizes: sizes)
            try VaultFiles.write(keys.encode(updated), to: files.catalog, replacing: true)
            current = updated
            for id in sizes.keys { pending.removeValue(forKey: id) }
        } catch { throw VaultError.safe(error) }
    }

    func verifyIntegrity() throws {
        let (keys, catalog) = try unlocked()
        do {
            try files.checkObjectsDirectory()
            let disk: VaultCatalog<State> = try keys.decode(VaultEnvelope.load(files))
            guard disk.revision == catalog.revision else { throw VaultError.changed }
            for (id, length) in disk.sizes {
                try VaultBlob.read(files.object(id), id: id, secrets: keys, expected: length)
            }
        } catch { throw VaultError.safe(error) }
    }

    func storageBytes() -> Int64 { files.storageBytes() }

    func compact() throws {
        guard !syncing else { throw VaultError.changed }
        let (_, catalog) = try unlocked()
        try verifyIntegrity()
        do {
            let manager = FileManager.default
            // Catalog/checkpoint writes share the vault actor. No live write is in flight here.
            for url in try manager.contentsOfDirectory(at: files.directory, includingPropertiesForKeys: [])
                where url.lastPathComponent.hasPrefix(".partial-") {
                try Task.checkCancellation()
                _ = try VaultFiles.length(url)
                try manager.removeItem(at: url)
            }
            for url in try manager.contentsOfDirectory(at: files.objects, includingPropertiesForKeys: []) {
                try Task.checkCancellation()
                if let id = UUID(uuidString: url.lastPathComponent), catalog.sizes[id] == nil, pending[id] == nil {
                    _ = try VaultFiles.length(url)
                    try manager.removeItem(at: url)
                } else if url.lastPathComponent.hasPrefix(".partial-") {
                    _ = try VaultFiles.length(url)
                    try manager.removeItem(at: url)
                }
            }
        } catch { throw VaultError.safe(error) }
    }

    func backup(to url: URL) throws {
        let (keys, catalog) = try unlocked()
        do {
            try VaultBackup.write(to: url, files: files, secrets: keys, catalog: catalog)
        } catch { throw VaultError.safe(error) }
    }

    func verifyBackup(at url: URL, key: String) throws {
        _ = try unlocked()
        do {
            let _: (VaultSecrets, VaultCatalog<State>) = try VaultBackup.verify(at: url, recoveryKey: key)
        } catch { throw VaultError.safe(error) }
    }

    func restore(from url: URL, key: String, pin: String? = nil) async throws -> State {
        guard !exists else { throw VaultError.alreadyExists }
        let auth = try await authenticate()
        defer { endAuthentication(auth) }
        do {
            let staged = try files.staging()
            defer { try? FileManager.default.removeItem(at: staged.directory) }
            let (keys, catalog): (VaultSecrets, VaultCatalog<State>) = try VaultBackup.verify(
                at: url, recoveryKey: key, staging: staged
            )
            try VaultFiles.write(Data(), to: staged.restoreMarker)
            try install(staged, keys: keys, catalog: catalog, auth: auth, pin: pin)
            return catalog.state
        } catch { throw VaultError.safe(error) }
    }

    func joinCloud(key: String, pin: String? = nil) async throws -> State {
        try await joinCloud(key: key, using: cloudTransport(), pin: pin)
    }

    func joinCloud(key: String, using client: any VaultTransport, pin: String? = nil) async throws -> State {
        guard !exists else { throw VaultError.alreadyExists }
        let auth = try await authenticate()
        defer { endAuthentication(auth) }
        let token = session
        do {
            let staged = try files.staging()
            defer { try? FileManager.default.removeItem(at: staged.directory) }
            let (keys, catalog) = try await downloadVault(from: client, key: key, into: staged, session: token)
            try checkSession(token)
            try install(staged, keys: keys, catalog: catalog, auth: auth, pin: pin)
            return catalog.state
        } catch { throw VaultError.safe(error) }
    }
}
