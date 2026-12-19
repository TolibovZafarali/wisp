#if DEBUG
import CryptoKit
import Foundation
import Testing
@testable import Wisp

private struct FictionalLibrary: VaultState, Equatable {
    var name = "Juniper sample library"
    var blobIDs: Set<UUID> = []

    static func merge(_ local: Self, _ remote: Self) -> Self {
        Self(name: local.name, blobIDs: local.blobIDs.union(remote.blobIDs))
    }
}

private typealias TestVault = Vault<FictionalLibrary>

private struct EarlierLibrary: VaultState {
    var schema = 1
    var blobIDs: Set<UUID> = []
}

private struct UpgradedLibrary: VaultState, Equatable {
    let schema: Int
    let blobIDs: Set<UUID>
    let label: String?

    func checked() throws -> Self {
        switch schema {
        case 1: Self(schema: 2, blobIDs: blobIDs, label: "Migrated")
        case 2: self
        default: throw VaultError.unsupported
        }
    }
}

private struct TemporaryVault {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let key = TestVault.newRecoveryKey()

    func instance(_ label: String = "source") -> TestVault {
        TestVault(testDirectory: root.appendingPathComponent(label, isDirectory: true))
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private actor TestTransport: VaultTransport {
    private var owner = "test-account"
    private var pointer: VaultRemoteHead?
    private var parts: [String: Data] = [:]
    private var offline = false
    private var collision = false
    private var corruptNextDownload = false
    private var changeHeadOnFetch = false
    private var interruptBeforePublish = false
    private var interruptAfterPublish = false
    private var interruptCleanup = false
    private var pause: (@Sendable () async -> Void)?
    private(set) var attempts = 0
    private(set) var uploads = 0
    private(set) var downloads = 0
    var partCount: Int { parts.count }

    func pauseNextRead(_ operation: @escaping @Sendable () async -> Void) { pause = operation }
    func changeDuringDownload() { changeHeadOnFetch = true }
    func failBeforePublish() { interruptBeforePublish = true }
    func loseResponse() { interruptAfterPublish = true }
    func failCleanup() { interruptCleanup = true }
    func disconnect(_ flag: Bool) { offline = flag }
    func changeOwner() { owner = "other-account" }
    func conflictOnce() { collision = true }
    func damageNextPayload() { corruptNextDownload = true }
    func account() throws -> String {
        if offline { throw VaultError.cloudUnavailable }
        return owner
    }

    func head() async -> VaultRemoteHead? {
        if let operation = pause {
            pause = nil
            await operation()
        }
        return pointer
    }

    func publish(_ bytes: Data, replacing tag: String?) throws {
        attempts += 1
        if interruptBeforePublish {
            interruptBeforePublish = false
            throw VaultError.cloudUnavailable
        }
        if collision {
            collision = false
            throw VaultError.changed
        }
        guard pointer?.tag == tag else { throw VaultError.changed }
        pointer = VaultRemoteHead(data: bytes, tag: UUID().uuidString)
        if interruptAfterPublish {
            interruptAfterPublish = false
            throw VaultError.cloudUnavailable
        }
    }

    func fetch(_ name: String) throws -> Data {
        downloads += 1
        if changeHeadOnFetch, let head = pointer {
            changeHeadOnFetch = false
            pointer = VaultRemoteHead(data: head.data, tag: UUID().uuidString)
        }
        guard var bytes = parts[name] else { throw VaultError.changed }
        if corruptNextDownload {
            corruptNextDownload = false
            bytes[0] ^= 1
        }
        return bytes
    }

    func insert(_ bytes: Data, name: String) throws {
        uploads += 1
        if let existing = parts[name], existing != bytes { throw VaultError.changed }
        parts[name] = bytes
    }

    func retire(_ names: [String]) throws {
        if interruptCleanup {
            interruptCleanup = false
            throw VaultError.cloudUnavailable
        }
        for name in names { parts.removeValue(forKey: name) }
    }

    func includes(_ raw: Data) -> Bool {
        pointer?.data.range(of: raw) != nil || parts.values.contains { $0.range(of: raw) != nil }
    }
}

struct VaultPINTests {
    @Test func validatesFourASCIIDigitsAndKeepsLeadingZeros() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let vault = fixture.instance()
        let state = FictionalLibrary()
        for invalid in ["", "123", "12345", "12a4", "１２３４", "123 "] {
            await #expect(throws: VaultError.pinRequired) {
                try await vault.create(initial: state, recoveryKey: fixture.key, pin: invalid)
            }
            #expect(!vault.exists)
        }
        try await vault.create(initial: state, recoveryKey: fixture.key, pin: "0042")
        await vault.lock()
        #expect(vault.requiresPIN)
        await #expect(throws: VaultError.pinRequired) { try await vault.unlock() }
        await #expect(throws: VaultError.pinRequired) { try await vault.unlock(pin: "42") }
        await #expect(throws: VaultError.incorrectPIN) { try await vault.unlock(pin: "4200") }
        await #expect(throws: VaultError.locked) { try await vault.unlocked() }
        #expect(try await vault.unlock(biometrics: false, pin: "0042") == state)
        await vault.lock()
        let replacement = fixture.instance()
        #expect(replacement.requiresPIN)
        await #expect(throws: VaultError.keyUnavailable) { try await replacement.unlock(pin: "0042") }
        await #expect(throws: VaultError.pinRequired) { try await replacement.recover(key: fixture.key) }
        #expect(try await replacement.recover(key: fixture.key, pin: "9753") == state)
        await replacement.lock()
        await #expect(throws: VaultError.incorrectPIN) { try await replacement.unlock(pin: "0042") }
        #expect(try await replacement.unlock(pin: "9753") == state)
    }

