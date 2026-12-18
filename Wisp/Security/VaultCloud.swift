import Foundation
import CryptoKit

/// Cloud transport carries opaque ciphertext only. Both transports and vault accept a changed
/// server tag as a retryable conflict. A missing server head is never a replacement for an existing one.
struct VaultRemoteHead: Sendable {
    let data: Data
    let tag: String
}

protocol VaultTransport: Sendable {
    func account() async throws -> String
    func head() async throws -> VaultRemoteHead?
    func publish(_ bytes: Data, replacing tag: String?) async throws
    func fetch(_ name: String) async throws -> Data
    func insert(_ bytes: Data, name: String) async throws
    func retire(_ names: [String]) async throws
}

private struct CloudPointer: Codable {
    let header: VaultHeader
    let encrypted: Data

    struct Location: Codable {
        let id: UUID
        let bytes: Int
    }

    init(id: UUID, bytes: Int, keys: VaultSecrets) throws {
        header = keys.header
        let raw = try PropertyListEncoder().encode(Location(id: id, bytes: bytes))
        encrypted = try VaultSecrets.seal(raw, key: keys.derive("cloud-pointer"), context: header.wrappedKey)
    }

    func location(_ keys: VaultSecrets) throws -> Location {
        guard header == keys.header else { throw VaultError.cloudDifferent }
        let raw = try VaultSecrets.open(encrypted, key: keys.derive("cloud-pointer"), context: header.wrappedKey)
        let location = try PropertyListDecoder().decode(Location.self, from: raw)
        guard location.bytes >= 28, location.bytes <= VaultEnvelope.maxSize else { throw VaultError.damaged }
        return location
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count < 4096, let pointer = try? PropertyListDecoder().decode(Self.self, from: data),
              pointer.header.version == 1, pointer.header.wrappedKey.count == 60 else { throw VaultError.damaged }
        return pointer
    }
}

private struct CloudDirectory<State: VaultState>: Codable {
    let catalog: VaultCatalog<State>
    // Transfer IDs are never reused after removal, even when restoring an older offline version.
    let transfers: [UUID: UUID]

    func encode(_ keys: VaultSecrets) throws -> Data {
        let plain = try VaultMetadata.encode(self)
        guard plain.count <= VaultEnvelope.maxSize - 28 else { throw VaultError.noSpace }
        return try VaultSecrets.seal(plain, key: keys.derive("cloud-index"),
                                     context: Data(catalog.revision.uuidString.utf8))
    }

    static func decode(_ bytes: Data, keys: VaultSecrets, id: UUID) throws -> Self {
        let plain = try VaultSecrets.open(bytes, key: keys.derive("cloud-index"), context: Data(id.uuidString.utf8))
        let directory = try VaultMetadata.decode(Self.self, from: plain)
        guard (directory.catalog.migratedFrom ?? directory.catalog.revision) == id,
              Set(directory.catalog.sizes.keys) == Set(directory.transfers.keys),
              Set(directory.transfers.values).count == directory.transfers.count else {
            throw VaultError.damaged
        }
        return directory
    }
}

private struct CloudCheckpoint: Codable {
    let account: String
    let local: UUID?
    let remote: UUID?
    var retired: [String] = []
    var pending: Upload?
    var inventory: Inventory?

    /// Caching transfer IDs and lengths avoids downloading the entire remote directory for a local edit.
    /// No document metadata is duplicated in this checkpoint.
    struct Inventory: Codable {
        let transfers: [UUID: UUID]
        let sizes: [UUID: UInt64]
    }

    /// Persist before sending a part. Only an accepted newer head can make an abandoned part removable.
    struct Upload: Codable {
        struct File: Codable {
            let transfer: UUID
            let bytes: UInt64
            let uploaded: Bool

            var names: [String] { CloudParts.names(transfer, bytes: Int(bytes)) }
        }

        let local: UUID
        let baseTag: String?
        var files: [UUID: File] = [:]
        var index: [String] = []
        var superseded: [String] = []
    }

    static func load(_ files: VaultFiles, _ keys: VaultSecrets) throws -> Self? {
        guard FileManager.default.fileExists(atPath: files.checkpoint.path) else { return nil }
        let bytes = try VaultFiles.read(files.checkpoint, limit: VaultEnvelope.maxSize)
        let data = try VaultSecrets.open(bytes, key: keys.derive("cloud-checkpoint"), context: keys.header.wrappedKey)
        return try PropertyListDecoder().decode(Self.self, from: data)
    }

