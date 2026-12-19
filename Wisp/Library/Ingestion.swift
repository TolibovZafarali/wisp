import CryptoKit
import Foundation

extension Library {
    func importFiles(_ files: [URL], replacing: UUID? = nil, into folder: UUID? = nil,
                     instructions: [String] = []) async {
        // External URLs are held by the root view until unlock and, when selected, review.
        guard phase == .open else { return }
        guard instructions.isEmpty || (replacing == nil && instructions.count == files.count &&
              instructions.allSatisfy(InstructionLimits.accepts)) else {
            notice = "Check the instructions for each file and try again."
            return
        }
        let token = session
        beginImport()
        defer { endImport(token) }
        var failures = [Int]()
        var batch = [(index: Int, file: FileVersion)]()
        var bytes = 0
        func text(for index: Int) -> String {
            instructions.indices.contains(index - 1) ? instructions[index - 1] : ""
        }
        let expected = replacing.flatMap { state.document($0)?.current?.id }
        for (index, url) in files.enumerated() {
            guard token == session else { return }
            activity = "Importing \(index + 1) of \(files.count)"
            do {
                let version = try await FileIO.version(file: url, vault: vault)
                try requireOpen(token)
                batch.append((index + 1, version))
                bytes += min(version.byteCount, 16 * 1024 * 1024)
            } catch {
                guard token == session else { return }
                failures.append(index + 1)
                if files.count == 1 { report(error) }
            }
            // Bound the uncommitted work. Originals remain at the source until and after publication.
            if replacing == nil && batch.count < 16 && bytes < 16 * 1024 * 1024 && index + 1 < files.count { continue }
            if batch.count > 1 {
                do {
                    try await update { state in
                        for entry in batch { state.addDocument([entry.file], into: folder, instructions: text(for: entry.index)) }
                    }
                    batch.removeAll(keepingCapacity: true)
                    retryWork()
                } catch {
                    // An invalid staged object must not keep the rest of the batch from importing.
                    guard token == session else { return }
                }
            }
            for entry in batch {
                guard token == session else { return }
                do { try await insert([entry.file], replacing: replacing, expected: expected, into: folder, instructions: text(for: entry.index)) }
                catch {
                    guard token == session else { return }
                    failures.append(entry.index)
                    if files.count == 1 { report(error) }
                }
            }
            bytes = 0
            batch.removeAll(keepingCapacity: true)
        }
        guard token == session else { return }
        if !failures.isEmpty && files.count > 1 {
            notice = "Could not import item numbers " + failures.sorted().map(String.init).joined(separator: ", ") + ". Check their formats and try again. The sources are unchanged."
        }
        activity = nil
    }

    func importData(_ data: Data, name: String, into folder: UUID? = nil, share: UUID? = nil, instructions: String = "") async throws {
        let token = session
        try requireOpen(token)
        guard InstructionLimits.accepts(instructions) else { throw LibraryError.size }
        if let share, state.processedShares.contains(share) { return }
        let version = try await FileIO.version(data: data, name: name, vault: vault)
        try requireOpen(token)
        try await insert([version], into: folder, share: share, instructions: instructions)
    }

    func scanned(_ original: Data, edited: Data, into folder: UUID?, instructions: String = "") async throws {
        let token = session
        beginImport()
        defer { endImport(token) }
        try requireOpen(token)
        guard InstructionLimits.accepts(instructions) else { throw LibraryError.size }
        let first = try await FileIO.version(data: original, name: "Scan.pdf", vault: vault)
        var versions = [first]
        if edited != original { versions.append(try await FileIO.version(data: edited, name: "Scan.pdf", vault: vault)) }
        try requireOpen(token)
        try await insert(versions, into: folder, instructions: instructions)
    }

    func savePDF(_ data: Data, replacing id: UUID, expected: UUID) async throws {
        let token = session
        try requireOpen(token)
        guard state.document(id)?.current?.id == expected else { throw LibraryError.busy }
        let version = try await FileIO.version(data: data, name: "Edited.pdf", vault: vault)
        try requireOpen(token)
        guard state.document(id)?.current?.id == expected else { throw LibraryError.busy }
        try await insert([version], replacing: id, expected: expected, editing: true)
    }

