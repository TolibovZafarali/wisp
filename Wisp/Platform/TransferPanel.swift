import SwiftUI
import UniformTypeIdentifiers

struct TransferItem: FileDocument, Identifiable {
    let id = UUID()
    let bytes: Data
    let stream: StreamingTransfer?
    let filename: String
    let share: Bool
    var type: UTType { UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data }
    static var readableContentTypes: [UTType] { [.data] }

    init(bytes: Data, title: String, ext: String, share: Bool = false) {
        stream = nil
        self.bytes = bytes
        filename = DocumentTitle.exportStem(title) + "." + ext.lowercased().filter { $0.isLetter || $0.isNumber }
        self.share = share
    }
    init(stream: StreamingTransfer) {
        self.stream = stream
        filename = stream.filename
        bytes = Data()
        share = false
    }

    init(configuration: ReadConfiguration) throws { throw LibraryError.unsupported }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

extension Library {
    func transfer(_ doc: Document, original: Bool = false, share: Bool = false) async throws -> TransferItem {
        let token = session
        guard let version = original ? doc.versions.first : doc.current else { throw LibraryError.missing }
        if version.byteCount > 64 * 1024 * 1024 {
            return TransferItem(stream: try StreamingTransfer(files: [(doc.title, version)]))
        }
        let data = try await vault.read(version.id)
        try requireOpen(token)
        return TransferItem(bytes: data, title: doc.title, ext: version.ext, share: share)
    }

    func exportSelection(_ ids: Set<UUID>) async throws -> TransferItem {
        let token = session
        var entries: [(String, Data)] = []
        let documents = state.active.filter { ids.contains($0.id) }
        if documents.count == 1, let document = documents.first { return try await transfer(document) }
        let batch = try StreamingTransfer(files: documents.map { doc in
            guard let file = doc.current else { throw LibraryError.missing }
            return (doc.title, file)
        })
        if batch.byteCount > 64 * 1024 * 1024 { return TransferItem(stream: batch) }
        for item in documents {
            let document = try await transfer(item)
            entries.append((document.filename, document.bytes))
        }
        let data = try await MediaWork.run { [entries] in try WispZIP.archive(entries) }
        try requireOpen(token)
        return TransferItem(bytes: data, title: "Wisp export", ext: "zip")
    }

    func merge(_ ids: Set<UUID>) async throws {
        let token = session
        var sources = [Data]()
        var remaining = 180_000_000
        for item in state.active.filter({ ids.contains($0.id) }).sorted(by: { $0.created < $1.created }) {
            guard let file = item.current else { throw LibraryError.missing }
            remaining -= file.byteCount
            guard remaining >= 0 else { throw LibraryError.size }
            sources.append(try await vault.read(file.id))
        }
        guard sources.count >= 2 else { throw LibraryError.missing }
        let data = try await MediaWork.run { [sources] in try PDFTools.merge(sources) }
        try requireOpen(token)
        try await importData(data, name: "Combined.pdf")
    }
}

struct TransferPanel: View {
    let item: TransferItem
    @Environment(\.dismiss) private var dismiss
    @State private var save = false
    @State private var sharing = false
    @State private var file: URL?
    @State private var preparing: Task<Void, Never>?
    @State private var issue: String?
    var body: some View {
        if let stream = item.stream { StreamingTransferPanel(transfer: stream) }
        else { ordinary }
    }

    @ViewBuilder private var ordinary: some View {
        #if os(iOS)
        if item.share {
            NativeShare(item: item) { dismiss() }
        } else { options.sheet(isPresented: $sharing) { NativeShare(item: item) { sharing = false } } }
        #else
        options
        #endif
    }

    private var options: some View {
        FormPanel(title: "Export") {
            QuietMessage(title: item.filename, message: ByteCountFormatter.string(fromByteCount: Int64(item.bytes.count), countStyle: .file))
            Text("This copy will be outside your encrypted vault.").foregroundStyle(WispStyle.secondary)
            ActionRow("Save a copy", "square.and.arrow.down") { save = true }
            #if os(iOS)
            ActionRow("Share", "square.and.arrow.up") { sharing = true }
            #else
            if let file {
                ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up") }
                    .buttonStyle(MediaButtonStyle())
            } else {
                ActionRow("Prepare for sharing", "square.and.arrow.up") { prepare() }
            }
            #endif
            if let issue { Text(issue) }
        }
        .task {
            #if os(macOS)
            if item.share { prepare() }
            #endif
        }
        .fileExporter(isPresented: $save, document: item, contentType: item.type, defaultFilename: item.filename) { result in
            switch result {
            case .success: dismiss()
            case .failure: issue = "Could not save this file. Choose another location."
            }
        }
        .onDisappear {
            preparing?.cancel()
            if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        }
    }
    private func prepare() {
        guard preparing == nil else { return }
        preparing = Task {
            defer { preparing = nil }
            do {
                let url = try await Task.detached { [item] in try TemporaryOutput.create(item.bytes, name: item.filename) }.value
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    return
                }
                file = url
            } catch { issue = "Could not prepare a private temporary copy." }
        }
    }
}

#if os(iOS)
struct NativeShare: UIViewControllerRepresentable {
    let item: TransferItem
    let finish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let provider = NSItemProvider()
        provider.suggestedName = item.filename
        provider.registerDataRepresentation(forTypeIdentifier: item.type.identifier, visibility: .all) { [item] done in
            done(item.bytes, nil)
            return nil
        }
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { _, _, _, _ in finish() }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
