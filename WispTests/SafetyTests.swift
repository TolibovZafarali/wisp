#if DEBUG
import CryptoKit
import Darwin
import Foundation
import Testing
@testable import Wisp

struct SafetyTests {
    private let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let key = DocumentVault.newRecoveryKey()
    private let sample = Data("Social Security Card\nFictional Sequoia transaction".utf8)
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    @Test func failedSealingAndOutOfSpaceDoNotReplaceCatalog() async throws {
        defer { cleanup() }
        let vault = DocumentVault(testDirectory: root)
        try await vault.create(initial: .init(), recoveryKey: key)
        let version = try await FileIO.version(data: sample, name: "Fixture.txt", vault: vault)
        let state = LibraryState(documents: [Document(title: "Fixture", versions: [version], pending: false)])
        try await vault.save(state)
        let path = vault.files.catalog
        let sealed = try Data(contentsOf: path)
        #expect(throws: VaultError.noSpace) {
            try VaultFiles.write(path, replacing: true) { file in
                try file.write(contentsOf: sealed.prefix(12))
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
            }
        }
        #expect(try Data(contentsOf: path) == sealed)
        let (actual, catalog) = try await vault.unlocked()
        // Exercise a real CryptoKit rejection inside the same atomic writer used for a catalog.
        #expect(throws: VaultError.storage) {
            try VaultFiles.write(path, replacing: true) { file in
                let invalidKey = SymmetricKey(data: Data(repeating: 1, count: 3))
                let ciphertext = try VaultSecrets.seal(sample, key: invalidKey, context: Data())
                try file.write(contentsOf: ciphertext)
            }
        }
        #expect(try Data(contentsOf: path) == sealed)
        var nonces = Set<Data>()
        for _ in 0..<128 {
            let envelope = try VaultEnvelope.decode(actual.encode(catalog))
            nonces.insert(Data(envelope.ciphertext.prefix(12)))
            #expect(envelope.ciphertext.range(of: sample) == nil)
        }
        #expect(nonces.count == 128)
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.files.directory.path)
            .allSatisfy { !$0.hasPrefix(".partial-") })
        await vault.lock()
        let fresh = DocumentVault(testDirectory: root)
        let pasted = key.lowercased().replacingOccurrences(of: "-", with: "\u{00a0}\r\n")
        #expect(try await fresh.recover(key: pasted) == state)
        #expect(try await fresh.read(version.id) == sample)
        try await fresh.verifyIntegrity()
        await fresh.lock()
    }

    @Test func rejectsKeyAliasesAndUnsafeNotificationOffsets() throws {
        let version = FileVersion(id: UUID(), filename: "Sample.txt", hash: FileIO.digest(sample), byteCount: sample.count)
        var state = LibraryState(documents: [Document(title: "Fixture", versions: [version])], inboxKey: version.id)
        #expect(throws: LibraryError.version) { try state.checked() }
        state.inboxKey = nil
        state.documents[0].reminderDays = [Int.min]
        #expect(throws: LibraryError.version) { try state.checked() }
        state.documents[0].reminderDays = nil
        state.preferences.reminderDays = [-1]
        #expect(throws: LibraryError.version) { try state.checked() }
    }

    @Test func winningPeerAdoptsConflictHistoryAndDeletionRegardlessOfMergeOrder() throws {
        let version = FileVersion(id: UUID(), filename: "Sample.txt", hash: FileIO.digest(sample), byteCount: sample.count)
        let doc = Document(title: "Initial", versions: [version], pending: false)
        var a = LibraryState(documents: [doc])
        var b = a
        a.change([doc.id]) { $0.title = "Edited" }
        b.change([doc.id]) { $0.deleted = .now }
        let resolved = try LibraryState.merge(a, b)
        let winner = try #require(resolved.document(doc.id))
        for snapshot in [a, b] {
            let again = try LibraryState.merge(snapshot, resolved)
            #expect(again.deleted.count == 2 && again.active.isEmpty)
            #expect(again.document(doc.id)?.revision == winner.revision)
            #expect(again.deleted.allSatisfy { $0.needsReview && $0.problem == "Deletion conflict" })
        }
    }

    @Test func boundedInboxRejectsOversizeTruncationAndTraversal() throws {
        defer { cleanup() }
        let recipient = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        try ShareInbox.publish(recipient, at: root)
        let file = root.appendingPathComponent("fixture.txt")
        try sample.write(to: file)
        #expect(try ShareInbox.readFile(file, limit: sample.count) == sample)
        #expect(throws: (any Error).self) { try ShareInbox.readFile(file, limit: sample.count - 1) }
        #expect(throws: (any Error).self) { try ShareInbox.read(file, privateBytes: recipient) }
        #expect(throws: (any Error).self) {
            try ShareInbox.enqueue(.init(name: "../fixture.txt", data: sample), at: root)
        }
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: (any Error).self) { try ShareInbox.readFile(link) }
    }

    @Test func compactionRefusesSubstitutedObjectsDirectory() async throws {
        defer { cleanup() }
        let vault = DocumentVault(testDirectory: root)
        try await vault.create(initial: .init(), recoveryKey: key)
        let manager = FileManager.default
        let other = root.appendingPathComponent("unrelated", isDirectory: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: false)
        let untouched = other.appendingPathComponent(UUID().uuidString)
        try sample.write(to: untouched)
        try manager.removeItem(at: vault.files.objects)
        try manager.createSymbolicLink(at: vault.files.objects, withDestinationURL: other)
        await #expect(throws: VaultError.damaged) { try await vault.compact() }
        await #expect(throws: VaultError.damaged) { try await vault.store(sample) }
        #expect(try Data(contentsOf: untouched) == sample)
        await vault.lock()
    }

    @Test @MainActor func oldBackupKeepsTrashThroughRelockAndGracePeriod() async throws {
        defer { cleanup() }
        let source = DocumentVault(testDirectory: root)
        try await source.create(initial: .init(), recoveryKey: key)
        let file = try await FileIO.version(data: sample, name: "Fiction.txt", vault: source)
        let old = Date.now.addingTimeInterval(-90 * 86400)
        let document = Document(title: "Old", deleted: old, versions: [file], pending: false)
        try await source.save(LibraryState(documents: [document]))
        let backup = root.appendingPathComponent("old.wisp")
        try await source.backup(to: backup)
        await source.lock()
        let library = Library(testDirectory: root.appendingPathComponent("restored"))
        await library.access(.restore(backup, key))
        let date = try #require(library.restoredAt)
        var state = library.state
        state.expire(at: date.addingTimeInterval(86400), restoredAt: date)
        #expect(state.deleted == [document])
        library.lock()
        await library.access(.unlock)
        try await library.update { _ in }
        #expect(library.restoredAt == date)
        #expect(library.state.deleted == [document])
        #expect(try await library.vault.read(file.id) == sample)
        state.expire(at: date.addingTimeInterval(8 * 86400), restoredAt: date)
        #expect(state.deleted.isEmpty)
        library.lock()
    }

    @Test @MainActor func staleEditTimeoutAndLaterInputCannotReopenSession() async throws {
        defer { cleanup() }
        let library = Library(testDirectory: root)
        await library.access(.create(key, .init()))
        try await library.importData(sample, name: "test.txt")
        await library.worker?.value
        let old = try #require(library.state.active.first)
        let folder = try #require(library.state.folders.last)
        try await library.move([old.id], to: folder.id)
        await #expect(throws: LibraryError.busy) { try await library.saveDetails(old, remember: false) }
        #expect(library.state.document(old.id)?.folderID == folder.id)
        library.lastActivity = .distantPast
        library.recordActivity()
        #expect(library.phase == .locked && library.state.documents.isEmpty)
        await library.access(.unlock)
        #expect(library.state.document(old.id)?.folderID == folder.id)
        library.lastActivity = .distantFuture
        library.tick()
        #expect(library.phase == .locked)
    }

    @Test @MainActor func uncertainClassificationCannotUseARememberedFolder() async throws {
        defer { cleanup() }
        let library = Library(testDirectory: root)
        await library.access(.create(key, .init()))
        let text = "Passport\nExpires: 07/15/26"
        let suggestion = Organizer.classify(text)
        try #require(suggestion.needsReview && !suggestion.title.isEmpty)
        let folder = try #require(library.state.folders.last)
        try await library.update { $0.preferences.filingRules[LibraryState.rule(suggestion.metadata)] = folder.id }
        try await library.importData(Data(text.utf8), name: "fixture.txt")
        await library.worker?.value
        var doc = try #require(library.state.active.first)
        #expect(doc.needsReview && doc.folderID == nil && doc.title != suggestion.title)
        doc.metadata.expirationDate = Date().addingTimeInterval(3 * 86400)
        #expect(!Filters(expiration: .upcoming).accepts(doc, library: library.state))
        library.lock()
    }

    @Test @MainActor func hiddenSelectionsCannotBeExportedOrDeleted() {
        let file = FileVersion(id: UUID(), filename: "Report.txt", hash: FileIO.digest(sample), byteCount: sample.count)
        let a = Document(title: "One", versions: [file])
        let b = Document(title: "Two", versions: [file])
        var state = LibraryState(documents: [a, b])
        let browser = Browser()
        browser.selecting = true
        browser.selected = [a.id, b.id]
        #expect(browser.visibleSelection(in: state, results: nil).count == 2)
        browser.filters.favorite = true
        #expect(browser.selected.isEmpty)
        browser.filters = Filters()
        browser.selected = [a.id, b.id]
        browser.query = "Report"
        #expect(browser.selected.isEmpty && !browser.canSort)
        browser.selected = [a.id, b.id]
        #expect(browser.visibleSelection(in: state, results: [a.id]).isEmpty)
        state.change([b.id]) { $0.deleted = .now }
        #expect(browser.visibleSelection(in: state, results: [a.id, b.id]).isEmpty)
        browser.go(.trash)
        #expect(!browser.canSort && browser.selected.isEmpty)
        browser.go(.home)
        #expect(browser.canSort)
    }

    @Test func remindersRefillWithTheNextEligibleDate() throws {
        let now = Date.now
        var state = LibraryState()
        state.preferences.reminders = true
        state.preferences.reminderDays = [1]
        state.documents = try (2...62).map { day in
            let date = try #require(Calendar.current.date(byAdding: .day, value: day, to: now))
            return Document(title: "Fictional", metadata: DocumentMetadata(expirationDate: date))
        }
        let first = Reminder.schedule(state, now: now)
        #expect(first.count == 60)
        let fired = try #require(first.first)
        let next = Reminder.schedule(state, now: fired.date)
        #expect(next.count == 60)
        #expect(!next.contains { $0.id == fired.id })
        #expect(next.last?.id != first.last?.id)
    }

    @Test @MainActor func mixedBatchesPreserveEverySourceAndFlagDuplicates() async throws {
        defer { cleanup() }
        let library = Library(testDirectory: root)
        await library.access(.create(key, .init()))
        let urls = try (0..<19).map { n in
            let file = root.appendingPathComponent("file-\(n).txt")
            try sample.write(to: file)
            return file
        }
        await library.importFiles(urls + [root.appendingPathComponent("missing.txt")])
        await library.worker?.value
        #expect(library.notice?.contains("20") == true)
        #expect(library.state.documents.count == 19)
        #expect(library.state.documents.filter { $0.similarID != nil }.count == 18)
        let anchor = try #require(library.state.documents.last)
        #expect(anchor.similarID == nil)
        #expect(Set(library.state.documents.compactMap(\.similarID)) == [anchor.id])
        for url in urls { #expect(try Data(contentsOf: url) == sample) }
        try await library.vault.verifyIntegrity()
        library.lock()
    }
}
#endif