    func save(_ files: VaultFiles, _ keys: VaultSecrets) throws {
        let data = try PropertyListEncoder().encode(self)
        let bytes = try VaultSecrets.seal(data, key: keys.derive("cloud-checkpoint"), context: keys.header.wrappedKey)
        try VaultFiles.write(bytes, to: files.checkpoint, replacing: true)
    }
}

private enum CloudParts {
    static let size = 8 * 1_024 * 1_024

    static func name(_ transfer: UUID, _ part: Int) -> String {
        "v1-" + transfer.uuidString + "-" + String(part)
    }

    static func names(_ transfer: UUID, bytes: Int) -> [String] {
        (0...((bytes - 1) / size)).map { name(transfer, $0) }
    }
}

extension Vault {
    func cloudTransport() throws -> any VaultTransport {
        #if WISP_CLOUD
        guard !isFixture else { throw VaultError.cloudDisabled }
        return PrivateCloud()
        #else
        throw VaultError.cloudDisabled
        #endif
    }

    func synchronize(merge: @Sendable (State, State) throws -> State) async throws -> State {
        try await synchronize(using: cloudTransport(), merge: merge)
    }

    /// A failed attempt leaves the locally committed revision available for a future sync.
    func synchronize(using client: any VaultTransport,
                     merge: @Sendable (State, State) throws -> State) async throws -> State {
        guard !syncing else { throw VaultError.changed }
        syncing = true
        defer { syncing = false }
        let token = session
        for attempt in 0...2 {
            do {
                try checkSession(token)
                return try await exchange(client, token: token, merge: merge)
            } catch VaultError.changed where attempt < 2 {
                try await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
            } catch { throw VaultError.safe(error) }
        }
        throw VaultError.changed
    }

    private func active(_ token: UUID, revision: UUID?) throws {
        try checkSession(token)
        if let revision, current?.revision != revision { throw VaultError.changed }
    }

    func downloadVault(from client: any VaultTransport, key: String, into staged: VaultFiles,
                       session token: UUID) async throws -> (VaultSecrets, VaultCatalog<State>) {
        let account = try await client.account()
        guard let head = try await client.head() else { throw VaultError.cloudEmpty }
        try checkSession(token)
        let pointer = try CloudPointer.decode(head.data)
        let keys = try VaultSecrets.recover(pointer.header, key: key)
        let location = try pointer.location(keys)
        let directory = try await directory(client, keys: keys, location: location, session: token, revision: nil)
        let catalog = directory.catalog
        for (id, size) in catalog.sizes {
            guard let transfer = directory.transfers[id] else { throw VaultError.damaged }
            try await receive(client, keys: keys, destination: staged, id: id, size: size, transfer: transfer,
                              session: token, revision: nil)
        }
        // A long join can span another device publishing or deleting the library.
        guard try await client.head()?.tag == head.tag else { throw VaultError.changed }
        guard try await client.account() == account else { throw VaultError.cloudAccount }
        try checkSession(token)
        try VaultFiles.write(keys.encode(catalog), to: staged.catalog)
        let inventory = CloudCheckpoint.Inventory(transfers: directory.transfers, sizes: catalog.sizes)
        try CloudCheckpoint(account: account, local: location.id, remote: location.id, inventory: inventory)
            .save(staged, keys)
        return (keys, catalog)
    }

    private func directory(_ client: any VaultTransport, keys: VaultSecrets, location: CloudPointer.Location,
                           session token: UUID, revision: UUID?) async throws -> CloudDirectory<State> {
        var bytes = Data()
        for name in CloudParts.names(location.id, bytes: location.bytes) {
            let part = try await client.fetch(name)
            try active(token, revision: revision)
            guard part.count == min(CloudParts.size, location.bytes - bytes.count) else { throw VaultError.damaged }
            bytes.append(part)
        }
        return try CloudDirectory.decode(bytes, keys: keys, id: location.id)
    }

