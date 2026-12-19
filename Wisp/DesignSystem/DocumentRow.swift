import SwiftUI

struct FileThumbnail: View {
    let document: Document
    @Environment(Library.self) private var library
    var body: some View {
        let size = WispStyle.Icon.document
        Group {
            if library.preferences.hideThumbnails {
                Image(systemName: "doc").font(.title)
            } else if let data = document.thumbnail, let image = platformImage(data) {
                image.resizable().scaledToFit().saturation(0)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(WispStyle.separator, lineWidth: 0.6))
            } else if document.kind != .file {
                DocumentThumbnail(kind: document.kind)
            } else {
                Image(systemName: document.current?.ext == "pdf" ? "doc.richtext" : "doc.text")
                    .font(.system(size: 33, weight: .regular))
            }
        }.frame(width: size.width, height: size.height).accessibilityHidden(true)
    }

    private func platformImage(_ data: Data) -> Image? {
        #if os(iOS)
        UIImage(data: data).map { Image(uiImage: $0) }
        #else
        NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }
}

struct DocumentRow: View {
    @Environment(Library.self) private var library
    let document: Document
    var verticalInset = WispStyle.Space.rowInset
    var grid = false
    var selecting = false
    var selected = false
    let action: () -> Void
    @ScaledMetric(relativeTo: .headline) private var titleSize = WispStyle.Typography.document

    private var subtitle: String {
        if let deletion = document.deleted {
            if document.problem == "Deletion conflict" { return "Deletion conflict · Review" }
            if let end = LibraryState.restoreGraceEnd(library.restoredAt), Date.now < end,
               deletion < end.addingTimeInterval(-30 * 86400) { return "Retained until " + end.formatted(date: .abbreviated, time: .omitted) }
            let days = 30 - Int(min(30, max(0, Date().timeIntervalSince(deletion) / 86400)))
            return "\(days) days remaining"
        }
        let folder = document.folder.components(separatedBy: " / ").last ?? "Unfiled"
        return "\(folder) · \(document.dateLabel)"
    }

    var body: some View {
        Button(action: action) {
            let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
                AnyLayout(HStackLayout(spacing: WispStyle.Space.thumbnailGap))
            layout {
                if selecting && !grid { SelectionIndicator(selected: selected) }
                FileThumbnail(document: document)
                    .scaleEffect(grid ? 1.2 : 0.84)
                    .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                    .frame(maxWidth: grid ? .infinity : nil)
                    .frame(height: grid ? 104 : WispStyle.Icon.document.height)
                    .background {
                        if grid { WispStyle.rectangle.fill(WispStyle.surface) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if selecting && grid { SelectionIndicator(selected: selected).padding(9) }
                    }
                VStack(alignment: .leading, spacing: WispStyle.Space.textGap) {
                    Text(document.title).font(.system(size: titleSize, weight: .semibold)).tracking(-0.25)
                    Text(subtitle).font(WispStyle.Typography.detail).foregroundStyle(WispStyle.secondary)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, grid ? 0 : verticalInset)
            .contentShape(Rectangle())
            .wispAnimation(.change, value: selecting)
        }
        .buttonStyle(.wispPress)
        .accessibilityIdentifier("document." + (document.sampleKind?.rawValue ?? document.id.uuidString))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
