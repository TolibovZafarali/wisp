import Foundation
import Darwin
import CryptoKit
import UniformTypeIdentifiers

enum InstructionLimits {
    static let characters = 1_200
    static let bytes = 8_192

    static func accepts(_ value: String) -> Bool {
        value.utf8.count <= bytes && value.count <= characters
    }
}

enum ShareInbox {
    struct Payload: Codable, Sendable {
        let name: String
        let data: Data
        var instructions: String?
    }
    private static let directedHeader = Data("Wisp share v2\0".utf8)
    static let maxBytes = 24 * 1024 * 1024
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

    // Validate the actual open file, including for data handed off by another application.
    static func readFile(_ url: URL, limit: Int = maxBytes) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit else { throw CocoaError(.fileReadTooLarge) }
        var bytes = Data()
        while bytes.count < info.st_size {
            guard let part = try file.read(upToCount: Int(info.st_size) - bytes.count), !part.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            bytes.append(part)
        }
        guard try file.read(upToCount: 1)?.isEmpty != false else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }

    static func publish(_ privateBytes: Data, at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var directory = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateBytes)
        let recipient = key.publicKey.rawRepresentation
        // Only the two signed group members may read this extra secret. It lets
        // the extension authenticate a request without granting decryption access.
        let credentials = recipient + authenticator(privateBytes)
        try credentials.write(to: url.appendingPathComponent("FilingRecipient"), options: [.atomic, .completeFileProtection])
        try recipient.write(to: url.appendingPathComponent("Recipient"), options: [.atomic, .completeFileProtection])
    }

    private static func authenticator(_ privateBytes: Data) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: privateBytes),
                                         salt: directedHeader, info: Data("extension authentication".utf8),
                                         outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    private static func derive(_ key: Curve25519.KeyAgreement.PrivateKey, publicKey: Data,
                               authentication: Data?, id: UUID) throws -> SymmetricKey {
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
        let shared = try key.sharedSecretFromKeyAgreement(with: recipient)
        if let authentication {
            // Bind the sealed request to the host's replay-prevention identifier.
            return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: authentication,
                                                  sharedInfo: directedHeader + Data(id.uuidString.utf8),
                                                  outputByteCount: 32)
        }
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("Wisp share v1".utf8), sharedInfo: Data(), outputByteCount: 32)
    }

    private static func validate(_ payload: Payload) throws {
        guard !payload.data.isEmpty, payload.data.count <= maxBytes, payload.name.utf8.count <= 1024,
              (payload.name as NSString).lastPathComponent == payload.name,
              supported.contains((payload.name as NSString).pathExtension.lowercased()),
              InstructionLimits.accepts(payload.instructions ?? "") else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    static func enqueue(_ payload: Payload, at directory: URL) throws {
        try validate(payload)
        let directed = payload.instructions != nil
        let count = directed ? 64 : 32
        let credentials = try readFile(directory.appendingPathComponent(directed ? "FilingRecipient" : "Recipient"), limit: count)
        guard credentials.count == count else { throw CocoaError(.fileReadCorruptFile) }
        let id = UUID()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let secret = try derive(key, publicKey: credentials.prefix(32),
                                authentication: directed ? credentials.suffix(32) : nil, id: id)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let ciphertext = try AES.GCM.seal(encoder.encode(payload), using: secret)
        guard let bytes = ciphertext.combined else { throw CocoaError(.fileWriteUnknown) }
        let target = directory.appendingPathComponent(id.uuidString).appendingPathExtension("sealed")
        let header = directed ? directedHeader : Data()
        try (header + key.publicKey.rawRepresentation + bytes).write(to: target, options: [.atomic, .completeFileProtection])
    }

    static func read(_ url: URL, privateBytes: Data) throws -> Payload {
        // Binary property lists can use two bytes per character for string fields.
        let file = try readFile(url, limit: maxBytes + 4096 + 2 * InstructionLimits.bytes)
        let directed = file.starts(with: directedHeader)
        let data = file.dropFirst(directed ? directedHeader.count : 0)
        guard data.count >= 60, let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
        else { throw CocoaError(.fileReadCorruptFile) }
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateBytes)
        let secret = try derive(key, publicKey: data.prefix(32),
                                authentication: directed ? authenticator(privateBytes) : nil, id: id)
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(32))
        let payload = try PropertyListDecoder().decode(Payload.self, from: AES.GCM.open(box, using: secret))
        // Legacy handoffs only prove possession of a public key.
        guard directed || payload.instructions == nil else { throw CocoaError(.fileReadCorruptFile) }
        try validate(payload)
        return payload
    }
}
