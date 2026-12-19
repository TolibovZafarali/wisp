#if os(macOS)
// Run with swiftc -swift-version 6 -parse-as-library Transfer/*.swift WispShare/ShareController.swift Tools/ShareDrill.swift -o build/share-drill && build/share-drill
import Foundation
import CryptoKit
import UniformTypeIdentifiers

/// Exercise the actual extension's retry state without a hosted share or provisioned group.
@main @MainActor
enum ShareDrill {
    static func main() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let key = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        try ShareInbox.publish(key, at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        for ext in ShareInbox.supported {
            guard let type = UTType(filenameExtension: ext) else { throw CocoaError(.fileReadUnknown) }
            let provider = NSItemProvider()
            provider.suggestedName = "Sample." + ext
            provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { complete in
                complete(Data(), nil)
                return nil
            }
            guard try ShareBatch.representation(for: provider).filename == provider.suggestedName else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }

        let urls = (1...3).map { directory.appendingPathComponent("Record-\($0).txt") }
        let data = urls.map { Data(("Fictional record " + $0.lastPathComponent).utf8) }
        for index in [0, 2] { try data[index].write(to: urls[index]) }
        let providers = urls.map { url in
            let provider = NSItemProvider()
            provider.suggestedName = url.deletingPathExtension().lastPathComponent + ".pdf"
            provider.registerFileRepresentation(forTypeIdentifier: UTType.plainText.identifier,
                                                fileOptions: [], visibility: .all) { complete in
                if FileManager.default.fileExists(atPath: url.path) { complete(url, false, nil) }
                else { complete(nil, false, CocoaError(.fileNoSuchFile)) }
                return nil
            }
            return provider
        }

        let batch = ShareBatch(providers)
        let general = "Save under Education"
        let individual = "Name this Fictional Diploma\nAdd to Favorites."
        let directions = batch.instructions(forAll: general, overrides: [1: individual, 2: "  \n"])
        guard directions == [general, individual, general],
              try await batch.save(to: directory, instructions: directions) == (2, 1),
              batch.remaining == [1] else { throw CocoaError(.fileWriteUnknown) }
        try data[1].write(to: urls[1])
        for _ in 0..<2 {
            guard try await batch.save(to: directory, instructions: directions) == (3, 0) else { throw CocoaError(.fileWriteUnknown) }
        }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let sealed = files.filter { $0.pathExtension == "sealed" }
        var expected = Dictionary(uniqueKeysWithValues: zip(urls.map(\.lastPathComponent), data))
        for url in sealed {
            let result = try ShareInbox.read(url, privateBytes: key)
            guard expected.removeValue(forKey: result.name) == result.data,
                  result.instructions == (result.name == urls[1].lastPathComponent ? individual : general)
            else { throw CocoaError(.fileReadCorruptFile) }
        }
        guard expected.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        print("Verified", ShareInbox.supported.count, "filename variants and", sealed.count,
              "unique encrypted files with batch and individual instructions after retry")
    }
}
#endif
