import Foundation
import Testing
@testable import Wisp

struct LibraryTests {
    private let day = Date(timeIntervalSince1970: 1_788_192_000)

    private func version(_ name: String = "Example.pdf") -> FileVersion {
        FileVersion(id: UUID(), filename: name, hash: FileIO.digest(Data(name.utf8)), byteCount: name.utf8.count, date: day)
    }

    private func file(_ name: String = "Fictional record", folderID: UUID? = nil) -> Document {
        Document(title: name, folderID: folderID, created: day, versions: [version()], pending: false)
    }

    private func destination(_ state: inout LibraryState, _ path: [String]) throws -> UUID {
        let id = state.destination(path)
        return try #require(id)
    }

    @Test
    func replacementKeepsHistoryAndConfirmedFields() {
        var doc = file()
        let original = doc.current
        doc.metadata.owner = "Example"
        doc.pages = ["old page"]
        doc.thumbnail = Data([1])
        doc.problem = "Unreadable"
        doc.modelPending = true
        doc.similarID = UUID()
        let second = version("Replacement.png")
        doc.append(second)
        #expect(doc.current == second)
        #expect(doc.versions.first == original)
        #expect(doc.originalFilename == "Example.pdf")
        #expect(doc.pending && !doc.modelPending && doc.pages.isEmpty)
        #expect(doc.thumbnail == nil && doc.problem == nil && doc.similarID == nil)
        #expect(doc.metadata.owner.isEmpty)

        doc.metadata.owner = "Jamie Sample"
        doc.confirmed = true
        doc.append(version("Third.pdf"))
        #expect(doc.metadata.owner == "Jamie Sample")
        #expect(doc.versions.count == 3)
    }

    @Test
    func descendantWinsAndPreservesLastOpen() throws {
        let initial = file()
        var old = LibraryState(documents: [initial])
        var updated = old
        old.documents[0].opened = day.addingTimeInterval(100)
        updated.change([initial.id]) { $0.title = "Edited record" }
        updated.change([initial.id]) { $0.favoriteOrder = 1 }
        let revision = updated.documents[0].revision
        #expect(revision.contains(initial.revision))
        #expect(!initial.revision.contains(revision))
        for merged in [try LibraryState.merge(old, updated), try LibraryState.merge(updated, old)] {
            #expect(merged.documents.count == 1)
            #expect(merged.documents[0].title == "Edited record")
            #expect(merged.documents[0].favorite)
            #expect(merged.documents[0].opened == old.documents[0].opened)
        }
    }

    @Test
    func concurrentReplacementsConvergeWithoutDuplicatingForks() throws {
        let original = file()
        var phone = LibraryState(documents: [original])
        var desktop = phone
        let a = version("From phone.pdf")
        let b = version("From desktop.pdf")
        phone.change([original.id]) { $0.append(a); $0.title = "Phone edit" }
        desktop.change([original.id]) { $0.append(b); $0.title = "Desktop edit" }
        let first = try LibraryState.merge(phone, desktop)
        let reverse = try LibraryState.merge(desktop, phone)
        let repeated = try LibraryState.merge(try LibraryState.merge(first, phone), desktop)
        for result in [first, reverse, repeated] {
            #expect(result.documents.count == 2)
            #expect(Set(result.documents.map(\.id)) == Set(first.documents.map(\.id)))
            #expect(result.document(original.id)?.current == first.document(original.id)?.current)
            #expect(result.documents.allSatisfy { $0.needsReview })
            #expect(Set(result.documents.compactMap(\.current?.id)) == [a.id, b.id])
            #expect(result.blobIDs == first.blobIDs)
            #expect(result.blobIDs.count == 3)
        }
    }

    @Test
    func purgingRequiresDeletionAndRejectsStaleRestoration() throws {
        let doc = file()
        let base = LibraryState(documents: [doc])
        var changed = base
        changed.purge([doc.id])
        #expect(changed.active.count == 1)
        changed.change([doc.id]) { $0.deleted = day }
        #expect(changed.active.isEmpty && changed.deleted.count == 1)
        changed.change([doc.id]) { $0.deleted = nil }
        #expect(changed.active.count == 1 && changed.deleted.isEmpty)
        changed.change([doc.id]) { $0.deleted = day }
        changed.purge([doc.id])
        #expect(changed.purged[doc.id]?.contains(doc.revision) == true)
        #expect(changed.blobIDs.isEmpty)
        #expect(try LibraryState.merge(base, changed).documents.isEmpty)
        #expect(try LibraryState.merge(changed, base).documents.isEmpty)
    }

