import Foundation
import CryptoKit

struct LibraryState: VaultState, Equatable {
    var schema = 2
    var documents: [Document] = []
    var folders = Folder.defaults
    var preferences = Preferences()
    var purged: [UUID: Revision] = [:]
    var removedFolders: Set<UUID> = []
    var inboxKey: UUID?
    var processedShares: Set<UUID> = []

    var blobIDs: Set<UUID> {
        var ids = Set(documents.flatMap { $0.versions.map(\.id) })
        if let inboxKey { ids.insert(inboxKey) }
        return ids
    }

    var active: [Document] { documents.filter { $0.deleted == nil } }
    var deleted: [Document] { documents.filter { $0.deleted != nil } }

    func document(_ id: UUID) -> Document? { documents.first { $0.id == id } }
    func folder(_ id: UUID?) -> Folder? { folders.first { $0.id == id } }

    func lineage(_ id: UUID?) -> [Folder] {
        var path = [Folder]()
        var next = id
        var seen = Set<UUID>()
        while let id = next, seen.insert(id).inserted, let node = folder(id) {
            path.append(node)
            next = node.parent
        }
        return path.reversed()
    }

    func path(_ id: UUID?) -> String { lineage(id).map(\.name).joined(separator: " / ") }

    mutating func normalize() {
        let valid = Set(folders.map(\.id))
        for i in folders.indices {
            guard let parent = folders[i].parent else { continue }
            if !valid.contains(parent) || lineage(parent).contains(where: { $0.id == folders[i].id }) {
                folders[i].parent = nil
            }
        }
        let paths = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, path($0.id)) })
        for i in documents.indices {
            if let id = documents[i].folderID, !valid.contains(id) {
                documents[i].folderID = nil
                documents[i].needsReview = true
            }
            documents[i].folder = documents[i].folderID.flatMap { paths[$0] } ?? "Unfiled"
        }
    }

    mutating func putFolder(_ item: Folder) throws {
        var item = item
        item.name = item.name.safeLabel
        guard !item.name.isEmpty, item.parent == nil || folder(item.parent) != nil,
              !lineage(item.parent).contains(where: { $0.id == item.id }),
              !folders.contains(where: { $0.id != item.id && $0.parent == item.parent &&
                  $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame }) else { throw LibraryError.folder }
        item.revision.advance()
        if let index = folders.firstIndex(where: { $0.id == item.id }) { folders[index] = item }
        else { folders.append(item) }
        normalize()
    }

    mutating func removeFolder(_ id: UUID) throws {
        guard let node = folder(id) else { throw LibraryError.missing }
        folders.removeAll { $0.id == id }
        removedFolders.insert(id)
        preferences.filingRules = preferences.filingRules.filter { $0.value != id }
        for i in folders.indices where folders[i].parent == id {
            let original = folders[i].name
            if folders.contains(where: {
                $0.parent == node.parent && $0.name.localizedCaseInsensitiveCompare(original) == .orderedSame
            }) {
                // Reserve existing sibling names and the names of children still waiting to move.
                var number = 2
                var candidate: String
                repeat {
                    let suffix = " (\(number))"
                    candidate = String(original.prefix(100 - suffix.count)) + suffix
                    number += 1
                } while folders.contains(where: {
                    ($0.parent == node.parent || $0.parent == id) &&
                        $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame
                })
                folders[i].name = candidate
            }
            folders[i].parent = node.parent
            folders[i].revision.advance()
        }
        for i in documents.indices where documents[i].folderID == id {
            documents[i].folderID = node.parent
            documents[i].revision.advance()
        }
        normalize()
    }

    mutating func destination(_ parts: [String], explicit: Bool = false) -> UUID? {
        if explicit {
            // Validate the whole request before creating any nodes, even if a prefix exists.
            guard (1...6).contains(parts.count), parts.allSatisfy({
                (1...60).contains($0.count) && $0 == $0.safeLabel && !$0.contains("..")
            }) else { return nil }
            var parent: UUID?
            for name in parts {
                let matches = folders.filter {
                    $0.parent == parent && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
                }
                if matches.count > 1 { return nil }
                if let existing = matches.first { parent = existing.id }
                else {
                    let id = filingID(parent: parent ?? Self.rootNamespace, name: name)
                    folders.append(Folder(id: id, name: name, parent: parent, revision: Revision(id: id)))
                    parent = id
                }
            }
            return parent
        }
        guard let category = parts.first, let root = folders.first(where: {
            $0.parent == nil && $0.name.localizedCaseInsensitiveCompare(category) == .orderedSame
        }) else { return nil }
        var parent = root.id
        if preferences.useSubfolders {
            for name in parts.dropFirst().prefix(5) {
                let label = name.safeLabel
                guard !label.isEmpty, label == name, label.count <= 60 else { break }
                if let existing = folders.first(where: {
                    $0.parent == parent && $0.name.localizedCaseInsensitiveCompare(label) == .orderedSame
                }) {
                    parent = existing.id
                } else {
                    let id = filingID(parent: parent, name: label)
                    let child = Folder(id: id, name: label, parent: parent, revision: Revision(id: id))
                    folders.append(child)
                    parent = child.id
                }
            }
        }
        return parent
    }

    private static let rootNamespace = UUID(uuidString: "00000000-0000-4000-8000-000000000000")!

    // Two offline devices filing under the same parent must create one logical folder.
    private func filingID(parent: UUID, name: String) -> UUID {
        let normalized = name.precomposedStringWithCanonicalMapping.lowercased()
        var counter = 0
        while true {
            let key = "wisp-folder-v1/\(parent)/\(counter)/\(normalized)"
            var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
            bytes[6] = (bytes[6] & 0x0f) | 0x80
            bytes[8] = (bytes[8] & 0x3f) | 0x80
            let id = bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            if !removedFolders.contains(id), folder(id) == nil { return id }
            counter += 1
        }
    }

    static func rule(_ metadata: DocumentMetadata) -> String {
        [metadata.type, metadata.owner, metadata.organization].map { $0.trimmed.lowercased() }.joined(separator: "\u{1f}")
    }

    mutating func change(_ ids: Set<UUID>, _ action: (inout Document) -> Void) {
        for i in documents.indices where ids.contains(documents[i].id) {
            action(&documents[i])
            documents[i].revision.advance()
        }
    }

    mutating func purge(_ ids: Set<UUID>) {
        for d in deleted where ids.contains(d.id) {
            var tombstone = d.revision
            tombstone.advance()
            purged[d.id] = tombstone
        }
        documents.removeAll { purged[$0.id] != nil }
    }

    static func restoreGraceEnd(_ restoredAt: Date?) -> Date? {
        restoredAt.flatMap { Calendar.current.date(byAdding: .day, value: 7, to: $0) }
    }

    mutating func expire(at date: Date = Date(), restoredAt: Date? = nil) {
        // Preserve original deletion dates but give a newly restored library time for inspection.
        if let end = Self.restoreGraceEnd(restoredAt), date < end { return }
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: date) ?? .distantPast
        purge(Set(deleted.filter { ($0.deleted ?? date) <= cutoff && $0.problem != "Deletion conflict" }.map(\.id)))
    }

    func checked() throws -> Self {
        guard (1...2).contains(schema), Set(documents.map(\.id)).count == documents.count,
              (1...1440).contains(preferences.lockMinutes),
              Set(folders.map(\.id)).count == folders.count,
              preferences.reminderDays.allSatisfy({ (0...36500).contains($0) }),
              documents.allSatisfy({ doc in
                  !doc.versions.isEmpty && purged[doc.id] == nil &&
                  InstructionLimits.accepts(doc.filingRequest?.text ?? "") &&
                  doc.versions.allSatisfy { $0.id != inboxKey && $0.byteCount > 0 } &&
                  doc.reminderDays?.allSatisfy { (0...36500).contains($0) } != false &&
                  doc.deleted?.timeIntervalSinceReferenceDate.isFinite != false
              }) else { throw LibraryError.version }
        guard schema == 1 else { return self }
        // Rebuild derived paths from stable folder IDs. A manually confirmed filing
        // must never be moved by a delayed recognition result after the upgrade.
        var migrated = self
        migrated.normalize()
        for i in migrated.documents.indices where migrated.documents[i].confirmed {
            migrated.documents[i].keepFolder = true
            migrated.documents[i].modelPending = false
        }
        migrated.preferences.filingRules = migrated.preferences.filingRules.filter { migrated.folder($0.value) != nil }
        migrated.schema = 2
        return try migrated.checked()
    }

    // Keep the same winning ID on every peer, and fork a competing revision only once.
    static func merge(_ local: Self, _ remote: Self) throws -> Self {
        let local = try local.checked()
        let remote = try remote.checked()
        var output = local
        output.processedShares.formUnion(remote.processedShares)
        output.removedFolders.formUnion(remote.removedFolders)
        output.purged.merge(remote.purged) { a, b in
            var result = a
            result.include(b)
            return result
        }
        var nodes = Dictionary(uniqueKeysWithValues: local.folders.map { ($0.id, $0) })
        for other in remote.folders {
            guard let current = nodes[other.id] else { nodes[other.id] = other; continue }
            if current.revision.id == other.revision.id {
                nodes[other.id]?.revision.include(other.revision)
                continue
            }
            if current.revision.contains(other.revision) { continue }
            if other.revision.contains(current.revision) { nodes[other.id] = other; continue }
            var chosen = current.revision.id.uuidString > other.revision.id.uuidString ? current : other
            let alternative = chosen == current ? other : current
            chosen.revision.include(alternative.revision)
            nodes[chosen.id] = chosen
            if chosen.name != alternative.name || chosen.parent != alternative.parent {
                var copy = alternative
                copy.id = alternative.revision.id
                copy.name += " (conflict)"
                nodes[copy.id] = nodes[copy.id] ?? copy
            }
        }
        output.folders = nodes.values.filter { !output.removedFolders.contains($0.id) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        var docs = [UUID: Document]()
        var forks = [Document]()
        for candidate in local.documents + remote.documents {
            if let tombstone = output.purged[candidate.id] {
                if !tombstone.contains(candidate.revision) {
                    var conflict = candidate
                    conflict.id = candidate.revision.id
                    conflict.deleted = candidate.deleted ?? .now
                    conflict.problem = "Deletion conflict"
                    conflict.needsReview = true
                    forks.append(conflict)
                }
                continue
            }
            guard var current = docs[candidate.id] else { docs[candidate.id] = candidate; continue }
            let lastAccess = [current.opened, candidate.opened].compactMap { $0 }.max()
            if current.revision.id == candidate.revision.id {
                // A peer may already have resolved a fork under our winning revision ID.
                // Carry over its history and conflict flags even though the ID hasn't changed.
                current.revision.include(candidate.revision)
                let conflicts = [current.problem, candidate.problem]
                if conflicts.contains("Deletion conflict") || conflicts.contains("Conflicting edits") {
                    current.deleted = [current.deleted, candidate.deleted].compactMap { $0 }.max()
                    current.problem = current.deleted == nil ? "Conflicting edits" : "Deletion conflict"
                    current.needsReview = true
                }
                if current.pending, candidate.pending, current.current == candidate.current,
                   current.recognitionRequest == candidate.recognitionRequest, candidate.pages.count > current.pages.count {
                    current.pages = candidate.pages
                }
            } else if !current.revision.contains(candidate.revision) {
                if candidate.revision.contains(current.revision) { current = candidate }
                else {
                    let deletion = [current.deleted, candidate.deleted].compactMap { $0 }.max()
                    var alternative = candidate
                    if candidate.revision.id.uuidString > current.revision.id.uuidString { swap(&current, &alternative) }
                    current.revision.include(alternative.revision)
                    current.deleted = deletion
                    current.needsReview = true
                    current.problem = deletion == nil ? "Conflicting edits" : "Deletion conflict"
                    alternative.id = alternative.revision.id
                    alternative.title += " (conflict)"
                    alternative.deleted = deletion
                    alternative.needsReview = true
                    alternative.problem = current.problem
                    forks.append(alternative)
                }
            }
            current.opened = lastAccess
            docs[candidate.id] = current
        }
        for copy in forks where output.purged[copy.id] == nil && docs[copy.id] == nil { docs[copy.id] = copy }
        output.documents = docs.values.sorted { $0.created > $1.created }
        output.normalize()
        return try output.checked()
    }
}
