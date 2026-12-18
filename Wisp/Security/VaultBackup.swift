import CryptoKit
import Foundation

/// Backups contain the same sealed files as the vault. A separate MAC authenticates the entire stream.
enum VaultBackup {
    private static let magic = Data("WISPB01\n".utf8)

    static func write<State>(to url: URL, files: VaultFiles, secrets: VaultSecrets,
                             catalog: VaultCatalog<State>) throws {
        let encoded = try secrets.encode(catalog)
        var mac = HMAC<SHA256>(key: secrets.derive("backup"))
        var needed = UInt64(encoded.count + 56)
        for size in catalog.sizes.values {
            guard UInt64.max - needed > size + 44 else { throw VaultError.noSpace }
            needed += size + 44
        }
        try VaultFiles.availableSpace(for: url, needed: needed)
        try VaultFiles.write(url) { output in
            func append(_ bytes: Data) throws {
                mac.update(data: bytes)
                try output.write(contentsOf: bytes)
            }

            try append(magic)
            try append(UInt64(encoded.count).vaultBytes)
            try append(encoded)
            try append(UInt64(catalog.sizes.count).vaultBytes)
            for (id, length) in catalog.sizes {
                try append(Data(id.uuidString.utf8))
                try append(length.vaultBytes)
                let input = try FileHandle(vaultReading: files.object(id))
                defer { try? input.close() }
                try VaultBlob.process(id: id, secrets: secrets, encodedLength: length) { count in
                    let bytes = try input.vaultRead(count)
                    try append(bytes)
                    return bytes
                } receive: { _ in }
                try input.vaultRequireEnd()
            }
            try output.write(contentsOf: Data(mac.finalize()))
        }
    }

    /// Only a private staging directory can receive restored files. The caller publishes after this returns.
    static func verify<State>(at url: URL, recoveryKey: String,
                              staging: VaultFiles? = nil) throws -> (VaultSecrets, VaultCatalog<State>) {
        let length = try VaultFiles.length(url)
        let input = try FileHandle(vaultReading: url)
        defer { try? input.close() }
        guard length >= 56, try input.vaultRead(8) == magic else { throw VaultError.damaged }
        let catalogSize = try UInt64(vaultBytes: input.vaultRead(8))
        guard catalogSize <= VaultEnvelope.maxSize, catalogSize <= length - 56 else { throw VaultError.damaged }
        let encoded = try input.vaultRead(Int(catalogSize))
        let envelope = try VaultEnvelope.decode(encoded)
        let secrets = try VaultSecrets.recover(envelope.header, key: recoveryKey)
        let catalog: VaultCatalog<State> = try secrets.decode(envelope)
        var mac = HMAC<SHA256>(key: secrets.derive("backup"))
        mac.update(data: magic)
        mac.update(data: catalogSize.vaultBytes)
        mac.update(data: encoded)
        func read(_ count: Int) throws -> Data {
            let data = try input.vaultRead(count)
            mac.update(data: data)
            return data
        }
        var pending = catalog.sizes
        guard try UInt64(vaultBytes: read(8)) == pending.count else { throw VaultError.damaged }
        if let staging { try VaultFiles.availableSpace(for: staging.catalog, needed: length) }
        for _ in 0..<catalog.sizes.count {
            guard let id = UUID(uuidString: String(decoding: try read(36), as: UTF8.self)),
                  let expectedLength = pending.removeValue(forKey: id),
                  try UInt64(vaultBytes: read(8)) == expectedLength else { throw VaultError.damaged }
            func verifyBlob(_ output: FileHandle?) throws {
                try VaultBlob.process(id: id, secrets: secrets, encodedLength: expectedLength) { count in
                    let bytes = try read(count)
                    try output?.write(contentsOf: bytes)
                    return bytes
                } receive: { _ in }
            }
            if let staging {
                try VaultFiles.write(staging.object(id)) { try verifyBlob($0) }
            } else {
                try verifyBlob(nil)
            }
        }
        let expected = try input.vaultRead(32)
        guard mac.finalize() == expected else { throw VaultError.damaged }
        try input.vaultRequireEnd()
        if let staging {
            let checked = try catalog.migratedFrom == nil ? encoded : secrets.encode(catalog)
            try VaultFiles.write(checked, to: staging.catalog)
        }
        return (secrets, catalog)
    }
}
