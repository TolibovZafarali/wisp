#if DEBUG
import CryptoKit
import Foundation
import Testing
@testable import Wisp

@MainActor
struct WorkflowTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let key = DocumentVault.newRecoveryKey()
    private let text = Data("Social Security Card\nFictional evidence Acornvale\n".utf8)

    private func open() async throws -> Library {
        let library = Library(testDirectory: root)
        await library.access(.create(key, .init()))
        try #require(library.phase == .open)
        return library
    }

    private func clean() { try? FileManager.default.removeItem(at: root) }

    @Test func fileToFilingToEncryptedBackupAndRecovery() async throws {
        defer { clean() }
        let library = try await open()
        let file = root.appendingPathComponent("Unsorted.txt")
        try text.write(to: file)
        await library.importFiles([file])
        await library.worker?.value
        let doc = try #require(library.state.active.first)
        #expect(doc.hash == FileIO.digest(text))
        #expect(doc.originalFilename == "Unsorted.txt")
        #expect(doc.title == "Social Security Card")
        #expect(doc.folder == "Identity / Social Security")
        #expect(!doc.pending)
        #expect(!doc.needsReview)
        let output = try await library.transfer(doc)
        #expect(output.bytes == text)
        let backup = root.appendingPathComponent("test.wisp")
        try await library.vault.backup(to: backup)
        let raw = try Data(contentsOf: backup)
        #expect(raw.range(of: Data("Acornvale".utf8)) == nil)
        #expect(raw.range(of: Data(doc.originalFilename.utf8)) == nil)
        library.lock()
        #expect(library.state.active.isEmpty)
        let replacement = Library(testDirectory: root.appendingPathComponent("new"))
        await replacement.access(.restore(backup, DocumentVault.newRecoveryKey()))
        #expect(replacement.phase == .setup)
        await replacement.access(.restore(backup, key))
        try #require(replacement.phase == .open)
        let records = replacement.state.active.map(\.record)
        #expect(await SearchEngine.search("Acornvale", in: records) == [doc.id])
        let restored = try #require(replacement.state.document(doc.id))
        let original = try await replacement.transfer(restored, original: true)
        #expect(original.bytes == text)
        try await replacement.vault.verifyIntegrity()
        replacement.lock()
    }

    @Test func partialBatchPreservesSourcesAndCorruptFilesForReview() async throws {
        defer { clean() }
        let library = try await open()
        let files = ["first.txt", "second.malformed", "third.pdf", "empty.txt"].map { root.appendingPathComponent($0) }
        for (i, file) in files.enumerated() { try (i == 3 ? Data() : text).write(to: file) }
        await library.importFiles(files)
        await library.worker?.value
        #expect(library.state.documents.count == 2)
        #expect(library.notice?.contains("2, 4") == true)
        let pdf = try #require(library.state.documents.first { $0.originalFilename == "third.pdf" })
        #expect(pdf.problem != nil && pdf.needsReview && !pdf.pending)
        let preserved = try await library.transfer(pdf)
        #expect(preserved.bytes == text)
        #expect(try Data(contentsOf: files[0]) == text)
        #expect(try Data(contentsOf: files[1]) == text)
        #expect(try Data(contentsOf: files[2]) == text)
        library.lock()
    }

    @Test func parallelEditsDuplicateHistoryAndOfflineRestart() async throws {
        defer { clean() }
        let library = try await open()
        try await library.importData(text, name: "entry.txt")
        await library.worker?.value
        var doc = try #require(library.state.documents.first)
        doc.title = "Fictional AB12CD345"
        doc.metadata.owner = "Taylor"
        try await library.saveDetails(doc, remember: true)
        let share = UUID()
        try await library.importData(text, name: "second.txt", share: share)
        try await library.importData(text, name: "second.txt", share: share)
        await library.worker?.value
        #expect(library.state.active.count == 2)
        #expect(library.state.active.first?.similarID == doc.id)
        let id = doc.id
        let update = Task { try await library.update { $0.change([id]) { $0.favoriteOrder = 1 } } }
        try await library.update { $0.change([id]) { $0.metadata.tags = ["Local"] } }
        try await update.value
        let previous = try #require(library.state.document(id))
        #expect(previous.favorite && previous.metadata.tags == ["Local"])
        let output = try await library.transfer(previous)
        #expect(output.filename == "Document.txt")
        let zip = try await library.exportSelection(Set(library.state.active.map(\.id)))
        #expect(zip.bytes.starts(with: [0x50, 0x4b]))
        #expect(zip.bytes.range(of: Data("AB12CD345".utf8)) == nil)
        library.lastActivity = .distantPast
        library.tick()
        #expect(library.phase == .locked)
        await library.access(.unlock)
        #expect(library.phase == .open)
        #expect(library.state.document(id)?.metadata.owner == "Taylor")
        #expect(library.state.document(id)?.favorite == true)
        library.lock()
    }

    @Test func scanRevisionsStaleEditAndRestartWithPendingWork() async throws {
        defer { clean() }
        let library = try await open()
        let original = try FileIO.textPDF("First page. Original fictional scan")
        let edited = try FileIO.textPDF("Second page. Edited fictional scan")
        try await library.scanned(original, edited: edited, into: nil)
        await library.worker?.value
        let doc = try #require(library.state.documents.first)
        #expect(doc.versions.count == 2)
        #expect(doc.thumbnail != nil)
        let source = try await library.transfer(doc, original: true)
        #expect(source.bytes == original)
        let visible = try await library.transfer(doc)
        #expect(visible.bytes == edited)
        do {
            try await library.savePDF(original, replacing: doc.id, expected: UUID())
            Issue.record("A stale replacement was accepted.")
        } catch LibraryError.busy { }
        try await library.update { state in
            state.change([doc.id]) { $0.pending = true; $0.pages = [] }
        }
        library.lock()
        await library.access(.unlock)
        library.retryWork()
        await library.worker?.value
        #expect(library.state.document(doc.id)?.pages.first?.contains("Second page") == true)
        #expect(library.state.document(doc.id)?.pending == false)
        try await library.vault.verifyIntegrity()
        library.lock()
    }

    @Test func encryptedShareInboxAuthenticatesPayloadAndFilename() throws {
        defer { clean() }
        let recipient = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        try ShareInbox.publish(recipient, at: root)
        try ShareInbox.enqueue(.init(name: "Acornvale.txt", data: text), at: root)
        let url = try #require(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "sealed" })
        var raw = try Data(contentsOf: url)
        #expect(raw.range(of: Data("Acornvale".utf8)) == nil)
        let read = try ShareInbox.read(url, privateBytes: recipient)
        #expect(read.name == "Acornvale.txt" && read.data == text)
        let other = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        #expect(throws: (any Error).self) { try ShareInbox.read(url, privateBytes: other) }
        raw[raw.count - 1] ^= 1
        try raw.write(to: url)
        #expect(throws: (any Error).self) { try ShareInbox.read(url, privateBytes: recipient) }
    }

    @Test func streamingExportAvoidsOverwritesAndPreservesSourceBytes() async throws {
        defer { clean() }
        let library = try await open()
        try await library.importData(text, name: "sample.txt")
        await library.worker?.value
        let version = try #require(library.state.documents.first?.current)
        let plan = try StreamingTransfer(files: [("Example", version)])
        let file = root.appendingPathComponent("Example.txt")
        try Data("existing".utf8).write(to: file)
        try await library.vault.writeTransfer(plan, to: root)
        #expect(try Data(contentsOf: file) == Data("existing".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("Example (2).txt")) == text)
        let batch = try StreamingTransfer(files: [("Sample", version), ("Sample", version)])
        try await library.vault.writeTransfer(batch, to: root)
        let archive = try Data(contentsOf: root.appendingPathComponent("Wisp export.zip"))
        #expect(archive.starts(with: [0x50, 0x4b]))
        library.lock()
    }

    @Test func correctedMetadataAndLocationSurviveReprocessing() async throws {
        defer { clean() }
        let library = try await open()
        try await library.importData(text, name: "unlabeled.txt")
        await library.worker?.value
        var edited = try #require(library.state.documents.first)
        edited.title = "Fictional card"
        edited.metadata.owner = "Taylor"
        try await library.saveDetails(edited, remember: true)
        let destination = try #require(library.state.folders.first { $0.name == "Family" })
        try await library.move([edited.id], to: destination.id)
        try await library.reprocess(edited.id)
        await library.worker?.value
        let result = try #require(library.state.document(edited.id))
        #expect(!result.pending)
        #expect(result.confirmed)
        #expect(result.metadata.owner == "Taylor")
        #expect(result.title == "Fictional card")
        #expect(result.folder == "Family")
        #expect(result.pages.first?.contains("Acornvale") == true)
        #expect(library.preferences.filingRules.count == 1)
        #expect(library.requestedPasswords.isEmpty)
        library.lock()
    }

    @Test func migratingPathsPreservesFilesAndConfirmedCorrections() throws {
        var state = LibraryState(schema: 1)
        let id = state.destination(["Insurance", "Auto"])
        let version = FileVersion(id: UUID(), filename: "Example.txt", hash: FileIO.digest(text), byteCount: text.count)
        state.documents = [Document(title: "Example", folder: "Outdated", folderID: id, versions: [version],
                                    confirmed: true, pending: false, modelPending: true)]
        state.preferences.filingRules["deleted"] = UUID()
        let migrated = try state.checked()
        #expect(migrated.schema == 2)
        #expect(migrated.blobIDs == state.blobIDs)
        #expect(migrated.documents[0].folder == "Insurance / Auto")
        #expect(migrated.documents[0].keepFolder && !migrated.documents[0].modelPending)
        #expect(migrated.preferences.filingRules.isEmpty)
        #expect(try migrated.checked() == migrated)
    }
}
#endif