    @Test func cooldownSurvivesBindingReloadAndResetsAfterSuccess() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let vault = fixture.instance()
        try await vault.create(initial: FictionalLibrary(), recoveryKey: fixture.key, pin: "0028")
        let (keys, _) = try await vault.unlocked()
        let url = vault.files.binding
        let initial = try Data(contentsOf: url)
        await vault.lock()
        for _ in 0..<4 {
            await #expect(throws: VaultError.incorrectPIN) { try await vault.unlock(pin: "0000") }
        }
        await #expect(throws: VaultError.pinCooldown(30)) { try await vault.unlock(pin: "0000") }
        await vault.lock()
        do {
            _ = try await vault.unlock(pin: "0028")
            Issue.record("A correct PIN must still wait for the cooldown.")
        } catch VaultError.pinCooldown(let seconds) {
            #expect((1...30).contains(seconds))
        }
        // Read the stored counters again and advance only the test clock.
        func check(_ pin: String, at date: Date) throws {
            let binding = try VaultBinding.load(from: url) { _ in keys }.binding
            try binding.check(pin, keys: keys, at: url, now: date)
        }
        let later = Date.now.addingTimeInterval(60)
        #expect(throws: VaultError.pinCooldown(60)) { try check("0000", at: later) }
        #expect(throws: VaultError.pinCooldown(1)) { try check("0028", at: later.addingTimeInterval(59)) }
        try check("0028", at: later.addingTimeInterval(60))
        #expect(try Data(contentsOf: url) == initial)
        #expect(try await vault.unlock(pin: "0028") == FictionalLibrary())
    }

    @Test func authenticatedBindingRejectsDowngradeAndAllowsRecoveryDuringCooldown() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let vault = fixture.instance()
        try await vault.create(initial: FictionalLibrary(), recoveryKey: fixture.key, pin: "3742")
        await vault.lock()
        for _ in 0..<4 {
            await #expect(throws: VaultError.incorrectPIN) { try await vault.unlock(pin: "1111") }
        }
        await #expect(throws: VaultError.pinCooldown(30)) { try await vault.unlock(pin: "1111") }
        let url = vault.files.binding
        let locked = try Data(contentsOf: url)
        var altered = locked
        altered[altered.count - 33] ^= 1
        try altered.write(to: url)
        await #expect(throws: VaultError.damaged) { try await vault.unlock(pin: "3742") }
        try locked.prefix(68).write(to: url)
        await #expect(throws: VaultError.damaged) { try await vault.unlock() }
        await #expect(throws: VaultError.pinRequired) { try await vault.recover(key: fixture.key) }
        try locked.write(to: url)
        await #expect(throws: VaultError.recoveryKey) {
            try await vault.recover(key: TestVault.newRecoveryKey(), pin: "9001")
        }
        #expect(try Data(contentsOf: url) == locked)
        _ = try await vault.recover(key: fixture.key, pin: "9001")
        await vault.lock()
        #expect(try await vault.unlock(pin: "9001") == FictionalLibrary())
    }

    @Test func pinIsLocalToEachInstallationAndLegacyBindingsStillOpen() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let source = fixture.instance()
        try await source.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        #expect(!source.requiresPIN)
        #expect(try VaultFiles.length(source.files.binding) == 68)
        await source.lock()
        _ = try await source.unlock()
        await source.lock()
        _ = try await source.recover(key: fixture.key, pin: "5554")
        #expect(source.requiresPIN)
        let local = try Data(contentsOf: source.files.binding)
        let backup = fixture.root.appendingPathComponent("sample.wisp")
        try await source.backup(to: backup)
        #expect(try Data(contentsOf: backup).range(of: local) == nil)
        let service = TestTransport()
        _ = try await source.synchronize(using: service, merge: FictionalLibrary.merge)
        #expect(await !service.includes(local))
        let copy = fixture.instance("copy")
        _ = try await copy.restore(from: backup, key: fixture.key, pin: "0312")
        let peer = fixture.instance("peer")
        _ = try await peer.joinCloud(key: fixture.key, using: service, pin: "8877")
        for (vault, pin) in [(copy, "0312"), (peer, "8877")] {
            #expect(vault.requiresPIN)
            await vault.lock()
            await #expect(throws: VaultError.incorrectPIN) { try await vault.unlock(pin: "5554") }
            #expect(try await vault.unlock(pin: pin) == FictionalLibrary())
        }
    }
}