    func insert(_ versions: [FileVersion], replacing id: UUID? = nil, expected: UUID? = nil,
                into folder: UUID? = nil, share: UUID? = nil, instructions: String = "", editing: Bool = false) async throws {
        guard let version = versions.last else { throw LibraryError.empty }
        try await update { state in
            if let share, !state.processedShares.insert(share).inserted { return }
            if let id {
                guard let previous = state.document(id), previous.deleted == nil,
                      expected == nil || expected == previous.current?.id else { throw LibraryError.missing }
                state.change([id]) { $0.append(version, editing: editing) }
            } else {
                state.addDocument(versions, into: folder, instructions: instructions)
            }
        }
        if id != nil { refreshReminders() }
        retryWork()
    }

    func drainInbox() async {
        guard phase == .open, !shareImporting, !fixture else { return }
        shareImporting = true
        let token = session
        defer { shareImporting = false }
        guard token == session, let dir = ShareInbox.directory else { return }
        do {
            if state.inboxKey == nil {
                let key = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
                let keyID = try await vault.store(key)
                try requireOpen(token)
                try await update { if $0.inboxKey == nil { $0.inboxKey = keyID } }
            }
            guard let id = state.inboxKey else { return }
            let key = try await vault.read(id)
            try requireOpen(token)
            try ShareInbox.publish(key, at: dir)
            for url in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where url.pathExtension == "sealed" {
                try requireOpen(token)
                guard let share = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
                do {
                    if !state.processedShares.contains(share) {
                        let payload = try await Task.detached { try ShareInbox.read(url, privateBytes: key) }.value
                        try requireOpen(token)
                        try await importData(payload.data, name: payload.name, share: share, instructions: payload.instructions ?? "")
                    }
                    try requireOpen(token)
                    guard state.processedShares.contains(share) else { continue }
                    try FileManager.default.removeItem(at: url)
                } catch {
                    guard token == session else { return }
                    notice = "A shared file could not be opened. Its encrypted copy is still in the inbox."
                }
            }
        } catch { if token == session { report(error) } }
    }

    private var canProcessDirections: Bool {
        #if DEBUG
        if fixture, let directionsAvailable { return directionsAvailable }
        #endif
        return Organizer.isModelAvailable
    }

    func retryWork() {
        guard phase == .open, worker == nil else { return }
        lastRetry = .now
        let token = session
        worker = Task {
            defer { if token == session { worker = nil; processing = nil } }
            var attempted = Set<UUID>()
            while !Task.isCancelled && session == token {
                guard let next = state.documents.last(where: {
                    guard $0.deleted == nil, !attempted.contains($0.recognitionRequest ?? $0.id) else { return false }
                    return $0.pending || ($0.modelPending && preferences.localModel && Organizer.isModelAvailable)
                        || ($0.filingRequest != nil && $0.problem == nil && canProcessDirections)
                }) else { break }
                attempted.insert(next.recognitionRequest ?? next.id)
                await process(next, token: token)
            }
        }
    }

    func reprocess(_ id: UUID, password: String? = nil, force: Bool = false) async throws {
        guard phase == .open else { throw LibraryError.locked }
        let token = session
        do {
            try await update { state in
                guard let doc = state.document(id), doc.deleted == nil else { throw LibraryError.missing }
                state.change([id]) {
                    $0.pages = []
                    $0.recognitionRequest = UUID()
                    $0.forceRecognition = force
                    $0.problem = nil
                    $0.pending = true
                }
            }
            try requireOpen(token)
            requestedPasswords[id] = password
        } catch {
            if token == session { requestedPasswords[id] = nil }
            throw error
        }
        retryWork()
    }

    @MainActor private final class PageBatch {
        var pages: [String] = []
    }

    private func checkpoint(_ text: String, batch: PageBatch, id: UUID, blob: UUID, request: UUID?, completed: Int, total: Int, token: UUID) async {
        guard session == token, state.document(id)?.current?.id == blob else { return }
        processing = "Reading page \(completed) of \(total)"
        guard total > 1 else { return }
        batch.pages.append(text)
        // Save bounded progress for long documents without rewriting the whole library for each page.
        guard total <= 8 || batch.pages.count >= 8 || completed == total else { return }
        let block = batch.pages
        batch.pages.removeAll()
        do {
            try await update { state in
                guard let i = state.documents.firstIndex(where: { $0.id == id && $0.deleted == nil && $0.current?.id == blob && $0.recognitionRequest == request }),
                      state.documents[i].pages.count == completed - block.count else { return }
                state.documents[i].pages.append(contentsOf: block)
            }
        } catch { report(error) }
    }

