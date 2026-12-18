import Foundation
import CryptoKit
import Compression

/// The inventory covers every file needed by all versions, previews and deleted items.
protocol VaultState: Codable, Sendable {
    var schema: Int { get }
    var blobIDs: Set<UUID> { get }
    /// Validate the state and return the current schema. A migration must retain every object.
    func checked() throws -> Self
}

extension VaultState {
    var schema: Int { 1 }
    func checked() throws -> Self { self }
}

struct VaultCatalog<State: VaultState>: Codable, Sendable {
    let revision: UUID
    let sizes: [UUID: UInt64]
    let state: State
    let migratedFrom: UUID?

    private enum CodingKeys: CodingKey { case revision, sizes, state }

    init(state: State, sizes: [UUID: UInt64]) throws {
        let checked = try state.checked()
        guard checked.blobIDs == Set(sizes.keys) else { throw VaultError.damaged }
        self.revision = UUID()
        self.sizes = sizes
        self.state = checked
        self.migratedFrom = nil
    }

    /// Only decode inside an authenticated envelope. Compare the inventory on both sides of a
    /// migration and retain the source revision for cloud reconciliation, never for re-encoding.
    init(from decoder: Decoder) throws {
        let encoded = try decoder.container(keyedBy: CodingKeys.self)
        let original = try encoded.decode(UUID.self, forKey: .revision)
        let prior = try encoded.decode(State.self, forKey: .state)
        sizes = try encoded.decode([UUID: UInt64].self, forKey: .sizes)
        let ids = Set(sizes.keys)
        guard prior.blobIDs == ids, sizes.values.allSatisfy({ $0 >= 36 && $0 <= Int.max }) else {
            throw VaultError.damaged
        }
        do { state = try prior.checked() }
        catch { throw VaultError.unsupported }
        guard state.schema >= prior.schema, state.blobIDs == ids else { throw VaultError.unsupported }
        migratedFrom = state.schema == prior.schema ? nil : original
        revision = migratedFrom == nil ? original : UUID()
    }
}

struct VaultHeader: Codable, Equatable, Sendable {
    let version: UInt8
    let id: UUID
    let wrappedKey: Data
}

struct VaultEnvelope: Codable, Sendable {
    static let maxSize: UInt64 = 512 * 1_024 * 1_024
    let header: VaultHeader
    let ciphertext: Data

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maxSize, let envelope = try? PropertyListDecoder().decode(Self.self, from: data),
              envelope.header.wrappedKey.count == 60 else { throw VaultError.damaged }
        guard envelope.header.version == 1 else { throw VaultError.unsupported }
        return envelope
    }

    static func load(_ files: VaultFiles) throws -> Self {
        try decode(VaultFiles.read(files.catalog, limit: maxSize))
    }
}

/// Apply lossless compression to larger metadata snapshots when it saves at least an eighth.
/// Only authenticated payloads reach the decoder. Original document bytes are never recompressed.
enum VaultMetadata {
    private static let marker = Data("WISPLZ4\n".utf8)

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let coder = PropertyListEncoder()
        coder.outputFormat = .binary
        let plain = try coder.encode(value)
        guard plain.count <= VaultEnvelope.maxSize else { throw VaultError.noSpace }
        guard plain.count >= 65_536 else { return plain }
        let limit = plain.count - plain.count / 8
        var compressed = Data(count: limit + 16)
        let written = compressed.withUnsafeMutableBytes { destination in
            plain.withUnsafeBytes { source in
                guard let output = destination.bindMemory(to: UInt8.self).baseAddress,
                      let input = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(output.advanced(by: 16), limit, input, source.count, nil, COMPRESSION_LZ4)
            }
        }
        guard written > 0 else { return plain }
        compressed.replaceSubrange(0..<16, with: marker + UInt64(plain.count).vaultBytes)
        compressed.count = written + 16
        return compressed
    }

    static func decode<T: Decodable>(_ type: T.Type, from bytes: Data) throws -> T {
        let plain: Data
        if bytes.starts(with: marker) {
            guard bytes.count > 16 else { throw VaultError.damaged }
            let length = try UInt64(vaultBytes: Data(bytes.dropFirst(8).prefix(8)))
            guard length >= bytes.count, length <= VaultEnvelope.maxSize else { throw VaultError.damaged }
            // The extra byte detects a stream larger than the authenticated declared size.
            var decoded = Data(count: Int(length) + 1)
            let written = decoded.withUnsafeMutableBytes { destination in
                bytes.withUnsafeBytes { source in
                    guard let output = destination.bindMemory(to: UInt8.self).baseAddress,
                          let input = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(output, destination.count, input.advanced(by: 16),
                                                     source.count - 16, nil, COMPRESSION_LZ4)
                }
            }
            guard written == length else { throw VaultError.damaged }
            decoded.count = written
            plain = decoded
        } else {
            plain = bytes
        }
        do { return try PropertyListDecoder().decode(type, from: plain) }
        catch let error as VaultError { throw error }
        catch { throw VaultError.damaged }
    }
}

struct VaultSecrets: Sendable {
    let header: VaultHeader
    let master: SymmetricKey

