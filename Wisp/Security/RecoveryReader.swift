#if DEBUG || (WISP_RECOVERY_TOOL && os(macOS))
import Foundation
import Darwin

/// Standalone reader for version-one backups. The extraction path never links the app, UI or cloud client.
struct RecoveryIndex: VaultState {
    struct Entry: Codable {
        let deleted: Date?
        let versions: [Version]
    }
    struct Version: Codable {
        let id: UUID
        let filename: String
    }

    let schema: Int
    let documents: [Entry]
    let inboxKey: UUID?

    var blobIDs: Set<UUID> {
        var ids = Set(documents.flatMap { $0.versions.map(\.id) })
        if let inboxKey { ids.insert(inboxKey) }
        return ids
    }

    func checked() throws -> Self {
        guard (1...2).contains(schema), documents.allSatisfy({ !$0.versions.isEmpty }) else {
            throw VaultError.unsupported
        }
        if let inboxKey, documents.contains(where: { $0.versions.contains { $0.id == inboxKey } }) {
            throw VaultError.damaged
        }
        return self
    }

    func entries() -> [(String, UUID)] {
        var result: [(String, UUID)] = []
        let formats = Set(["pdf", "jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "txt", "doc", "docx", "xls", "xlsx", "rtf", "csv", "webp", "bmp"])
        for (index, document) in documents.enumerated() {
            for (number, version) in document.versions.enumerated() {
                guard version.id != inboxKey else { continue }
                let ext = (version.filename as NSString).pathExtension.lowercased()
                let suffix = formats.contains(ext) ? ext : "bin"
                let prefix = document.deleted == nil ? "Document" : "Deleted"
                result.append(("\(prefix) \(index + 1) version \(number + 1).\(suffix)", version.id))
            }
        }
        return result
    }
}

#if WISP_RECOVERY_TOOL && os(macOS)
@main
enum RecoveryReader {
    static func main() {
        guard CommandLine.arguments.count == 3 else {
            print("Usage  wisp-recover backup.wisp new-export.zip")
            exit(2)
        }
        do {
            let source = URL(fileURLWithPath: CommandLine.arguments[1])
            let destination = URL(fileURLWithPath: CommandLine.arguments[2])
            guard destination.pathExtension.lowercased() == "zip" else {
                print("Choose a new file with the .zip extension.")
                exit(2)
            }
            try recover(source, to: destination)
        } catch {
            print(VaultError.safe(error).localizedDescription)
            exit(1)
        }
    }

    private static func prompt() throws -> String {
        var input = [CChar](repeating: 0, count: 512)
        defer { _ = input.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        guard readpassphrase("Recovery key (hidden): ", &input, input.count, RPP_REQUIRE_TTY) != nil else {
            throw VaultError.recoveryKey
        }
        return String(decoding: input.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func recover(_ source: URL, to destination: URL) throws {
        let dir = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staging = VaultFiles(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        try VaultFiles.createDirectory(staging.objects)
        let (keys, catalog): (VaultSecrets, VaultCatalog<RecoveryIndex>) = try VaultBackup.verify(
            at: source, recoveryKey: prompt(), staging: staging
        )
        let entries = catalog.state.entries()
        guard !entries.isEmpty else {
            print("Backup verified. There are no document versions to export.")
            return
        }
        try StreamingArchive.export(entries, files: staging, keys: keys, sizes: catalog.sizes, to: destination)
        print("Recovered \(entries.count) document versions. The new ZIP is unencrypted.")
    }
}
#endif
#endif