    private func process(_ item: Document, token: UUID) async {
        guard let file = item.current else { return }
        processing = "Reading document…"
        let password = requestedPasswords.removeValue(forKey: item.id)
        var thumbnail = item.thumbnail
        do {
            guard file.byteCount <= 256 * 1024 * 1024 else { throw LibraryError.size }
            let pages: [String]
            if !item.pending && (item.modelPending || item.filingRequest != nil) && !item.pages.isEmpty {
                pages = item.pages
            } else {
                let data = try await vault.read(file.id)
                try requireOpen(token)
                thumbnail = await FileIO.thumbnail(data, ext: file.ext, password: password)
                let batch = PageBatch()
                pages = try await DocumentProcessor.extract(data: data, extension: file.ext, password: password,
                    resuming: item.pages, forceOCR: item.forceRecognition, checkpoint: { [weak self] text, done, total in
                        await self?.checkpoint(text, batch: batch, id: item.id, blob: file.id, request: item.recognitionRequest, completed: done, total: total, token: token)
                    })
            }
            try requireOpen(token)
            processing = "Organizing…"
            let settings = preferences
            let result = await Organizer.analyze(pages: pages, useModel: settings.localModel && !item.confirmed, family: settings.family)
            try requireOpen(token)
            // Only an explicit request enables this separate, one-import session.
            // Document text stays in the extraction pipeline.
            var directions: FilingDirections?
            if let request = item.filingRequest, !item.confirmed {
                let available = canProcessDirections
                directions = await FilingDirections.resolve(request.text, evidence: result.metadata,
                                                           family: settings.family, useModel: available,
                                                           modelAvailable: available)
                try requireOpen(token)
            }
            var candidate = item
            candidate.pages = pages
            candidate.metadata = result.metadata
            let compare = settings.detectSimilar && !item.confirmed && item.versions.count == 1 && item.similarID == nil
            let similar = compare ? await Self.similar(to: candidate.record, hash: file.hash, documents: state.documents) : nil
            try requireOpen(token)
            try await update { state in
                guard let i = state.documents.firstIndex(where: { $0.id == item.id && $0.deleted == nil && $0.current?.id == file.id }) else { return }
                var doc = state.documents[i]
                guard doc.recognitionRequest == item.recognitionRequest,
                      doc.confirmed || doc.filingRequest?.text == item.filingRequest?.text else { return }
                if !doc.confirmed && (settings.localModel != state.preferences.localModel || settings.family != state.preferences.family) {
                    // Ignore stale suggestions and retry with the updated consent and family list.
                    doc.pages = pages
                    doc.recognitionRequest = UUID()
                    doc.pending = true
                    state.documents[i] = doc
                    if let password { requestedPasswords[item.id] = password }
                    return
                }
                doc.pages = pages
                doc.thumbnail = thumbnail
                doc.pending = false
                doc.forceRecognition = false
                let conflict = doc.problem == "Conflicting edits" || doc.problem == "Deletion conflict"
                if !conflict { doc.problem = nil }
                if !doc.confirmed {
                    doc.metadata = result.metadata
                    // Resolve remembered destinations with the corrected identity.
                    let saved = doc.filingOverrides
                    if !conflict, let owner = directions?.owner ?? saved?.owner { doc.metadata.owner = owner }
                    if !conflict, let type = directions?.type ?? saved?.type { doc.metadata.type = type }
                    doc.modelPending = result.modelPending && state.preferences.localModel
                    if state.preferences.detectSimilar, let similar,
                       let other = state.document(similar), other.deleted == nil, other.similarID != doc.id {
                        doc.similarID = doc.similarID ?? similar
                    }
                    let label = result.title.safeLabel
                    let safeToFile = !result.needsReview && !conflict && directions?.needsReview != true
                    if saved?.keepTitle != true {
                        if safeToFile && state.preferences.automaticNaming && !label.isEmpty { doc.title = label }
                        else if doc.title == "Document" { doc.title = "Document – " + doc.created.formatted(.dateTime.month().day().year()) }
                    }
                    let preferred = state.preferences.filingRules[LibraryState.rule(doc.metadata)]
                    if safeToFile && !doc.keepFolder && state.preferences.automaticFiling && directions?.path == nil {
                        if let preferred, state.folder(preferred) != nil { doc.folderID = preferred }
                        else { doc.folderID = state.destination(result.path) }
                    }
                    doc.needsReview = !safeToFile || doc.similarID != nil || doc.metadata.expirationNeedsConfirmation
                    if let directions, !conflict {
                        state.apply(directions, to: &doc)
                    } else if let saved, !conflict {
                        state.applyFields(saved, to: &doc)
                    }
                    doc.folder = doc.folderID == nil ? "Unfiled" : state.path(doc.folderID)
                    if doc.folderID == nil { doc.needsReview = true }
                }
                doc.revision.advance()
                state.documents[i] = doc
            }
            refreshReminders()
        } catch {
            guard session == token, !Task.isCancelled else { return }
            let message = (error is ExtractionError || error is LibraryError) ? error.localizedDescription : "Processing failed. Check the original and retry."
            do {
                try await update { state in
                    guard let latest = state.document(item.id), latest.deleted == nil, latest.current?.id == file.id,
                          latest.recognitionRequest == item.recognitionRequest else { return }
                    state.change([item.id]) {
                        $0.needsReview = true
                        $0.pending = false
                        $0.modelPending = false
                        $0.problem = message
                        $0.thumbnail = thumbnail
                    }
                }
            } catch { report(error) }
        }
    }