    @Test
    func concurrentDeletionRetainsAnOfflineEditForReview() throws {
        let original = file()
        var phone = LibraryState(documents: [original])
        var desktop = phone
        let replacement = version("Offline copy.pdf")
        phone.change([original.id]) { $0.deleted = day }
        desktop.change([original.id]) { $0.append(replacement) }
        let soft = try LibraryState.merge(phone, desktop)
        #expect(soft.active.isEmpty)
        #expect(soft.deleted.count == 2)
        #expect(soft.deleted.allSatisfy { $0.needsReview && $0.problem == "Deletion conflict" })
        phone.purge([original.id])
        var merged = try LibraryState.merge(phone, desktop)
        merged = try LibraryState.merge(merged, desktop)
        #expect(merged.active.isEmpty && merged.deleted.count == 1)
        #expect(merged.deleted.first?.current == replacement)
        #expect(merged.deleted.first?.problem == "Deletion conflict")
        merged.expire(at: .distantFuture)
        #expect(merged.deleted.count == 1)
    }

    @Test
    func retentionUsesCalendarDaysAndLeavesSharedBlobsIntact() throws {
        let calendar = Calendar.current
        let oldDate = try #require(calendar.date(byAdding: .day, value: -30, to: day))
        var old = file()
        old.deleted = oldDate
        var recent = file()
        recent.deleted = oldDate.addingTimeInterval(60)
        var copy = file()
        copy.versions = old.versions
        let key = UUID()
        var state = LibraryState(documents: [old, recent, copy], inboxKey: key)
        state.expire(at: day)
        #expect(state.document(old.id) == nil)
        #expect(state.deleted.map(\.id) == [recent.id])
        #expect(state.active.map(\.id) == [copy.id])
        #expect(state.blobIDs.contains(key))
        #expect(state.blobIDs.contains(try #require(old.current).id))
    }

    @Test
    func nestedFolderChangesMaintainPathsAndPreferences() throws {
        var state = LibraryState()
        let root = try destination(&state, ["Employment"])
        let company = Folder(name: "Example Works", parent: root)
        try state.putFolder(company)
        let invoices = Folder(name: "Invoices", parent: company.id, icon: "doc")
        try state.putFolder(invoices)
        let payroll = file("Payroll", folderID: company.id)
        let record = file("Record", folderID: invoices.id)
        state.documents = [payroll, record]
        let key = LibraryState.rule(DocumentMetadata(type: "Pay Stub", owner: "Jamie", organization: "Example Works"))
        state.preferences.filingRules[key] = company.id
        var moved = try #require(state.folder(company.id))
        moved.name = "Example Inc"
        moved.parent = try destination(&state, ["Business"])
        try state.putFolder(moved)
        #expect(state.document(record.id)?.folder == "Business / Example Inc / Invoices")
        var cycle = moved
        cycle.parent = invoices.id
        #expect(throws: LibraryError.folder) { try state.putFolder(cycle) }
        #expect(throws: LibraryError.folder) { try state.putFolder(Folder(name: "example inc", parent: moved.parent)) }
        try state.removeFolder(company.id)
        #expect(state.document(payroll.id)?.folder == "Business")
        #expect(state.document(record.id)?.folder == "Business / Invoices")
        #expect(state.folder(invoices.id)?.icon == "doc")
        #expect(state.preferences.filingRules.isEmpty)
        #expect(state.removedFolders.contains(company.id))
        #expect(state.active.count == 2)
    }

    @Test
    func duplicateAutomaticPathsConvergeAcrossDevices() throws {
        var phone = LibraryState()
        var desktop = phone
        let path = ["Employment", "Example Works", "Pay Stubs", "2026"]
        let a = try destination(&phone, path)
        let b = try destination(&desktop, path)
        phone.documents.append(file("January", folderID: a))
        desktop.documents.append(file("February", folderID: b))
        let merged = try LibraryState.merge(phone, desktop)
        let reverse = try LibraryState.merge(desktop, phone)
        for state in [merged, reverse] {
            #expect(state.folders.count == Folder.categories.count + 3)
            #expect(Set(state.documents.compactMap(\.folderID)).count == 1)
            #expect(state.documents.allSatisfy { $0.folder == path.joined(separator: " / ") })
            #expect(Set(state.folders.map(\.id)) == Set(merged.folders.map(\.id)))
        }
    }

