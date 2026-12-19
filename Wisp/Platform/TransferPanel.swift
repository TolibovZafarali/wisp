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

#if os(macOS)
// Offer bytes on demand to the system share sheet. A file URL would require keeping
// a decrypted file around until the recipient reads it, including across a crash.
extension TransferItem: Transferable {
    private static func data(for ext: String) -> some TransferRepresentation<TransferItem> {
        let type = UTType(filenameExtension: ext) ?? .data
        return DataRepresentation(exportedContentType: type) { (item: TransferItem) in item.bytes }
            .exportingCondition { $0.stream == nil && $0.type == type }
            .suggestedFileName { $0.filename }
    }

    @TransferRepresentationBuilder<TransferItem>
    private static var imageTypes: some TransferRepresentation<TransferItem> {
        data(for: "jpg")
        data(for: "png")
        data(for: "heic")
        data(for: "heif")
        data(for: "tiff")
        data(for: "bmp")
        data(for: "webp")
    }

    static var transferRepresentation: some TransferRepresentation {
        imageTypes
        data(for: "pdf")
        data(for: "zip")
        data(for: "txt")
        data(for: "rtf")
        data(for: "doc")
        data(for: "docx")
        data(for: "xls")
        data(for: "xlsx")
        data(for: "csv")
    }
}
#endif

extension Library {
    func transfer(_ doc: Document, original: Bool = false, share: Bool = false) async throws -> TransferItem {
        let token = session
        try requireOpen(token)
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
        try requireOpen(token)
        var entries: [(String, Data)] = []
        let documents = state.active.filter { ids.contains($0.id) }
        guard documents.count == ids.count else { throw LibraryError.missing }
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
        try requireOpen(token)
        var sources = [Data]()
        var remaining = 180_000_000
        let documents = state.active.filter { ids.contains($0.id) }
        guard documents.count == ids.count else { throw LibraryError.missing }
        for item in documents.sorted(by: { $0.created < $1.created }) {
            guard let file = item.current else { throw LibraryError.missing }
            remaining -= file.byteCount
            guard remaining >= 0 else { throw LibraryError.size }
            sources.append(try await vault.read(file.id))
            try requireOpen(token)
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
    @State private var directShareFailed = false
    @State private var issue: String?
    var body: some View {
        if let stream = item.stream { StreamingTransferPanel(transfer: stream) }
        else { ordinary }
    }

    @ViewBuilder private var ordinary: some View {
        #if os(iOS)
        if item.share && !directShareFailed {
            NativeShare(item: item) { failed in
                if failed {
                    issue = "Could not share this copy. Choose another destination."
                    directShareFailed = true
                } else { dismiss() }
            }
        } else {
            options.sheet(isPresented: $sharing) {
                NativeShare(item: item) { failed in
                    sharing = false
                    if failed { issue = "Could not share this copy. Choose another destination." }
                }
            }
        }
        #else
        options
        #endif
    }

    private var options: some View {
        FormPanel(title: "Export") {
            QuietMessage(title: item.filename, message: ByteCountFormatter.string(fromByteCount: Int64(item.bytes.count), countStyle: .file))
            Text("This copy will be outside your encrypted vault.")
                .font(.subheadline).lineSpacing(3).foregroundStyle(WispStyle.secondary)
                .padding(.bottom, 8)
            Button { save = true } label: {
                Label("Save a copy", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
            }
            .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
            #if os(iOS)
            Button { sharing = true } label: { shareLabel }
                .buttonStyle(WispButtonStyle()).controlSize(.large)
            #else
            ShareLink(item: item, preview: SharePreview(item.filename)) { shareLabel }
                .buttonStyle(WispButtonStyle()).controlSize(.large)
            #endif
            ZStack {
                if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
            }
            .wispAnimation(.feedback, value: issue != nil)
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
        .fileExporter(isPresented: $save, document: item, contentType: item.type, defaultFilename: item.filename) { result in
            switch result {
            case .success: dismiss()
            case .failure: issue = "Could not save this file. Choose another location."
            }
        }
    }

    private var shareLabel: some View {
        Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
    }
}

#if os(iOS)
struct NativeShare: UIViewControllerRepresentable {
    let item: TransferItem
    let finish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let provider = NSItemProvider()
        provider.suggestedName = item.filename
        provider.registerDataRepresentation(forTypeIdentifier: item.type.identifier, visibility: .all) { [item] done in
            done(item.bytes, nil)
            return nil
        }
        let configuration = UIActivityItemsConfiguration(itemProviders: [provider])
        let controller = UIActivityViewController(activityItemsConfiguration: configuration)
        controller.completionWithItemsHandler = { _, _, _, error in finish(error != nil) }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