    private func receive(_ client: any VaultTransport, keys: VaultSecrets, destination: VaultFiles,
                         id: UUID, size: UInt64, transfer: UUID, session token: UUID, revision: UUID?) async throws {
        let output = destination.object(id)
        if FileManager.default.fileExists(atPath: output.path) {
            try VaultBlob.read(output, id: id, secrets: keys, expected: size)
            return
        }
        try VaultFiles.availableSpace(for: output, needed: size)
        let temp = destination.objects.appendingPathComponent(".partial-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        try VaultFiles.write(Data(), to: temp)
        let file = try FileHandle(forWritingTo: temp)
        defer { try? file.close() }
        var offset = 0
        while offset < Int(size) {
            let part = try await client.fetch(CloudParts.name(transfer, offset / CloudParts.size))
            try active(token, revision: revision)
            guard part.count == min(CloudParts.size, Int(size) - offset) else { throw VaultError.damaged }
            try file.write(contentsOf: part)
            offset += part.count
        }
        try file.synchronize()
        try file.close()
        try VaultBlob.read(temp, id: id, secrets: keys, expected: size)
        try VaultFiles.publish(temp, at: output)
    }

    private func transmit(_ client: any VaultTransport, keys: VaultSecrets, id: UUID, size: UInt64,
                          transfer: UUID, session token: UUID, revision: UUID) async throws {
        let url = files.object(id)
        try VaultBlob.read(url, id: id, secrets: keys, expected: size)
        let file = try FileHandle(vaultReading: url)
        defer { try? file.close() }
        var offset = 0
        while offset < Int(size) {
            let bytes = try file.vaultRead(min(CloudParts.size, Int(size) - offset))
            try await client.insert(bytes, name: CloudParts.name(transfer, offset / CloudParts.size))
            try active(token, revision: revision)
            offset += bytes.count
        }
        try file.vaultRequireEnd()
    }

    private func exchange(_ client: any VaultTransport, token: UUID,
                          merge: @Sendable (State, State) throws -> State) async throws -> State {
        let (keys, local) = try unlocked()
        try files.checkObjectsDirectory()
        let checkpoint = try CloudCheckpoint.load(files, keys)
        let user = try await client.account()
        try active(token, revision: local.revision)
        if let checkpoint, user != checkpoint.account { throw VaultError.cloudAccount }

        let head = try await client.head()
        try active(token, revision: local.revision)
        guard head != nil || checkpoint?.remote == nil else { throw VaultError.cloudEmpty }
        let pointer = try head.map { try CloudPointer.decode($0.data).location(keys) }
        if let checkpoint, checkpoint.pending == nil, local.revision == checkpoint.local, pointer?.id == checkpoint.remote {
            if !checkpoint.retired.isEmpty { try await collect(client, checkpoint: checkpoint, keys: keys, token: token) }
            return local.state
        }

        let remote: CloudCheckpoint.Inventory?
        let merged: State
        var needsMigration = false
        if let pointer, let checkpoint, pointer.id == checkpoint.remote, let inventory = checkpoint.inventory {
            // This authenticated remote snapshot was already reconciled into the local library.
            remote = inventory
            merged = local.state
        } else if let pointer {
            let incoming = try await directory(client, keys: keys, location: pointer, session: token, revision: local.revision)
            needsMigration = incoming.catalog.migratedFrom != nil
            remote = .init(transfers: incoming.transfers, sizes: incoming.catalog.sizes)
            merged = try merge(local.state, incoming.catalog.state)
        } else {
            remote = nil
            merged = local.state
        }
        let receivingOnly = !needsMigration && checkpoint?.pending == nil && checkpoint?.local == local.revision && pointer != nil
        var plan = CloudCheckpoint.Upload(local: local.revision, baseTag: head?.tag)
        var obsolete = Set(checkpoint?.retired ?? [])
        if let pending = checkpoint?.pending {
            obsolete.formUnion(pending.index)
            obsolete.formUnion(pending.superseded)
            for file in pending.files.values { obsolete.formUnion(file.names) }
            // A timed-out publish can have succeeded. Never retire a record named by the live directory.
            if let pointer, let remote {
                obsolete.subtract(CloudParts.names(pointer.id, bytes: pointer.bytes))
                for (id, transfer) in remote.transfers {
                    if let size = remote.sizes[id] {
                        obsolete.subtract(CloudParts.names(transfer, bytes: Int(size)))
                    }
                }
            }
        }
        var transfers = [UUID: UUID]()
        var sizes = [UUID: UInt64]()
        for id in merged.blobIDs {
            if let remote, let transfer = remote.transfers[id], let size = remote.sizes[id] {
                if let existingSize = local.sizes[id] {
                    guard existingSize == size else { throw VaultError.damaged }
                } else {
                    try await receive(client, keys: keys, destination: files, id: id, size: size,
                                      transfer: transfer, session: token, revision: local.revision)
                }
                sizes[id] = size
                transfers[id] = transfer
            } else if let size = local.sizes[id] {
                sizes[id] = size
                guard !receivingOnly else { continue }
                if let previous = checkpoint?.pending, previous.local == local.revision,
                   previous.baseTag == head?.tag, let file = previous.files[id], file.bytes == size {
                    plan.files[id] = file
                    obsolete.subtract(file.names)
                } else {
                    plan.files[id] = .init(transfer: UUID(), bytes: size, uploaded: false)
                }
                transfers[id] = plan.files[id]?.transfer
            } else { throw VaultError.damaged }
        }

        let result = try VaultCatalog(state: merged, sizes: sizes)
        var progress: CloudCheckpoint
        if let checkpoint, let pointer, receivingOnly {
            guard try await client.account() == user else { throw VaultError.cloudAccount }
            try active(token, revision: local.revision)
            // The other device alone changed. Record the merge locally without echoing a new cloud revision.
            progress = CloudCheckpoint(account: user, local: result.revision, remote: pointer.id,
                                       retired: checkpoint.retired, inventory: remote)
        } else {
            let index = try CloudDirectory(catalog: result, transfers: transfers).encode(keys)
            plan.index = CloudParts.names(result.revision, bytes: index.count)
            if let pointer, let remote {
                plan.superseded = CloudParts.names(pointer.id, bytes: pointer.bytes)
                for (id, transfer) in remote.transfers where transfers[id] == nil {
                    if let size = remote.sizes[id] {
                        plan.superseded += CloudParts.names(transfer, bytes: Int(size))
                    }
                }
            }
            var journal = CloudCheckpoint(account: user, local: checkpoint?.local, remote: checkpoint?.remote,
                                          retired: Array(obsolete), pending: plan, inventory: checkpoint?.inventory)
            try journal.save(files, keys)
            var completed = 0
            for (id, file) in plan.files where !file.uploaded {
                try await transmit(client, keys: keys, id: id, size: file.bytes,
                                   transfer: file.transfer, session: token, revision: local.revision)
                journal.pending?.files[id] = .init(transfer: file.transfer, bytes: file.bytes, uploaded: true)
                completed += 1
                if completed % 16 == 0 || file.bytes > CloudParts.size {
                    try journal.save(files, keys)
                }
            }
            if completed > 0 { try journal.save(files, keys) }
            for offset in stride(from: 0, to: index.count, by: CloudParts.size) {
                let chunk = index.subdata(in: offset..<min(index.count, offset + CloudParts.size))
                try await client.insert(chunk, name: CloudParts.name(result.revision, offset / CloudParts.size))
                try active(token, revision: local.revision)
            }
            let ticket = try CloudPointer(id: result.revision, bytes: index.count, keys: keys)
            let bytes = try PropertyListEncoder().encode(ticket)
            guard try await client.account() == user else { throw VaultError.cloudAccount }
            try active(token, revision: local.revision)
            try await client.publish(bytes, replacing: head?.tag)
            try active(token, revision: local.revision)

            let retired = Array(obsolete) + plan.superseded
            progress = CloudCheckpoint(account: user, local: result.revision, remote: result.revision, retired: retired,
                                       inventory: .init(transfers: transfers, sizes: sizes))
        }
        try active(token, revision: local.revision)
        try VaultFiles.write(keys.encode(result), to: files.catalog, replacing: true)
        current = result
        // If the auxiliary checkpoint cannot be written the next sync will safely merge again.
        if (try? progress.save(files, keys)) != nil, !progress.retired.isEmpty {
            try await collect(client, checkpoint: progress, keys: keys, token: token)
        }
        return result.state
    }

    private func collect(_ client: any VaultTransport, checkpoint: CloudCheckpoint,
                         keys: VaultSecrets, token: UUID) async throws {
        do {
            try active(token, revision: checkpoint.local)
            guard try await client.account() == checkpoint.account else { throw VaultError.cloudAccount }
            try active(token, revision: checkpoint.local)
            try await client.retire(checkpoint.retired)
            try active(token, revision: checkpoint.local)
            var complete = checkpoint
            complete.retired = []
            try complete.save(files, keys)
        } catch {
            // The checkpoint retains pending cleanup. Even a cancelled task must report a committed
            // revision to its caller if this session is still active.
            guard session == token else { throw VaultError.locked }
            guard current?.revision == checkpoint.local else { throw VaultError.changed }
        }
    }
}