    @Test
    func confirmedRulesAndPreferencesAreLocalAndRoundTrip() throws {
        var state = LibraryState()
        let family = ["Jamie", "Alex"]
        let key = LibraryState.rule(DocumentMetadata(type: "Pay Stub ", owner: " Jamie", organization: "Example"))
        let same = LibraryState.rule(DocumentMetadata(type: "pay Stub", owner: "JAMIE", organization: "example"))
        let other = LibraryState.rule(DocumentMetadata(type: "Pay Stub", owner: "Alex", organization: "Example"))
        #expect(key == same && key != other)
        state.preferences.useSubfolders = false
        state.preferences.family = family
        state.preferences.hideThumbnails = true
        state.preferences.format = .png
        let top = try destination(&state, ["Employment", "Pay Stubs", "2026"])
        #expect(state.folder(top)?.name == "Employment")
        state.preferences.filingRules[key] = top
        let copy = try JSONDecoder().decode(LibraryState.self, from: JSONEncoder().encode(state))
        #expect(copy.preferences == state.preferences)
        let merged = try LibraryState.merge(copy, LibraryState())
        #expect(merged.preferences.family == family)
        #expect(merged.preferences.filingRules[same] == top)
        #expect(merged.preferences.filingRules[other] == nil)
        #expect(merged.preferences.hideThumbnails)
    }

    @Test
    func filenameAndFolderSafety() {
        let name = TransferItem(bytes: Data(), title: "../Record / 000-00-0000 : 123456789", ext: "P/DF")
        #expect(!name.filename.contains("/"))
        #expect(!name.filename.contains("000"))
        #expect(!name.filename.contains("123456789"))
        #expect(name.filename.hasSuffix(".pdf"))
        #expect("W-2 – 2026".safeLabel == "W-2 – 2026")
        #expect(String(repeating: "X", count: 130).safeLabel.count <= 100)
        var state = LibraryState()
        let folder = state.destination(["Taxes", "../../Outside"])
        #expect(state.path(folder) == "Taxes")
        let missing = state.destination(["Unrecognized category"])
        #expect(missing == nil)
    }

    @Test
    func filtersRequireAllSelectedPropertiesAndMatchSubfolders() throws {
        var state = LibraryState()
        let root = try destination(&state, ["Identity"])
        let nested = try destination(&state, ["Identity", "Passports"])
        var item = file(folderID: nested)
        item.metadata = DocumentMetadata(type: "Passport", owner: "Jamie", expirationDate: day.addingTimeInterval(14 * 86400))
        item.favoriteOrder = 1
        let filters = Filters(added: .week, expiration: .upcoming, folderID: root, owner: "Jamie", type: "Passport", favorite: true)
        #expect(filters.isActive && !Filters().isActive)
        #expect(filters.accepts(item, library: state, today: day))
        item.favoriteOrder = nil
        #expect(!filters.accepts(item, library: state, today: day))
        item.favoriteOrder = 2
        item.metadata.owner = "Alex"
        #expect(!filters.accepts(item, library: state, today: day))
        item.metadata.owner = "Jamie"
        item.created = day.addingTimeInterval(-40 * 86400)
        #expect(!filters.accepts(item, library: state, today: day))
        item.metadata.expirationDate = day.addingTimeInterval(-86400)
        #expect(Filters(expiration: .expired).accepts(item, library: state, today: day))
        item.metadata.expirationDate = nil
        #expect(Filters(expiration: .none).accepts(item, library: state, today: day))
    }

    @Test
    func remindersExcludeUncertainDeletedPastAndDisabledDates() throws {
        var item = file()
        let expiration = try #require(Calendar.current.date(byAdding: .day, value: 40, to: day))
        item.metadata.expirationDate = expiration
        var uncertain = file()
        uncertain.metadata.expirationDate = expiration
        uncertain.metadata.expirationNeedsConfirmation = true
        var deleted = file()
        deleted.metadata.expirationDate = expiration
        deleted.deleted = day
        var disabled = file()
        disabled.metadata.expirationDate = expiration
        disabled.reminderDays = []
        var custom = file()
        custom.metadata.expirationDate = expiration
        custom.reminderDays = [14, 14]
        var state = LibraryState(documents: [item, uncertain, deleted, disabled, custom])
        #expect(Reminder.schedule(state, now: day).isEmpty)
        state.preferences.reminders = true
        state.preferences.reminderDays = [90, 60, 30, 7, 1]
        let scheduled = Reminder.schedule(state, now: day)
        #expect(scheduled.count == 4)
        #expect(scheduled.map(\.date) == scheduled.map(\.date).sorted())
        #expect(scheduled.allSatisfy { Calendar.current.component(.hour, from: $0.date) == 9 })
        #expect(scheduled.filter { $0.id.contains(custom.id.uuidString) }.count == 1)
        #expect(scheduled.allSatisfy { !$0.id.contains("Fictional") })
    }

    @Test
    func rejectsCorruptCatalogAndNewerSchema() throws {
        let doc = file()
        #expect(throws: LibraryError.version) { try LibraryState(schema: 99).checked() }
        #expect(throws: LibraryError.version) { try LibraryState(documents: [doc, doc]).checked() }
        #expect(throws: LibraryError.version) { try LibraryState(documents: [Document(title: "Incomplete")]).checked() }
    }
}