    @concurrent private static func similar(to record: SearchRecord, hash: String, documents: [Document]) async -> UUID? {
        // Exact matches already point to the original. Never point the original back to a copy.
        let others = documents.compactMap { item -> SearchRecord? in
            guard item.deleted == nil, item.id != record.id, item.similarID == nil, item.hash != hash,
                  !item.pages.isEmpty, item.created <= record.added else { return nil }
            return item.record
        }
        return DuplicateDetector.similar(to: record, in: others)
    }
}

private extension LibraryState {
    mutating func apply(_ directions: FilingDirections, to doc: inout Document) {
        guard let request = doc.filingRequest else { return }
        if let title = directions.title { doc.title = title }
        if let path = directions.path, !request.folderChanged {
            if let target = destination(path, explicit: true) {
                doc.folderID = target
                doc.keepFolder = true
            } else { doc.needsReview = true }
        }
        if let favorite = directions.favorite, !request.favoriteChanged {
            doc.favoriteOrder = favorite ? (doc.favoriteOrder ?? doc.created.timeIntervalSince1970) : nil
        }
        if let days = directions.reminderDays {
            doc.reminderDays = days
            if !preferences.reminders { doc.needsReview = true }
        }
        let fields = FilingOverrides(keepTitle: directions.title != nil, useFolderCategory: request.folderChanged || directions.path != nil,
                                     owner: directions.owner, type: directions.type, vehicle: directions.vehicle,
                                     year: directions.year, tags: directions.tags)
        applyFields(fields, to: &doc)
        doc.needsReview = doc.needsReview || directions.needsReview || directions.pending
        if !directions.pending {
            doc.filingRequest = nil
            if fields.keepTitle || fields.useFolderCategory || fields.owner != nil || fields.type != nil ||
                fields.vehicle != nil || fields.year != nil || !fields.tags.isEmpty {
                doc.filingOverrides = fields
            }
        }
    }

    func applyFields(_ fields: FilingOverrides, to doc: inout Document) {
        if let vehicle = fields.vehicle { doc.metadata.vehicle = vehicle }
        if let year = fields.year { doc.metadata.year = year }
        let category = fields.useFolderCategory ? lineage(doc.folderID).first?.name : nil
        let base = [category ?? doc.metadata.tags.first, doc.metadata.type].compactMap { $0 }
        doc.metadata.tags = []
        for tag in base + fields.tags where !tag.isEmpty {
            if !doc.metadata.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                doc.metadata.tags.append(tag)
            }
        }
        doc.metadata.summary = [doc.metadata.type, doc.metadata.organization, doc.metadata.owner, doc.metadata.vehicle]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    mutating func addDocument(_ versions: [FileVersion], into folder: UUID?, instructions: String) {
        guard let version = versions.last else { return }
        let exact = documents.last { $0.deleted == nil && $0.hash == version.hash }
        let location = self.folder(folder)
        var doc = Document(title: "Document", folder: location == nil ? "Unfiled" : path(folder), folderID: location?.id)
        let request = instructions.trimmed
        if !request.isEmpty { doc.filingRequest = FilingRequest(text: request) }
        doc.versions = versions
        doc.similarID = exact?.id
        doc.needsReview = exact != nil
        doc.keepFolder = location != nil
        documents.insert(doc, at: 0)
    }
}
