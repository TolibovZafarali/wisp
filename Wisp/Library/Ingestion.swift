import CryptoKit
import Foundation

extension Library {
    func importFiles(_ files: [URL], replacing: UUID? = nil, into folder: UUID? = nil) async {
        guard phase == .open else { queuedURLs.append(contentsOf: files); return }
        let token = session
        beginImport()
        defer { endImport(token) }
        var failures = [Int]()
        var batch = [(index: Int, file: FileVersion)]()
        var bytes = 0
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
                        for entry in batch { state.addDocument([entry.file], into: folder) }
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
                do { try await insert([entry.file], replacing: replacing, expected: expected, into: folder) }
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

    func importData(_ data: Data, name: String, into folder: UUID? = nil, share: UUID? = nil) async throws {
        let token = session
        try requireOpen(token)
        if let share, state.processedShares.contains(share) { return }
        let version = try await FileIO.version(data: data, name: name, vault: vault)
        try requireOpen(token)
        try await insert([version], into: folder, share: share)
    }

    func scanned(_ original: Data, edited: Data, into folder: UUID?) async throws {
        let token = session
        beginImport()
        defer { endImport(token) }
        let first = try await FileIO.version(data: original, name: "Scan.pdf", vault: vault)
        var versions = [first]
        if edited != original { versions.append(try await FileIO.version(data: edited, name: "Scan.pdf", vault: vault)) }
        try requireOpen(token)
        try await insert(versions, into: folder)
    }

    func savePDF(_ data: Data, replacing id: UUID, expected: UUID) async throws {
        let token = session
        try requireOpen(token)
        guard state.document(id)?.current?.id == expected else { throw LibraryError.busy }
        let version = try await FileIO.version(data: data, name: "Edited.pdf", vault: vault)
        try requireOpen(token)
        guard state.document(id)?.current?.id == expected else { throw LibraryError.busy }
        try await insert([version], replacing: id, expected: expected)
    }

    func insert(_ versions: [FileVersion], replacing id: UUID? = nil, expected: UUID? = nil,
                into folder: UUID? = nil, share: UUID? = nil) async throws {
        guard let version = versions.last else { throw LibraryError.empty }
        try await update { state in
            if let share, !state.processedShares.insert(share).inserted { return }
            if let id {
                guard let previous = state.document(id), previous.deleted == nil,
                      expected == nil || expected == previous.current?.id else { throw LibraryError.missing }
                state.change([id]) { $0.append(version) }
            } else {
                state.addDocument(versions, into: folder)
            }
        }
        retryWork()
    }

    func drainInbox() async {
        guard phase == .open, !shareImporting, !fixture else { return }
        shareImporting = true
        let token = session
        defer { shareImporting = false }
        let urls = queuedURLs
        queuedURLs.removeAll()
        if !urls.isEmpty { await importFiles(urls) }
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
                        try await importData(payload.data, name: payload.name, share: share)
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

    func retryWork() {
        guard phase == .open, worker == nil else { return }
        lastRetry = .now
        let token = session
        worker = Task {
            defer { if token == session { worker = nil; processing = nil } }
            var attempted = Set<UUID>()
            while !Task.isCancelled && session == token {
                guard let next = state.documents.last(where: {
                    $0.deleted == nil && !attempted.contains($0.recognitionRequest ?? $0.id) && ($0.pending || ($0.modelPending && preferences.localModel && Organizer.isModelAvailable))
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
            if !item.pending && item.modelPending && !item.pages.isEmpty {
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
            var candidate = item
            candidate.pages = pages
            candidate.metadata = result.metadata
            let compare = settings.detectSimilar && !item.confirmed && item.versions.count == 1 && item.similarID == nil
            let similar = compare ? await Self.similar(to: candidate.record, hash: file.hash, documents: state.documents) : nil
            try requireOpen(token)
            try await update { state in
                guard let i = state.documents.firstIndex(where: { $0.id == item.id && $0.deleted == nil && $0.current?.id == file.id }) else { return }
                var doc = state.documents[i]
                guard doc.recognitionRequest == item.recognitionRequest else { return }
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
                    doc.modelPending = result.modelPending && state.preferences.localModel
                    if state.preferences.detectSimilar, let similar,
                       let other = state.document(similar), other.deleted == nil, other.similarID != doc.id {
                        doc.similarID = doc.similarID ?? similar
                    }
                    let label = result.title.safeLabel
                    let safeToFile = !result.needsReview && !conflict
                    if safeToFile && state.preferences.automaticNaming && !label.isEmpty { doc.title = label }
                    else if doc.title == "Document" { doc.title = "Document – " + doc.created.formatted(.dateTime.month().day().year()) }
                    let preferred = state.preferences.filingRules[LibraryState.rule(doc.metadata)]
                    if safeToFile && !doc.keepFolder && state.preferences.automaticFiling {
                        if let preferred, state.folder(preferred) != nil { doc.folderID = preferred }
                        else { doc.folderID = state.destination(result.path) }
                    }
                    doc.folder = doc.folderID == nil ? "Unfiled" : state.path(doc.folderID)
                    doc.needsReview = !safeToFile || doc.folderID == nil || doc.similarID != nil || doc.metadata.expirationNeedsConfirmation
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
    mutating func addDocument(_ versions: [FileVersion], into folder: UUID?) {
        guard let version = versions.last else { return }
        let exact = documents.last { $0.deleted == nil && $0.hash == version.hash }
        let location = self.folder(folder)
        var doc = Document(title: "Document", folder: location == nil ? "Unfiled" : path(folder), folderID: location?.id)
        doc.versions = versions
        doc.similarID = exact?.id
        doc.needsReview = exact != nil
        doc.keepFolder = location != nil
        documents.insert(doc, at: 0)
    }
}