    static func newRecoveryKey() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { raw in
            let bytes = raw.map { String(format: "%02X", $0) }
            return stride(from: 0, to: bytes.count, by: 4)
                .map { bytes[$0..<($0 + 4)].joined() }.joined(separator: "-")
        }
    }

    static func normalizedRecoveryKey(_ key: String) -> String {
        key.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
    }

    private static func wrappingKey(_ key: String, id: UUID) throws -> SymmetricKey {
        let raw = Array(normalizedRecoveryKey(key).utf8)
        guard raw.count == 64 else { throw VaultError.recoveryKey }
        var bytes = Data()
        for offset in stride(from: 0, to: raw.count, by: 2) {
            let pair = raw[offset..<(offset + 2)]
            guard pair.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  let value = UInt8(String(decoding: pair, as: UTF8.self), radix: 16) else {
                throw VaultError.recoveryKey
            }
            bytes.append(value)
        }
        return derive(SymmetricKey(data: bytes), id: id, purpose: "recovery")
    }

    static func create(recovery: String) throws -> Self {
        let id = UUID()
        let master = SymmetricKey(size: .bits256)
        let wrappingKey = try wrappingKey(recovery, id: id)
        let wrapped = try master.withUnsafeBytes { bytes in
            try seal(Data(bytes), key: wrappingKey, context: Data(id.uuidString.utf8))
        }
        let header = VaultHeader(version: 1, id: id, wrappedKey: wrapped)
        guard try recover(header, key: recovery).master == master else { throw VaultError.recoveryKey }
        return Self(header: header, master: master)
    }

    static func recover(_ header: VaultHeader, key: String) throws -> Self {
        let wrapping = try wrappingKey(key, id: header.id)
        guard let data = try? open(header.wrappedKey, key: wrapping, context: Data(header.id.uuidString.utf8)),
              data.count == 32 else { throw VaultError.recoveryKey }
        return Self(header: header, master: SymmetricKey(data: data))
    }

    private static func derive(_ master: SymmetricKey, id: UUID, purpose: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: master, salt: Data(id.uuidString.utf8),
                               info: Data("Wisp/v1/\(purpose)".utf8), outputByteCount: 32)
    }

    func derive(_ purpose: String) -> SymmetricKey {
        Self.derive(master, id: header.id, purpose: purpose)
    }

    static func seal(_ bytes: Data, key: SymmetricKey, context: Data) throws -> Data {
        guard let result = try AES.GCM.seal(bytes, using: key, authenticating: context).combined else {
            throw VaultError.damaged
        }
        return result
    }

    static func open(_ bytes: Data, key: SymmetricKey, context: Data) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key, authenticating: context)
        } catch { throw VaultError.damaged }
    }

    func encode<State>(_ catalog: VaultCatalog<State>) throws -> Data {
        let raw = try VaultMetadata.encode(catalog)
        let encrypted = try Self.seal(raw, key: derive("catalog"), context: header.wrappedKey)
        let data = try PropertyListEncoder().encode(VaultEnvelope(header: header, ciphertext: encrypted))
        guard data.count <= VaultEnvelope.maxSize else { throw VaultError.noSpace }
        return data
    }

    func decode<State>(_ envelope: VaultEnvelope) throws -> VaultCatalog<State> {
        guard envelope.header == header else { throw VaultError.damaged }
        let bytes = try Self.open(envelope.ciphertext, key: derive("catalog"), context: header.wrappedKey)
        return try VaultMetadata.decode(VaultCatalog<State>.self, from: bytes)
    }
}

/// Each file has its own key. Include the plaintext length and chunk position in every authentication tag.
enum VaultBlob {
    static let chunk = 1_048_576
    static let overhead = 28

    static func encodedSize(_ size: UInt64) throws -> UInt64 {
        guard size <= Int.max else { throw VaultError.damaged }
        let chunks = max(1, (size + UInt64(chunk) - 1) / UInt64(chunk))
        let result = 8 + size + chunks * UInt64(overhead)
        guard result <= Int.max else { throw VaultError.damaged }
        return result
    }

    static func write(to url: URL, id: UUID, secrets: VaultSecrets, size: UInt64,
                      read: (Int) throws -> Data) throws -> UInt64 {
        let total = try encodedSize(size)
        // Capacity queries can trigger cache accounting. Small writes use the same ENOSPC path
        // without adding an expensive capacity query to every thumbnail or tiny attachment.
        if total > chunk { try VaultFiles.availableSpace(for: url, needed: total) }
        let key = secrets.derive("file/" + id.uuidString)
        try VaultFiles.write(url) { file in
            try file.write(contentsOf: size.vaultBytes)
            var offset: UInt64 = 0
            repeat {
                try Task.checkCancellation()
                let count = Int(min(UInt64(chunk), size - offset))
                let clear = try read(count)
                guard clear.count == count else { throw VaultError.storage }
                let box = try VaultSecrets.seal(clear, key: key, context: size.vaultBytes + offset.vaultBytes)
                try file.write(contentsOf: box)
                offset += UInt64(count)
            } while offset < size
        }
        return total
    }

    static func process(id: UUID, secrets: VaultSecrets, encodedLength: UInt64,
                        read: (Int) throws -> Data, receive: (Data) throws -> Void) throws {
        let size = try UInt64(vaultBytes: read(8))
        guard try encodedSize(size) == encodedLength else { throw VaultError.damaged }
        let key = secrets.derive("file/" + id.uuidString)
        var offset: UInt64 = 0
        repeat {
            try Task.checkCancellation()
            let count = Int(min(UInt64(chunk), size - offset))
            let encrypted = try read(count + overhead)
            let clear = try VaultSecrets.open(encrypted, key: key, context: size.vaultBytes + offset.vaultBytes)
            guard clear.count == count else { throw VaultError.damaged }
            try receive(clear)
            offset += UInt64(count)
        } while offset < size
    }

    static func read(_ url: URL, id: UUID, secrets: VaultSecrets, expected: UInt64,
                     receive: (Data) throws -> Void = { _ in }) throws {
        guard try VaultFiles.length(url) == expected else { throw VaultError.damaged }
        let file = try FileHandle(vaultReading: url)
        defer { try? file.close() }
        try process(id: id, secrets: secrets, encodedLength: expected, read: file.vaultRead, receive: receive)
        try file.vaultRequireEnd()
    }
}
