import SwiftUI
import UniformTypeIdentifiers

struct StreamingTransfer: Sendable {
    let entries: [(String, UUID)]
    let byteCount: Int
    var filename: String { entries.count == 1 ? entries[0].0 : "Wisp export.zip" }

    init(files: [(String, FileVersion)]) throws {
        guard !files.isEmpty else { throw LibraryError.missing }
        var total = 0
        entries = try files.map { title, file in
            guard ShareInbox.supported.contains(file.ext), file.byteCount > 0,
                  Int.max - total >= file.byteCount else { throw LibraryError.invalid }
            total += file.byteCount
            return (DocumentTitle.exportStem(title) + "." + file.ext, file.id)
        }
        byteCount = total
    }
}

extension Vault {
    func writeTransfer(_ transfer: StreamingTransfer, to folder: URL) throws {
        let (keys, catalog) = try unlocked()
        guard folder.isFileURL else { throw VaultError.storage }
        let attributes = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { throw VaultError.storage }
        let filename = transfer.filename as NSString
        var destination = folder.appendingPathComponent(transfer.filename)
        var number = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            try Task.checkCancellation()
            destination = folder.appendingPathComponent("\(filename.deletingPathExtension) (\(number)).\(filename.pathExtension)")
            number += 1
        }
        if transfer.entries.count > 1 {
            try exportArchive(entries: transfer.entries, to: destination)
            return
        }
        guard let id = transfer.entries.first?.1, let size = catalog.sizes[id] else { throw VaultError.damaged }
        try VaultFiles.availableSpace(for: destination, needed: size)
        try VaultFiles.write(destination, plaintextExport: true) { output in
            try VaultBlob.read(files.object(id), id: id, secrets: keys, expected: size) { chunk in
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
            }
        }
    }
}

struct StreamingTransferPanel: View {
    let transfer: StreamingTransfer
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var picker = false
    @State private var job: Task<Void, Never>?
    @State private var issue: String?

    var body: some View {
        FormPanel(title: "Export") {
            QuietMessage(title: transfer.filename, message: ByteCountFormatter.string(fromByteCount: Int64(transfer.byteCount), countStyle: .file) + " of source files")
            Text("This large export saves directly to a folder outside the vault. Choose a private location. You can share the saved copy from there.")
            VStack(alignment: .leading, spacing: 12) {
                if saving {
                    ProgressView("Saving…").frame(maxWidth: .infinity, minHeight: 54)
                } else {
                    ActionRow("Choose folder", "folder") { picker = true }
                    if let issue { Text(issue).font(.callout).foregroundStyle(.red) }
                }
            }
            .disabled(saving)
            .wispAnimation(.feedback, value: saving)
            .wispAnimation(.feedback, value: issue != nil)
        }
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { issue = "Could not open that folder."; return }
            saving = true
            job = Task {
                defer { saving = false }
                let permitted = folder.startAccessingSecurityScopedResource()
                defer { if permitted { folder.stopAccessingSecurityScopedResource() } }
                do {
                    try await library.vault.writeTransfer(transfer, to: folder)
                    dismiss()
                } catch {
                    issue = (error as? VaultError)?.localizedDescription ?? "Could not save the copy. Choose another folder."
                }
            }
        }
        .onDisappear { job?.cancel() }
    }
}
