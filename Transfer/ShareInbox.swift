import Foundation
import CryptoKit
import UniformTypeIdentifiers

enum ShareInbox {
    struct Payload: Codable, Sendable {
        let name: String
        let data: Data
    }
    static let supported = ["pdf", "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "txt", "rtf", "doc", "docx", "xls", "xlsx", "csv", "webp", "bmp"]
    static var types: [UTType] { supported.compactMap { UTType(filenameExtension: $0) } }
    static var directory: URL? {
        #if WISP_SHARE
        guard let group = Bundle.main.object(forInfoDictionaryKey: "WispAppGroup") as? String,
              !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("Inbox", isDirectory: true)
        #else
        nil
        #endif
    }

    static func publish(_ privateBytes: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateBytes)
        try key.publicKey.rawRepresentation.write(to: url.appendingPathComponent("Recipient"), options: .atomic)
    }

    private static func derive(_ key: Curve25519.KeyAgreement.PrivateKey, publicKey: Data) throws -> SymmetricKey {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let shared = try key.sharedSecretFromKeyAgreement(with: recipient)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("Wisp share v1".utf8), sharedInfo: Data(), outputByteCount: 32)
    }

    static func enqueue(_ payload: Payload, at directory: URL) throws {
        let recipient = try Data(contentsOf: directory.appendingPathComponent("Recipient"))
        let key = Curve25519.KeyAgreement.PrivateKey()
        let secret = try derive(key, publicKey: recipient)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let ciphertext = try AES.GCM.seal(encoder.encode(payload), using: secret)
        guard let bytes = ciphertext.combined else { throw CocoaError(.fileWriteUnknown) }
        let target = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("sealed")
        try (key.publicKey.rawRepresentation + bytes).write(to: target, options: [.atomic, .completeFileProtection])
    }

    static func read(_ url: URL, privateBytes: Data) throws -> Payload {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateBytes)
        let secret = try derive(key, publicKey: data.prefix(32))
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(32))
        return try PropertyListDecoder().decode(Payload.self, from: AES.GCM.open(box, using: secret))
    }
}
