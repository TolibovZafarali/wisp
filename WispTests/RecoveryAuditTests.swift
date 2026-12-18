#if DEBUG
import CryptoKit
import Foundation
import Testing
@testable import Wisp

struct RecoveryAuditTests {
    @Test func promotingSubfoldersKeepsBothDestinationsAndReservedNames() throws {
        let root = Folder(name: "Reports")
        let old = Folder(name: "Archive", parent: root.id)
        let existing = Folder(name: "Statements", parent: root.id)
        let moved = Folder(name: "statements", parent: old.id, favoriteOrder: 2)
        let reserved = Folder(name: "Statements (2)", parent: old.id)
        let nested = Folder(name: "Winter", parent: moved.id)
        let doc = Document(title: "Example", folderID: nested.id)
        var state = LibraryState(documents: [doc], folders: [root, old, existing, moved, reserved, nested])
        state.preferences.filingRules["test"] = moved.id
        try state.removeFolder(old.id)
        #expect(state.folder(existing.id) == existing)
        #expect(state.folder(moved.id)?.favoriteOrder == 2)
        #expect(state.folder(moved.id)?.revision.contains(moved.revision) == true)
        #expect(state.path(moved.id) == "Reports / statements (3)")
        #expect(state.path(reserved.id) == "Reports / Statements (2)")
        #expect(state.document(doc.id)?.folder == "Reports / statements (3) / Winter")
        #expect(state.preferences.filingRules["test"] == moved.id)
    }

