import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct DocumentDetail: View {
    let id: UUID
    var embedded = false
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser
    @State private var source: Data?
    @State private var sourceVersion: UUID?
    @State private var confirmSearchable = false
    @State private var password = ""
    @State private var requiresPassword = false
    @State private var previewError: String?
    @State private var edit = false
    @State private var replace = false
    @State private var move = false
    @State private var versions = false
    @State private var text = false
    @State private var comparing = false
    @State private var output: TransferItem?
    @State private var error: String?
    @State private var progress: String?

    var body: some View {
        if let doc = library.state.document(id) {
            VStack(alignment: .leading, spacing: 0) {
                toolbar(doc)
                if doc.needsReview && doc.deleted == nil { review(doc) }
                ZStack {
                    if let progress {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(progress).font(.callout).foregroundStyle(WispStyle.secondary)
                        }.padding(.horizontal, WispStyle.Space.page).padding(.bottom, 10)
                    }
                }
                .wispAnimation(.feedback, value: progress != nil)
                preview(doc)
            }
            .foregroundStyle(WispStyle.ink).background(WispStyle.paper).tint(WispStyle.ink).preferredColorScheme(.light)
            .task(id: doc.current?.id) { await load(doc) }
            .task {
                if doc.deleted == nil {
                    do {
                        try await library.update { state in
                            if let i = state.documents.firstIndex(where: { $0.id == id }) { state.documents[i].opened = .now }
                        }
                    } catch { self.error = error.localizedDescription }
                }
            }
            .sheet(isPresented: $edit) { DetailsEditor(document: doc) }
            .sheet(isPresented: $move) { MovePanel(ids: [doc.id]) }
            .sheet(isPresented: $versions) { VersionsView(document: doc) }
            .sheet(isPresented: $text) { TextPanel(pages: doc.pages) }
            .sheet(isPresented: $comparing) {
                Comparison(document: doc) { close() }
            }
            .sheet(item: $output) { TransferPanel(item: $0) }
            .fileImporter(isPresented: $replace, allowedContentTypes: ShareInbox.types) { result in
                switch result {
                case .failure(let failure): library.report(failure)
                case .success(let url):
                    let token = library.session
                    run {
                        try library.requireOpen(token)
                        let version = try await FileIO.version(file: url, vault: library.vault)
                        try library.requireOpen(token)
                        try await library.insert([version], replacing: id, expected: doc.current?.id)
                    }
                }
            }
            .confirmationDialog("Create a copy without the PDF password?", isPresented: $confirmSearchable, titleVisibility: .visible) {
                Button("Create searchable PDF") { makeSearchable(doc) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The original stays in your vault. Anyone who receives the new searchable copy can read it.")
            }
            .alert("Document", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        } else {
            Text("Document unavailable").onAppear { close() }
        }
    }

    private func toolbar(_ doc: Document) -> some View {
        HStack(spacing: 0) {
            MediaIcon("Close", embedded ? "xmark" : "chevron.left") { close() }
            Text(doc.title).font(.headline.bold()).tracking(-0.4).lineLimit(2).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).accessibilityAddTraits(.isHeader)
            if doc.deleted == nil {
                MediaIcon("Edit details", "pencil") { edit = true }
                MediaIcon("Share document", "square.and.arrow.up") {
                    run { output = try await library.transfer(doc, share: true) }
                }
            }
            Menu {
                if doc.deleted == nil {
                    Button("Edit details", systemImage: "pencil") { edit = true }
                    Button(doc.favorite ? "Remove favorite" : "Favorite", systemImage: "star") { library.favorite(id) }
                    Button("Move", systemImage: "folder") { move = true }
                    Button("Duplicate", systemImage: "doc.on.doc") { library.duplicate(id) }
                    Button("Replace file", systemImage: "arrow.triangle.2.circlepath") { replace = true }
                    Button("Version history", systemImage: "clock.arrow.circlepath") { versions = true }
                    Divider()
                    Button("Recognized text", systemImage: "text.alignleft") { text = true }.disabled(doc.pages.isEmpty)
                    Button("Read text again", systemImage: "text.viewfinder") {
                        run { try await library.reprocess(id, password: password, force: true) }
                    }.disabled(doc.pending)
                    if isMedia(doc.current?.ext ?? "") {
                        Button("Create searchable PDF", systemImage: "doc.text.magnifyingglass") {
                            if password.isEmpty { makeSearchable(doc) }
                            else { confirmSearchable = true }
                        }.disabled(requiresPassword)
                    }
                    Button("Export original", systemImage: "arrow.down.doc") {
                        run { output = try await library.transfer(doc, original: true) }
                    }
                    Button("Export current file", systemImage: "square.and.arrow.up") {
                        run { output = try await library.transfer(doc) }
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        library.change([id]) { $0.deleted = .now }
                        close()
                    }
                } else {
                    Button("Restore", systemImage: "arrow.uturn.backward") {
                        library.change([id]) { $0.deleted = nil }
                        close()
                    }
                }
            } label: {
                MediaGlyph("ellipsis")
            }.plainMenu().accessibilityLabel("Document actions")
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func review(_ doc: Document) -> some View {
        let title = doc.similarID != nil
            ? "Review possible duplicate"
            : doc.problem ?? (doc.filingRequest == nil ? "Review document details" : "Filing instructions pending")
        return ActionRow(title, doc.similarID == nil ? "exclamationmark.circle" : "doc.on.doc") {
            if doc.similarID != nil { comparing = true }
            else { edit = true }
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    @ViewBuilder private func preview(_ doc: Document) -> some View {
        if requiresPassword {
            passwordForm(doc)
        } else if let previewError {
            Text(previewError).foregroundStyle(WispStyle.secondary).multilineTextAlignment(.center)
                .lineSpacing(3).frame(maxWidth: 390).padding(WispStyle.Space.page)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let source, let current = doc.current, current.id == sourceVersion {
            if doc.deleted == nil {
                MediaViewer(data: source, password: password, quality: library.preferences.quality,
                            format: library.preferences.format, recognizedPages: doc.pages) { updated in
                    try await library.savePDF(updated, replacing: doc.id, expected: current.id)
                } onExport: { bytes, ext, share in
                    output = TransferItem(bytes: bytes, title: "Document", ext: ext, share: share)
                }.id(current.id)
            } else {
                DeletedPreview(data: source, password: password)
            }
        } else if let file = doc.current, !isMedia(file.ext), !doc.pages.isEmpty {
            ScrollView {
                Text(doc.pages.joined(separator: "\n\n")).textSelection(.enabled).padding()
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    private func passwordForm(_ doc: Document) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 18) {
                    WispBadge("lock.fill")
                    Text("Password-protected PDF").font(.title.bold()).tracking(-0.8)
                        .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    SecureField("Document password", text: $password).privacySensitive().wispField()
                    Text("After opening, recognized text and the preview thumbnail can be available inside the unlocked vault without this password.")
                        .font(.subheadline).foregroundStyle(WispStyle.secondary)
                        .lineSpacing(3).multilineTextAlignment(.center)
                    if let previewError { Text(previewError).font(.callout).foregroundStyle(.red) }
                    Button {
                        Task { await load(doc, with: password) }
                    } label: {
                        Text("Open document").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
                }
                .frame(maxWidth: 390).padding(WispStyle.Space.page)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func isMedia(_ ext: String) -> Bool { ext == "pdf" || UTType(filenameExtension: ext)?.conforms(to: .image) == true }

    private func load(_ doc: Document, with key: String = "") async {
        let token = library.session
        source = nil
        sourceVersion = nil
        previewError = nil
        requiresPassword = false
        password = key
        guard let file = doc.current else { previewError = "No file is attached."; return }
        do {
            guard file.byteCount <= 256 * 1024 * 1024 else { throw LibraryError.size }
            let original = try await library.vault.read(file.id)
            if isMedia(file.ext) {
                if file.ext == "pdf" { try await MediaWork.run { _ = try PDFTools.open(original, password: key) } }
                try library.requireOpen(token)
                guard library.state.document(id)?.current?.id == file.id else { return }
                sourceVersion = file.id
                source = original
                if !key.isEmpty && doc.pages.isEmpty { try await library.reprocess(doc.id, password: key) }
            } else {
                let pages: [String]
                if doc.pages.isEmpty { pages = try await DocumentProcessor.extract(data: original, extension: file.ext) }
                else { pages = doc.pages }
                let preview = try await MediaWork.run { try FileIO.textPDF(pages.joined(separator: "\n\n")) }
                try library.requireOpen(token)
                guard library.state.document(id)?.current?.id == file.id else { return }
                sourceVersion = file.id
                source = preview
            }
        } catch MediaFailure.locked {
            guard !Task.isCancelled, library.session == token, library.state.document(id)?.current?.id == file.id else { return }
            requiresPassword = true
            if !key.isEmpty { previewError = "Check the password and try again." }
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, library.session == token, library.state.document(id)?.current?.id == file.id else { return }
            previewError = "Preview unavailable. The original remains in the vault. Use Document actions to export it."
        }
    }

    private func makeSearchable(_ doc: Document) {
        guard let file = doc.current else { return }
        let token = library.session
        run {
            try library.requireOpen(token)
            progress = "Preparing searchable copy…"
            defer { progress = nil }
            guard file.byteCount <= 256 * 1024 * 1024 else { throw LibraryError.size }
            let bytes = try await library.vault.read(file.id)
            let pdf = try await DocumentProcessor.searchablePDF(data: bytes, extension: file.ext, password: password)
            try library.requireOpen(token)
            guard library.state.document(id)?.current?.id == file.id else { throw LibraryError.busy }
            output = TransferItem(bytes: pdf, title: doc.title, ext: "pdf")
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { self.error = (error as? LocalizedError)?.errorDescription ?? "Unable to finish the operation." }
        }
    }
    private func close() { browser.preview = nil }
}

private struct DeletedPreview: View {
    let data: Data
    let password: String
    @State private var prepared: Data?
    @State private var current = 0
    @State private var failed = false
    var body: some View {
        Group {
            if let prepared {
                PDFReader(data: prepared, password: password, recognizedPages: [], current: $current) { EmptyView() }
            } else if failed { Text("Restore this item to access the original.") }
            else { ProgressView() }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do { prepared = try await MediaWork.run { try PDFTools.asPDF(data, password: password) } }
            catch { failed = true }
        }
    }
}

private struct TextPanel: View {
    let pages: [String]
    @State private var copiedPage: Int?

    var body: some View {
        FormPanel(title: "Recognized text") {
            ForEach(Array(pages.enumerated()), id: \.offset) { i, page in
                if pages.count > 1 { SectionHeading("Page \(i + 1)") }
                Text(page).lineSpacing(4).textSelection(.enabled)
                if !page.isEmpty {
                    let copied = copiedPage == i
                    Button {
                        copiedPage = PrivateClipboard.copy(page) ? i : nil
                    } label: {
                        Label(copied ? "Copied" : "Copy text", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .contentTransition(.opacity)
                    }
                    .buttonStyle(WispButtonStyle())
                    .accessibilityLabel("Copy text")
                    .accessibilityValue(copied ? "Copied" : "")
                    .wispAnimation(.feedback, value: copied)
                }
            }
        }
        .task(id: copiedPage) {
            guard copiedPage != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copiedPage = nil
        }
    }
}

private struct VersionsView: View {
    let document: Document
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var item: TransferItem?
    @State private var issue: String?
    var body: some View {
        FormPanel(title: "Version history") {
            ForEach(Array(document.versions.enumerated().reversed()), id: \.offset) { i, file in
                VStack(alignment: .leading, spacing: 5) {
                    Text(i == 0 ? "Original" : "Version \(i + 1)").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(file.date.formatted() + " · " + ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file))
                        .font(.subheadline).foregroundStyle(WispStyle.secondary)
                }
                HStack {
                    Button("Export") {
                        Task {
                            do {
                                if file.byteCount > 64 * 1024 * 1024 {
                                    item = TransferItem(stream: try StreamingTransfer(files: [(document.title, file)]))
                                    return
                                }
                                item = TransferItem(bytes: try await library.vault.read(file.id), title: document.title, ext: file.ext)
                            } catch { issue = error.localizedDescription }
                        }
                    }
                    if file != document.current {
                        Button("Restore version") {
                            Task {
                                do {
                                    try await library.insert([file], replacing: document.id, expected: document.current?.id)
                                    dismiss()
                                } catch { issue = error.localizedDescription }
                            }
                        }
                    }
                }.buttonStyle(WispButtonStyle())
                if i > 0 { Divider().padding(.vertical, 4) }
            }
            if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
        }.sheet(item: $item) { TransferPanel(item: $0) }
    }
}

private struct Comparison: View {
    let document: Document
    let close: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        FormPanel(title: "Compare documents") {
            if let existing = library.state.active.first(where: { $0.id == document.similarID }) {
                Text(document.hash == existing.hash ? "These files match byte for byte." : "These documents may be related.")
                    .foregroundStyle(WispStyle.secondary)
                summary("Existing", existing)
                summary("Imported", document)
                ActionRow("Keep both", "doc.on.doc") { resolve(.both, existing) }
                ActionRow("Keep existing", "checkmark") { resolve(.existing, existing) }
                ActionRow("Replace with new version", "arrow.triangle.2.circlepath") { resolve(.replace, existing) }
                Text("Keeping the existing document or replacing it moves the extra copy to Recently Deleted. Replacement preserves the previous versions.")
                    .font(.footnote).lineSpacing(3).foregroundStyle(WispStyle.secondary)
            } else {
                Button("Keep this document") { resolve(.both, document) }.buttonStyle(WispButtonStyle())
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
    }

    private enum Decision { case both, existing, replace }
    private func resolve(_ choice: Decision, _ other: Document) {
        Task {
            do {
                try await library.update { state in
                    guard let latest = state.document(document.id), latest.deleted == nil,
                          latest.current == document.current, latest.similarID == document.similarID,
                          let existing = state.document(other.id), existing.deleted == nil,
                          existing.current == other.current else { throw LibraryError.busy }
                    if choice == .replace {
                        state.change([other.id]) { record in
                            for version in latest.versions { record.append(version) }
                        }
                    }
                    state.change([document.id]) {
                        $0.similarID = nil
                        $0.needsReview = $0.folderID == nil || $0.metadata.expirationNeedsConfirmation || $0.problem != nil
                        if choice != .both { $0.deleted = .now }
                    }
                }
                library.retryWork()
                library.refreshReminders()
                dismiss()
                if choice != .both { close() }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func summary(_ name: String, _ doc: Document) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.subheadline.weight(.medium)).foregroundStyle(WispStyle.secondary)
            Text(doc.title).font(.title3.bold()).tracking(-0.5).accessibilityAddTraits(.isHeader)
            Text(doc.folder + " · " + doc.created.formatted()).font(.subheadline)
            if let bytes = doc.current?.byteCount {
                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                    .font(.subheadline).foregroundStyle(WispStyle.secondary)
            }
            if !doc.pages.isEmpty {
                DisclosureGroup("Text") { Text(doc.pages.joined(separator: "\n\n")).textSelection(.enabled) }
            }
        }
        .wispCard()
    }
}
