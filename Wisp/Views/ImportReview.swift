import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

/// Keep picker handles in memory until the import is submitted. Loading is still sequential.
struct ImportRequest {
    let names: [String]
    let folder: UUID?
    private(set) var photos: [PhotosPickerItem] = []
    private let action: @MainActor (Library, [String]) async throws -> Void

    @MainActor func commit(to library: Library, instructions: [String] = []) {
        library.perform { try await action(library, instructions) }
    }

    static func files(_ files: [URL], into folder: UUID?) -> Self {
        let names = files.map { $0.lastPathComponent.replacingOccurrences(of: #"[\p{C}]"#, with: " ", options: .regularExpression) }
        return Self(names: names, folder: folder) { library, instructions in
            await library.importFiles(files, into: folder, instructions: instructions)
        }
    }

    static func photos(_ items: [PhotosPickerItem], into folder: UUID?) -> Self {
        let names = items.indices.map { "Photo \($0 + 1)" }
        return Self(names: names, folder: folder, photos: items) { library, instructions in
            let token = library.session
            library.beginImport()
            defer { library.endImport(token) }
            var failures = 0
            for (index, item) in items.enumerated() {
                try library.requireOpen(token)
                library.activity = "Importing photo \(index + 1) of \(items.count)"
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw LibraryError.invalid }
                    try library.requireOpen(token)
                    guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                          let type = CGImageSourceGetType(image),
                          let ext = UTType(type as String)?.preferredFilenameExtension else { throw LibraryError.unsupported }
                    let text = instructions.indices.contains(index) ? instructions[index] : ""
                    try await library.importData(data, name: "Photo.\(ext)", into: folder, instructions: text)
                } catch { failures += 1 }
            }
            try library.requireOpen(token)
            library.activity = nil
            if failures > 0 { library.notice = "Could not import \(failures) photo(s). The originals are unchanged." }
        }
    }

    #if DEBUG
    static var examples: Self {
        let names = ["November statement.pdf", "December pay stub.pdf"]
        return Self(names: names, folder: nil) { library, instructions in
            guard library.fixture, instructions.count == names.count else { return }
            let token = library.session
            for (index, name) in names.enumerated() {
                try library.requireOpen(token)
                let pdf = try FileIO.textPDF("Fictional record\n\(name)")
                try await library.importData(pdf, name: name, instructions: instructions[index])
            }
        }
    }
    #endif
}

struct InstructionNotice: View {
    var body: some View {
        Text(Organizer.isModelAvailable
             ? "Instructions use on-device processing for this import only."
             : "Instructions stay encrypted in your vault until Apple Intelligence is available on this device.")
            .font(.footnote).foregroundStyle(WispStyle.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ImportReview: View {
    let request: ImportRequest
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var batch = ""
    @State private var custom = [Int: String]()
    @State private var expanded: Int?

    private var multiple: Bool { request.names.count > 1 }
    private var valid: Bool {
        InstructionField.isValid(batch) && custom.values.allSatisfy(InstructionField.isValid)
    }

    var body: some View {
        MediaPanel(title: "Review import", close: { dismiss() }) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if multiple {
                        Text("All documents").font(.title3.bold()).tracking(-0.35)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        fileLabel(0)
                    }
                    if let folder = request.folder {
                        Label(library.state.path(folder), systemImage: "folder")
                            .font(.subheadline).foregroundStyle(WispStyle.secondary)
                    }
                    InstructionField(text: $batch, identifier: "instructions.batch")
                    InstructionNotice()
                    if multiple {
                        SectionHeading("Individual documents")
                        Text("Choose a document to replace the batch instructions for that item.")
                            .font(.subheadline).foregroundStyle(WispStyle.secondary)
                            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        ForEach(request.names.indices, id: \.self) { index in
                            row(index)
                        }
                    }
                }
                .padding(.horizontal, WispStyle.Space.page)
                .padding(.top, 4).padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            Button {
                let shared = batch.trimmed
                let instructions = request.names.indices.map { index in
                    let text = custom[index]?.trimmed ?? ""
                    return text.isEmpty ? shared : text
                }
                request.commit(to: library, instructions: instructions)
                dismiss()
            } label: {
                Text(multiple ? "Import \(request.names.count) documents" : "Import document")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
            .disabled(!valid)
            .accessibilityIdentifier("import.confirm")
            .padding(.horizontal, WispStyle.Space.page)
            .padding(.vertical, 12)
        }
        #if os(iOS)
        .presentationDetents(multiple ? [.large] : [.medium, .large])
        #endif
    }

    private func fileLabel(_ index: Int) -> some View {
        HStack(spacing: 10) {
            if request.photos.indices.contains(index), !library.preferences.hideThumbnails {
                ImportPhoto(item: request.photos[index])
            } else {
                Image(systemName: request.photos.isEmpty ? "doc" : "photo")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 38, height: 38)
                    .background(multiple ? WispStyle.paper : WispStyle.surface, in: Circle())
                    .accessibilityHidden(true)
            }
            Text(request.names[index]).font(.body.weight(.semibold))
                .multilineTextAlignment(.leading).lineLimit(2).truncationMode(.middle)
                .privacySensitive()
        }
    }

    @ViewBuilder private func row(_ index: Int) -> some View {
        let value = custom[index] ?? ""
        Button {
            expanded = expanded == index ? nil : index
        } label: {
            HStack(spacing: 8) {
                fileLabel(index)
                Spacer()
                if !InstructionField.isValid(value) {
                    Text("Too long").font(.caption.bold()).foregroundStyle(.red)
                } else if !value.trimmed.isEmpty {
                    Text("Custom").font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(WispStyle.paper, in: Capsule())
                }
                Image(systemName: expanded == index ? "chevron.up" : "chevron.down").font(.caption.bold())
                    .foregroundStyle(WispStyle.secondary).accessibilityHidden(true)
            }
            .padding(.vertical, 10).padding(.leading, 10).padding(.trailing, 16)
            .frame(minHeight: WispStyle.minimumTap).wispSurface()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("import.item.\(index)")
        if expanded == index {
            let binding = Binding(get: { custom[index] ?? "" }, set: { custom[index] = $0 })
            InstructionField(text: binding, identifier: "instructions.\(index)")
            if !batch.trimmed.isEmpty {
                Text("Leave blank to use the batch instructions.")
                    .font(.footnote).foregroundStyle(WispStyle.secondary)
            }
        }
    }
}

private struct ImportPhoto: View {
    let item: PhotosPickerItem
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().saturation(0)
            } else { Image(systemName: "photo") }
        }
        .frame(width: 46, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
        .task {
            guard let data = try? await item.loadTransferable(type: Data.self), !Task.isCancelled else { return }
            thumbnail = try? await MediaWork.run {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceThumbnailMaxPixelSize: 156, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceCreateThumbnailFromImageAlways: true
                ] as CFDictionary)
            }
        }
    }
}