    @Test func editorValidatesCalendarDaysAndDropsHiddenPickerTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
        let early = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1)))
        let late = try #require(calendar.date(bySettingHour: 23, minute: 17, second: 50, of: early))
        let noon = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: early))
        var metadata = DocumentMetadata(issueDate: late, expirationDate: early, tags: ["Winter"])
        let sameDay = try #require(metadata.editedDates(calendar: calendar))
        #expect(sameDay.issueDate == noon)
        #expect(sameDay.expirationDate == noon)
        #expect(sameDay.tags == metadata.tags)
        metadata.issueDate = calendar.date(byAdding: .day, value: 1, to: early)
        #expect(metadata.editedDates(calendar: calendar) == nil)
        metadata.issueDate = nil
        #expect(metadata.editedDates(calendar: calendar)?.issueDate == nil)
        #expect(metadata.editedDates(calendar: calendar)?.expirationDate == noon)
    }

    private func makeBackup(in source: URL, to file: URL, key: String) async throws -> LibraryState {
        let vault = DocumentVault(testDirectory: source)
        try await vault.create(initial: LibraryState(), recoveryKey: key)
        let original = try FileIO.textPDF("Fictional Alderhill Cooperative\nMember statement\nFirst page.")
        let second = try FileIO.textPDF("Fictional Alderhill Cooperative\nMember statement\nSecond page.")
        let combined = try PDFTools.merge([original, second])
        let thumbnail = await FileIO.thumbnail(original, ext: "pdf", password: nil)
        let image = try #require(thumbnail)
        let first = try await FileIO.version(data: original, name: "Original.pdf", vault: vault)
        let current = try await FileIO.version(data: combined, name: "Statement.pdf", vault: vault)
        let photo = try await FileIO.version(data: image, name: "Preview.jpg", vault: vault)
        let previous = try await FileIO.version(data: second, name: "Note.pdf", vault: vault)
        var state = LibraryState()
        let destination = state.destination(["Banking", "Alderhill", "Statements"])
        let folderID = try #require(destination)
        let folderIndex = try #require(state.folders.firstIndex { $0.id == folderID })
        state.folders[folderIndex].favoriteOrder = 1
        let metadata = DocumentMetadata(type: "Bank statement", owner: "Taylor Example",
                                        organization: "Alderhill Cooperative", year: 2025,
                                        tags: ["Fictional record", "Winter"])
        state.documents = [
            Document(title: "Alderhill account", folderID: folderID, favoriteOrder: 2,
                     metadata: metadata, versions: [first, current],
                     pages: ["Alderhill searchable first page", "Alderhill searchable second page"],
                     confirmed: true, pending: false, thumbnail: image),
            Document(title: "Member photo", folderID: folderID, versions: [photo], pending: false),
            Document(title: "Older note", deleted: Date(), versions: [previous], pending: false)
        ]
        state.inboxKey = try await vault.store(Curve25519.KeyAgreement.PrivateKey().rawRepresentation)
        state.preferences.hideThumbnails = true
        state.normalize()
        try await vault.save(state)
        try await vault.verifyIntegrity()
        try await vault.backup(to: file)
        try await vault.verifyBackup(at: file, key: key)
        await vault.lock()
        return state
    }

    @Test func mixedLibraryRestoresWithOnlyArchiveAndRecoveryKey() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first", isDirectory: true)
        let archive = root.appendingPathComponent("test.wisp")
        let key = DocumentVault.newRecoveryKey()
        let expected = try await makeBackup(in: first, to: archive, key: key)
        try FileManager.default.removeItem(at: first)
        let original = try Data(contentsOf: archive)
        for marker in [key, "Alderhill", "Statement.pdf", "Taylor Example", "Fictional record", "%PDF-"] {
            #expect(original.range(of: Data(marker.utf8)) == nil)
        }
        let preview = try #require(expected.documents.first?.thumbnail)
        #expect(original.range(of: preview) == nil)
        let clean = root.appendingPathComponent("second", isDirectory: true)
        let target = DocumentVault(testDirectory: clean)
        await #expect(throws: VaultError.recoveryKey) {
            try await target.restore(from: archive, key: DocumentVault.newRecoveryKey())
        }
        #expect(!target.exists)
        let corrupt = root.appendingPathComponent("corrupt.wisp")
        for position in [0, original.count - 33, original.count - 1] {
            var changed = original
            changed[position] ^= 1
            try changed.write(to: corrupt)
            await #expect(throws: VaultError.damaged) { try await target.restore(from: corrupt, key: key) }
            #expect(!target.exists)
            #expect(try FileManager.default.contentsOfDirectory(atPath: clean.path).isEmpty)
        }

        let restored = try await target.restore(from: archive, key: key)
        #expect(restored == expected)
        #expect(restored.documents.first?.folder == "Banking / Alderhill / Statements")
        #expect(restored.deleted.count == 1)
        #expect(restored.active.filter(\.favorite).count == 1)
        #expect(restored.folders.filter { $0.favoriteOrder != nil }.count == 1)
        try await target.verifyIntegrity()
        await target.lock()
        #expect(try await target.unlock() == expected)
        for version in expected.documents.flatMap(\.versions) {
            let data = try await target.read(version.id)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == version.hash)
            #expect(data.count == version.byteCount)
            if version.filename == "Statement.pdf" {
                #expect(try PDFTools.open(data).pageCount == 2)
            }
        }
        await #expect(throws: VaultError.alreadyExists) { try await target.restore(from: corrupt, key: key) }
        try await target.verifyIntegrity()
        #expect(try Data(contentsOf: archive) == original)
        await target.lock()
    }

    @Test func malformedLengthFailsBeforeWritingAnyObjects() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("test.wisp")
        let key = DocumentVault.newRecoveryKey()
        _ = try await makeBackup(in: root, to: archive, key: key)
        let files = VaultFiles(directory: root.appendingPathComponent("staging", isDirectory: true))
        try VaultFiles.createDirectory(files.objects)
        let data = try Data(contentsOf: archive)
        for altered in [Data(data.dropLast()), data + Data([1])] {
            try altered.write(to: archive)
            #expect(throws: VaultError.damaged) {
                let _: (VaultSecrets, VaultCatalog<RecoveryIndex>) =
                    try VaultBackup.verify(at: archive, recoveryKey: key, staging: files)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: files.objects.path).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: files.catalog.path))
        }
    }

    @Test func readerRejectsInternalKeyDisguisedAsDocument() {
        let key = UUID()
        let index = RecoveryIndex(schema: 2, documents: [
            .init(deleted: nil, versions: [.init(id: key, filename: "Receipt.pdf")])
        ], inboxKey: key)
        #expect(throws: VaultError.damaged) { try index.checked() }
    }

    #if os(macOS)
    @Test func restoreRefusesRedirectedStagingObjects() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("test.wisp")
        let key = DocumentVault.newRecoveryKey()
        _ = try await makeBackup(in: root, to: archive, key: key)
        let files = VaultFiles(directory: root.appendingPathComponent("staging", isDirectory: true))
        let other = root.appendingPathComponent("other", isDirectory: true)
        try VaultFiles.createDirectory(files.directory)
        try VaultFiles.createDirectory(other)
        try FileManager.default.createSymbolicLink(at: files.objects, withDestinationURL: other)
        #expect(throws: VaultError.damaged) {
            let _: (VaultSecrets, VaultCatalog<RecoveryIndex>) =
                try VaultBackup.verify(at: archive, recoveryKey: key, staging: files)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: other.path).isEmpty)
    }
    #endif

    @Test func inMemoryZipBoundsUnicodeFilenameBytes() throws {
        let longName = "a" + String(repeating: "\u{0301}", count: 33_000)
        let names = [longName, "document 1", "Document 1"]
        let bytes = try WispZIP.archive(names.map { ($0 + ".pdf", Data([1])) })
        for name in ["Document 1", "document 1 (2)", "Document 1 (3)"] {
            #expect(bytes.range(of: Data((name + ".pdf").utf8)) != nil)
        }
    }

    @Test func repeatingTitlesPreserveExplicitAndGeneratedSuffixes() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = DocumentVault(testDirectory: root)
        try await vault.create(initial: LibraryState(), recoveryKey: DocumentVault.newRecoveryKey())
        let payload = Data("Fictional item".utf8)
        let file = try await FileIO.version(data: payload, name: "Receipt.txt", vault: vault)
        try await vault.save(LibraryState(documents: [Document(title: "Receipt", versions: [file])]))
        let entries = ["Receipt", "Receipt (2)", "receipt", "RECEIPT (4)", "Receipt", "../Private", "1234567"]
            .map { ($0 + ".txt", file.id) }
        let zip = root.appendingPathComponent("test.zip")
        try await vault.exportArchive(entries: entries, to: zip)
        let bytes = try Data(contentsOf: zip)
        for name in ["Receipt", "Receipt (2)", "receipt (3)", "RECEIPT (4)", "Receipt (5)", "Document", "Document (2)"] {
            #expect(bytes.range(of: Data((name + ".txt").utf8)) != nil)
        }
        #expect(bytes.range(of: Data(file.id.uuidString.utf8)) == nil)
        #expect(bytes.range(of: Data("1234567".utf8)) == nil)
        await vault.lock()
    }
}
#endif