struct VaultTests {
    @Test
    func largeMetadataIsLosslesslyBoundedAndPortable() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let text = String(repeating: "Fictional repeated text ", count: 12_000)
        let state = FictionalLibrary(name: text)
        let compressed = try VaultMetadata.encode(state)
        #expect(compressed.count < text.utf8.count / 2)
        let decoded = try VaultMetadata.decode(FictionalLibrary.self, from: compressed)
        #expect(decoded.name.utf8.count == text.utf8.count)
        #expect(decoded.name == text)
        let plain = try PropertyListEncoder().encode(state)
        #expect(try VaultMetadata.decode(FictionalLibrary.self, from: plain) == state)
        for invalid in [UInt64(1000), VaultEnvelope.maxSize + 1] {
            var malformed = compressed
            malformed.replaceSubrange(8..<16, with: invalid.vaultBytes)
            #expect(throws: VaultError.damaged) { try VaultMetadata.decode(FictionalLibrary.self, from: malformed) }
        }
        let source = fixture.instance()
        try await source.create(initial: state, recoveryKey: fixture.key)
        let archive = fixture.root.appendingPathComponent("library.wisp")
        try await source.backup(to: archive)
        let copy = fixture.instance("copy")
        let restored = try await copy.restore(from: archive, key: fixture.key)
        #expect(restored.name == text)
        let service = TestTransport()
        _ = try await source.synchronize(using: service, merge: FictionalLibrary.merge)
        let peer = fixture.instance("peer")
        let received = try await peer.joinCloud(key: fixture.key, using: service)
        #expect(received.name == text)
    }

    @Test
    func authenticatedMigrationIsAtomicAcrossOpenRestoreAndJoin() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let service = TestTransport()
        let old = Vault<EarlierLibrary>(testDirectory: fixture.root)
        try await old.create(initial: .init(), recoveryKey: fixture.key)
        let sample = Data("Fictional unmodified data".utf8)
        let id = try await old.store(sample)
        try await old.save(.init(blobIDs: [id]))
        let archive = fixture.root.appendingPathComponent("earlier.wisp")
        try await old.backup(to: archive)
        _ = try await old.synchronize(using: service, merge: { local, _ in local })
        await old.lock()

        let previous = try Data(contentsOf: old.files.catalog)
        let object = old.files.object(id)
        let encrypted = try Data(contentsOf: object)
        try encrypted.dropLast().write(to: object)
        let upgraded = Vault<UpgradedLibrary>(testDirectory: fixture.root)
        await #expect(throws: VaultError.damaged) { try await upgraded.recover(key: fixture.key) }
        #expect(try Data(contentsOf: old.files.catalog) == previous)
        try encrypted.write(to: object)
        let target = UpgradedLibrary(schema: 2, blobIDs: [id], label: "Migrated")
        #expect(try await upgraded.recover(key: fixture.key) == target)
        let changed = try Data(contentsOf: upgraded.files.catalog)
        #expect(previous != changed)
        #expect(try Data(contentsOf: object) == encrypted)
        #expect(try await upgraded.unlock() == target)
        #expect(try Data(contentsOf: upgraded.files.catalog) == changed)
        try await upgraded.verifyIntegrity()

        let copy = Vault<UpgradedLibrary>(testDirectory: fixture.root.appendingPathComponent("restored"))
        #expect(try await copy.restore(from: archive, key: fixture.key) == target)
        try await copy.verifyIntegrity()
        #expect(try await copy.read(id) == sample)
        let peer = Vault<UpgradedLibrary>(testDirectory: fixture.root.appendingPathComponent("peer"))
        #expect(try await peer.joinCloud(key: fixture.key, using: service) == target)
        try await peer.verifyIntegrity()
        _ = try await peer.synchronize(using: service, merge: { local, _ in local })
        #expect(await service.attempts == 2)
        #expect(try await peer.read(id) == sample)

        let laterURL = fixture.root.appendingPathComponent("unsupported")
        let later = Vault<EarlierLibrary>(testDirectory: laterURL)
        try await later.create(initial: EarlierLibrary(schema: 99), recoveryKey: fixture.key)
        await later.lock()
        let future = try Data(contentsOf: later.files.catalog)
        let unsupported = Vault<UpgradedLibrary>(testDirectory: laterURL)
        await #expect(throws: VaultError.unsupported) { try await unsupported.recover(key: fixture.key) }
        #expect(try Data(contentsOf: later.files.catalog) == future)
    }

    @Test
    func lockedAccessAndDeviceRecovery() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = fixture.instance()
        let key = fixture.key
        #expect(key != TestVault.newRecoveryKey())
        await #expect(throws: VaultError.locked) { try await store.store(Data()) }
        await #expect(throws: VaultError.recoveryKey) {
            try await store.create(initial: FictionalLibrary(), recoveryKey: "a weak password")
        }
        #expect(!store.exists)
        try await store.create(initial: FictionalLibrary(), recoveryKey: key)
        #expect(await store.verifyRecoveryKey(key.lowercased().replacingOccurrences(of: "-", with: " ")))
        #expect(await !store.verifyRecoveryKey(TestVault.newRecoveryKey()))
        let enclosed = Data("Private fictional file".utf8)
        let id = try await store.store(enclosed)
        let state = FictionalLibrary(blobIDs: [id])
        try await store.save(state)
        try await store.verifyIntegrity()
        await store.lock()
        #expect(await !store.verifyRecoveryKey(key))
        await #expect(throws: VaultError.locked) { try await store.read(id) }
        await #expect(throws: VaultError.locked) { try await store.save(state) }
        #expect(try await store.unlock() == state)
        await store.lock()

        let replacement = fixture.instance()
        await #expect(throws: VaultError.keyUnavailable) { try await replacement.unlock() }
        await #expect(throws: VaultError.recoveryKey) { try await replacement.recover(key: TestVault.newRecoveryKey()) }
        await #expect(throws: VaultError.locked) { try await replacement.read(id) }
        #expect(try await replacement.recover(key: key) == state)
        #expect(try await replacement.read(id) == enclosed)
        await replacement.lock()
    }

    @Test
    func authenticatedContentAndOrder() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = fixture.instance()
        try await store.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let raw = Data("Test duplicate text".utf8)
        let a = try await store.store(raw)
        let b = try await store.store(raw)
        let empty = try await store.store(Data())
        try await store.save(FictionalLibrary(blobIDs: [a, b, empty]))
        #expect(try await store.read(empty).isEmpty)
        let first = store.files.object(a)
        let second = store.files.object(b)
        let bytes = try Data(contentsOf: first)
        #expect(try bytes != Data(contentsOf: second))
        #expect(bytes.range(of: raw) == nil)
        let header = try Data(contentsOf: store.files.catalog)
        #expect(header.range(of: Data(FictionalLibrary().name.utf8)) == nil)
        #expect(header.range(of: Data(fixture.key.utf8)) == nil)
        try bytes.write(to: second)
        await #expect(throws: VaultError.damaged) { try await store.read(b) }
        var tampered = bytes
        tampered[8] ^= 1
        try tampered.write(to: first)
        await #expect(throws: VaultError.damaged) { try await store.read(a) }
        try bytes.dropLast().write(to: first)
        await #expect(throws: VaultError.damaged) { try await store.read(a) }
        try (bytes + Data([0])).write(to: first)
        await #expect(throws: VaultError.damaged) { try await store.verifyIntegrity() }
        try header.prefix(10).write(to: store.files.catalog)
        await #expect(throws: VaultError.damaged) { try await store.unlock() }
    }

    @Test
    func interruptedImportAndCompaction() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = fixture.instance()
        try await store.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let first = try await store.store(Data("A first sample".utf8))
        let firstState = FictionalLibrary(blobIDs: [first])
        try await store.save(firstState)
        let staged = try await store.store(Data("An interrupted sample".utf8))
        let before = await store.storageBytes()
        await #expect(throws: VaultError.damaged) {
            try await store.save(FictionalLibrary(blobIDs: [UUID()]))
        }
        try await store.compact()
        #expect(FileManager.default.fileExists(atPath: store.files.object(staged).path))
        let concurrent = fixture.instance()
        await #expect(throws: VaultError.changed) { try await concurrent.recover(key: fixture.key) }
        await store.lock()
        #expect(try await store.unlock() == firstState)
        try await store.compact()
        #expect(await store.storageBytes() < before)
        #expect(!FileManager.default.fileExists(atPath: store.files.object(staged).path))
        #expect(try await store.read(first) == Data("A first sample".utf8))
        try await store.save(FictionalLibrary())
        try await store.compact()
        #expect(!FileManager.default.fileExists(atPath: store.files.object(first).path))
    }

    @Test
    func damagedPendingObjectsNeverBecomeReferences() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = fixture.instance()
        try await store.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let id = try await store.store(Data([12]))
        let url = store.files.object(id)
        var bytes = try Data(contentsOf: url)
        bytes[bytes.endIndex - 1] ^= 1
        try bytes.write(to: url)
        await #expect(throws: VaultError.damaged) { try await store.save(FictionalLibrary(blobIDs: [id])) }
        #expect(try await store.unlock() == FictionalLibrary())
        #if os(macOS)
        let alias = fixture.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
        #expect(throws: VaultError.damaged) { try FileHandle(vaultReading: alias) }
        await #expect(throws: VaultError.damaged) { try await store.store(file: alias) }
        #endif
    }

    @Test
    func encryptedBackupRoundTripAndRollback() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let source = fixture.instance()
        let target = fixture.instance("other")
        let backup = fixture.root.appendingPathComponent("synthetic.wisp")
        let note = Data("Fictional proof of residence".utf8)
        try await source.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let id = try await source.store(note)
        let state = FictionalLibrary(blobIDs: [id])
        try await source.save(state)
        try await source.backup(to: backup)
        try await source.verifyBackup(at: backup, key: fixture.key)
        await #expect(throws: VaultError.fileExists) { try await source.backup(to: backup) }
        await #expect(throws: VaultError.recoveryKey) {
            try await source.verifyBackup(at: backup, key: TestVault.newRecoveryKey())
        }
        let original = try Data(contentsOf: backup)
        #expect(original.range(of: note) == nil)
        #expect(original.range(of: Data(state.name.utf8)) == nil)
        #expect(original.range(of: Data(fixture.key.utf8)) == nil)
        let corrupt = fixture.root.appendingPathComponent("damaged.wisp")
        for invalid in [Data(original.dropLast()), original + Data([42]), original.dropLast() + Data([original.last! ^ 1])] {
            try invalid.write(to: corrupt)
            await #expect(throws: VaultError.damaged) { try await target.restore(from: corrupt, key: fixture.key) }
            #expect(!target.exists)
        }
        await #expect(throws: VaultError.recoveryKey) {
            try await target.restore(from: backup, key: TestVault.newRecoveryKey())
        }
        #expect(!target.exists)
        #expect(try await target.restore(from: backup, key: fixture.key) == state)
        await #expect(throws: VaultError.alreadyExists) { try await target.restore(from: backup, key: fixture.key) }
        try await target.verifyIntegrity()
        #expect(try await target.read(id) == note)
        await target.lock()
        #expect(try await target.unlock(biometrics: false) == state)
    }

    @Test
    func offlineReaderSelectsOnlyDocumentVersions() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = Vault<RecoveryIndex>(testDirectory: fixture.root)
        try await store.create(initial: RecoveryIndex(schema: 1, documents: [], inboxKey: nil), recoveryKey: fixture.key)
        let original = try await store.store(Data("Original version".utf8))
        let revision = try await store.store(Data("Edited version".utf8))
        let deleted = try await store.store(Data("Deleted sample".utf8))
        let privateKey = Data("Internal key excluded from ZIP".utf8)
        let inbox = try await store.store(privateKey)
        let state = RecoveryIndex(schema: 1, documents: [
            .init(deleted: nil, versions: [
                .init(id: original, filename: "private sample.pdf"),
                .init(id: revision, filename: "private sample edited.pdf")
            ]),
            .init(deleted: Date(), versions: [.init(id: deleted, filename: "sample.custom")])
        ], inboxKey: inbox)
        try await store.save(state)
        let archive = fixture.root.appendingPathComponent("recovery.wisp")
        let output = fixture.root.appendingPathComponent("recovery.zip")
        try await store.backup(to: archive)
        let staging = try store.files.staging()
        let (keys, catalog): (VaultSecrets, VaultCatalog<RecoveryIndex>) = try VaultBackup.verify(
            at: archive, recoveryKey: fixture.key, staging: staging
        )
        let entries = catalog.state.entries()
        #expect(entries.map(\.0) == ["Document 1 version 1.pdf", "Document 1 version 2.pdf", "Deleted 2 version 1.bin"])
        #expect(entries.map(\.1) == [original, revision, deleted])
        try StreamingArchive.export(entries, files: staging, keys: keys, sizes: catalog.sizes, to: output)
        let bytes = try Data(contentsOf: output)
        #expect(bytes.range(of: privateKey) == nil)
        #expect(bytes.range(of: Data("private sample".utf8)) == nil)
    }

    @Test
    func streamedFileAndArchive() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = fixture.instance()
        try await store.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let original = fixture.root.appendingPathComponent("test.bin")
        let raw = Data(repeating: 51, count: 11 * 1_048_576 + 17)
        try raw.write(to: original)
        let (id, hash, count) = try await store.ingest(file: original)
        #expect(hash == SHA256.hash(data: raw))
        #expect(count == raw.count)
        let state = FictionalLibrary(blobIDs: [id])
        try await store.save(state)
        #expect(try await store.read(id) == raw)
        let backup = fixture.root.appendingPathComponent("large.wisp")
        try await store.backup(to: backup)
        let copy = fixture.instance("restored")
        #expect(try await copy.restore(from: backup, key: fixture.key) == state)
        #expect(try await copy.read(id) == raw)
        let transport = TestTransport()
        _ = try await store.synchronize(using: transport, merge: FictionalLibrary.merge)
        let peer = fixture.instance("new-device")
        #expect(try await peer.joinCloud(key: fixture.key, using: transport) == state)
        #expect(try await peer.read(id) == raw)
        let url = copy.files.object(id)
        let bytes = try Data(contentsOf: url)
        let middle = 8 + VaultBlob.chunk + VaultBlob.overhead
        var moved = Data(bytes.prefix(8))
        moved.append(bytes[middle..<(2 * middle - 8)])
        moved.append(bytes[8..<middle])
        moved.append(bytes[(2 * middle - 8)...])
        try moved.write(to: url)
        await #expect(throws: VaultError.damaged) { try await copy.verifyIntegrity() }
    }

    @Test
    func standardArchiveRejectsCollisionsAndDiscardsFailedExports() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = fixture.instance()
        try await store.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let sample = Data("A sample invoice from the test suite".utf8)
        let x = try await store.store(sample)
        let y = try await store.store(Data(repeating: 111, count: VaultBlob.chunk + 11))
        try await store.save(FictionalLibrary(blobIDs: [x, y]))
        let target = fixture.root.appendingPathComponent("Documents.zip")
        let entries = [("Invoice.txt", x), ("invoice.txt", x), ("../../sensitive.txt", y)]
        try await store.exportArchive(entries: entries, to: target)
        let zip = try Data(contentsOf: target)
        #expect(zip.prefix(4) == Data([80, 75, 3, 4]))
        #expect(zip.range(of: Data("../".utf8)) == nil)
        #expect(zip.range(of: Data("Invoice.txt".utf8)) != nil)
        #expect(zip.range(of: Data("invoice (2).txt".utf8)) != nil)
        #expect(zip.range(of: sample) != nil)
        await #expect(throws: VaultError.fileExists) { try await store.exportArchive(entries: entries, to: target) }
        #expect(try Data(contentsOf: target) == zip)
        try Data([1]).write(to: store.files.object(y))
        let failed = fixture.root.appendingPathComponent("Incomplete.zip")
        await #expect(throws: VaultError.damaged) { try await store.exportArchive(entries: entries, to: failed) }
        #expect(!FileManager.default.fileExists(atPath: failed.path))
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
        #expect(!names.contains { $0.hasPrefix(".partial-") })
    }

    @Test
    func unchangedSnapshotsSkipAllAssetTransfers() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let source = fixture.instance()
        let service = TestTransport()
        try await source.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let id = try await source.store(Data([0]))
        try await source.save(FictionalLibrary(blobIDs: [id]))
        _ = try await source.synchronize(using: service, merge: FictionalLibrary.merge)
        await source.lock()
        _ = try await source.unlock()
        _ = try await source.synchronize(using: service, merge: FictionalLibrary.merge)
        #expect(await service.uploads == 2)
        #expect(await service.downloads == 0)
        #expect(await service.attempts == 1)
        let renamed = FictionalLibrary(name: "Sample renamed", blobIDs: [id])
        try await source.save(renamed)
        #expect(try await source.synchronize(using: service, merge: FictionalLibrary.merge) == renamed)
        #expect(await service.uploads == 3)
        #expect(await service.downloads == 0)
        #expect(await service.partCount == 2)
        let peer = fixture.instance("peer")
        #expect(try await peer.joinCloud(key: fixture.key, using: service) == renamed)
        #expect(await service.downloads == 2)
        _ = try await peer.synchronize(using: service, merge: FictionalLibrary.merge)
        #expect(await service.downloads == 2)
        #expect(await service.uploads == 3)
    }

    @Test
    func twoLibrariesPreserveBothReplacementsAfterAnInterruptedPublish() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let a = DocumentVault(testDirectory: fixture.root.appendingPathComponent("A"))
        let b = DocumentVault(testDirectory: fixture.root.appendingPathComponent("B"))
        let server = TestTransport()
        try await a.create(initial: .init(), recoveryKey: fixture.key)
        let initial = Data("Fictional Maple Summit record".utf8)
        let v1 = try await FileIO.version(data: initial, name: "Summit.txt", vault: a)
        let document = Document(title: "Summit record", versions: [v1], pages: ["Maple Summit"], pending: false)
        try await a.save(LibraryState(documents: [document]))
        var left = try await a.synchronize(using: server, merge: LibraryState.merge)
        #expect(await !server.includes(Data("Summit".utf8)))
        await server.changeDuringDownload()
        await #expect(throws: VaultError.changed) { try await b.joinCloud(key: fixture.key, using: server) }
        #expect(!b.exists)
        var right = try await b.joinCloud(key: fixture.key, using: server)
        let dataA = Data("Maple Summit left revision".utf8)
        let dataB = Data("Maple Summit right revision".utf8)
        let v2 = try await FileIO.version(data: dataA, name: "Left.txt", vault: a)
        let v3 = try await FileIO.version(data: dataB, name: "Right.txt", vault: b)
        left.change([document.id]) { $0.append(v2) }
        right.change([document.id]) { $0.append(v3) }
        try await a.save(left)
        try await b.save(right)
        await server.failBeforePublish()
        await #expect(throws: VaultError.cloudUnavailable) {
            try await a.synchronize(using: server, merge: LibraryState.merge)
        }
        await a.lock()
        #expect(try await a.unlock() == left)
        _ = try await b.synchronize(using: server, merge: LibraryState.merge)
        let merged = try await a.synchronize(using: server, merge: LibraryState.merge)
        let peer = try await b.synchronize(using: server, merge: LibraryState.merge)
        for result in [merged, peer] {
            #expect(result.documents.count == 2)
            #expect(Set(result.documents.compactMap(\.current?.id)) == [v2.id, v3.id])
            #expect(result.documents.allSatisfy { $0.needsReview && $0.versions.first == v1 })
        }
        for vault in [a, b] {
            #expect(try await vault.read(v1.id) == initial)
            #expect(try await vault.read(v2.id) == dataA)
            #expect(try await vault.read(v3.id) == dataB)
            try await vault.verifyIntegrity()
            await vault.lock()
        }
        #expect(await !server.includes(Data("Summit".utf8)))
    }

    @Test
    func interruptedCloudPublication() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let source = fixture.instance()
        let service = TestTransport()
        try await source.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let id = try await source.store(Data([42]))
        let first = FictionalLibrary(blobIDs: [id])
        try await source.save(first)
        await service.failBeforePublish()
        await #expect(throws: VaultError.cloudUnavailable) {
            try await source.synchronize(using: service, merge: FictionalLibrary.merge)
        }
        #expect(await service.uploads == 2)
        await source.lock()
        #expect(try await source.unlock() == first)
        #expect(try await source.synchronize(using: service, merge: FictionalLibrary.merge) == first)
        #expect(await service.attempts == 2)
        #expect(await service.uploads == 3)
        #expect(await service.partCount == 2)
        let otherID = try await source.store(Data([43]))
        let second = FictionalLibrary(blobIDs: [id, otherID])
        try await source.save(second)
        await service.loseResponse()
        await #expect(throws: VaultError.cloudUnavailable) {
            try await source.synchronize(using: service, merge: FictionalLibrary.merge)
        }
        #expect(await service.partCount == 4)
        await service.failCleanup()
        #expect(try await source.synchronize(using: service, merge: FictionalLibrary.merge) == second)
        #expect(await service.partCount == 5)
        #expect(try await source.synchronize(using: service, merge: FictionalLibrary.merge) == second)
        #expect(await service.partCount == 3)
        let peer = fixture.instance("other")
        #expect(try await peer.joinCloud(key: fixture.key, using: service) == second)
        #expect(try await peer.read(id) == Data([42]))
        #expect(try await peer.read(otherID) == Data([43]))
    }

    @Test
    func lockDuringSyncRejectsLateResults() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let store = fixture.instance()
        try await store.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let service = TestTransport()
        let paused = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        await service.pauseNextRead {
            paused.continuation.finish()
            for await _ in release.stream { }
        }
        let operation = Task { try await store.synchronize(using: service, merge: FictionalLibrary.merge) }
        for await _ in paused.stream { }
        await store.lock()
        release.continuation.finish()
        await #expect(throws: VaultError.locked) { try await operation.value }
        #expect(await service.uploads == 0)
        #expect(try await store.unlock() == FictionalLibrary())
    }

    @Test
    func privateSyncConflictOfflineAndJoin() async throws {
        let fixture = TemporaryVault()
        defer { fixture.cleanup() }
        let a = fixture.instance()
        let b = fixture.instance("other")
        let service = TestTransport()
        let raw = Data("Fictional cloud payload".utf8)
        try await a.create(initial: FictionalLibrary(), recoveryKey: fixture.key)
        let x = try await a.store(raw)
        let first = FictionalLibrary(blobIDs: [x])
        try await a.save(first)
        await #expect(throws: VaultError.cloudDisabled) { try await a.synchronize(merge: FictionalLibrary.merge) }
        await service.disconnect(true)
        await #expect(throws: VaultError.cloudUnavailable) {
            try await a.synchronize(using: service, merge: FictionalLibrary.merge)
        }
        #expect(try await a.read(x) == raw)
        await service.disconnect(false)
        await service.conflictOnce()
        #expect(try await a.synchronize(using: service, merge: FictionalLibrary.merge) == first)
        #expect(await service.attempts == 2)
        #expect(await service.partCount == 2)
        #expect(await !service.includes(raw))
        #expect(await !service.includes(Data(first.name.utf8)))
        await #expect(throws: VaultError.recoveryKey) {
            try await b.joinCloud(key: TestVault.newRecoveryKey(), using: service)
        }
        await service.damageNextPayload()
        await #expect(throws: VaultError.damaged) { try await b.joinCloud(key: fixture.key, using: service) }
        #expect(!b.exists)
        #expect(try await b.joinCloud(key: fixture.key, using: service) == first)
        #expect(try await b.read(x) == raw)
        let y = try await a.store(Data([2]))
        let z = try await b.store(Data([3]))
        try await a.save(FictionalLibrary(blobIDs: [x, y]))
        try await b.save(FictionalLibrary(blobIDs: [x, z]))
        _ = try await a.synchronize(using: service, merge: FictionalLibrary.merge)
        let union = FictionalLibrary(blobIDs: [x, y, z])
        #expect(try await b.synchronize(using: service, merge: FictionalLibrary.merge) == union)
        #expect(try await a.synchronize(using: service, merge: FictionalLibrary.merge) == union)
        #expect(try await a.read(z) == Data([3]))
        #expect(try await b.read(y) == Data([2]))
        #expect(await service.partCount == 4)
        let count = await service.attempts
        _ = try await a.synchronize(using: service, merge: FictionalLibrary.merge)
        _ = try await b.synchronize(using: service, merge: FictionalLibrary.merge)
        #expect(await service.attempts == count)
        let unrelated = fixture.instance("unrelated")
        try await unrelated.create(initial: FictionalLibrary(), recoveryKey: TestVault.newRecoveryKey())
        await #expect(throws: VaultError.cloudDifferent) {
            try await unrelated.synchronize(using: service, merge: FictionalLibrary.merge)
        }
        await service.changeOwner()
        await #expect(throws: VaultError.cloudAccount) {
            try await b.synchronize(using: service, merge: FictionalLibrary.merge)
        }
    }
}
#endif
