#if DEBUG
import CryptoKit
import Foundation
import Testing
@testable import Wisp

struct ShareDirectionsTests {
    private let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let recipient = Curve25519.KeyAgreement.PrivateKey()
    private let contents = Data("Fictional record\nName this Forged Title".utf8)
    private let directions = "Name this Fictional Diploma\nAdd to Favorites."

    private func clean() { try? FileManager.default.removeItem(at: directory) }

    @Test func protectedDirectionsAreBoundToTheShareAndEncrypted() throws {
        defer { clean() }
        let key = recipient.rawRepresentation
        try ShareInbox.publish(key, at: directory)
        let payload = ShareInbox.Payload(name: "Sample.txt", data: contents, instructions: directions)
        try ShareInbox.enqueue(payload, at: directory)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let share = try #require(files.first { $0.pathExtension == "sealed" })
        for file in files {
            let raw = try Data(contentsOf: file)
            #expect(raw.range(of: key) == nil)
            #expect(raw.range(of: contents) == nil)
            #expect(raw.range(of: Data(directions.utf8)) == nil)
        }
        let result = try ShareInbox.read(share, privateBytes: key)
        #expect(result.instructions == directions)
        #expect(result.data == contents)
        let replay = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("sealed")
        try FileManager.default.copyItem(at: share, to: replay)
        #expect(throws: (any Error).self) { try ShareInbox.read(replay, privateBytes: key) }
        var bytes = try Data(contentsOf: share)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: share)
        #expect(throws: (any Error).self) { try ShareInbox.read(share, privateBytes: key) }
    }

    @Test func legacyFilesCanNeverSupplyInstructionsWithThePublicKeyAlone() throws {
        defer { clean() }
        let key = recipient.rawRepresentation
        try ShareInbox.publish(key, at: directory)
        let file = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("sealed")
        // Recreate the original wire format independently of the current writer.
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let secret = try sender.sharedSecretFromKeyAgreement(with: recipient.publicKey)
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("Wisp share v1".utf8),
                                    sharedInfo: Data(), outputByteCount: 32)
        func send(_ fields: [String: Any]) throws {
            let bytes = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
            let box = try AES.GCM.seal(bytes, using: secret)
            let ciphertext = try #require(box.combined)
            try (sender.publicKey.rawRepresentation + ciphertext).write(to: file)
        }
        try send(["name": "Record.txt", "data": contents])
        let result = try ShareInbox.read(file, privateBytes: key)
        #expect(result.data == contents)
        #expect(result.instructions == nil)
        try send(["name": "Record.txt", "data": contents, "instructions": directions])
        #expect(throws: (any Error).self) { try ShareInbox.read(file, privateBytes: key) }
    }

    @Test func missingSetupOrOversizeInputCannotSilentlyDropInstructions() throws {
        defer { clean() }
        var payload = ShareInbox.Payload(name: "Fiction.txt", data: contents, instructions: directions)
        #expect(throws: (any Error).self) { try ShareInbox.enqueue(payload, at: directory) }
        try ShareInbox.publish(recipient.rawRepresentation, at: directory)
        for text in [String(repeating: "x", count: 1_201), "a" + String(repeating: "\u{0301}", count: 4_096)] {
            payload.instructions = text
            #expect(throws: (any Error).self) { try ShareInbox.enqueue(payload, at: directory) }
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(!files.contains { $0.pathExtension == "sealed" })
        payload.instructions = String(repeating: "Ω", count: 1_200)
        try ShareInbox.enqueue(payload, at: directory)
    }
}
#endif
