import SwiftUI

private struct RowSeparator: View {
    @Environment(\.pixelLength) private var pixel

    var body: some View {
        WispStyle.separator.frame(height: pixel)
            .padding(.leading, WispStyle.Icon.document.width + WispStyle.Space.thumbnailGap)
    }
}

struct DocumentCell: View {
    @Environment(Browser.self) var browser
    @Environment(Library.self) var library
    let document: Document
    var inset: CGFloat = 13
    var divider = true

    var body: some View {
        VStack(spacing: 0) {
            DocumentRow(document: document, verticalInset: inset, grid: browser.grid,
                        selecting: browser.selecting, selected: browser.selected.contains(document.id)) {
                #if os(macOS)
                if NSEvent.modifierFlags.contains(.command) {
                    if !browser.selecting, let current = browser.preview { browser.selected.insert(current) }
                    browser.selecting = true
                }
                #endif
                if browser.selecting {
                    if !browser.selected.insert(document.id).inserted { browser.selected.remove(document.id) }
                } else {
                    browser.preview = document.id
                }
            }
            #if os(macOS)
            .padding(.horizontal, 8)
            .padding(.vertical, browser.grid ? 8 : 0)
            .background {
                let previewing = browser.preview == document.id
                WispStyle.rectangle.fill(WispStyle.surface)
                    .opacity(previewing ? 1 : 0)
                    .wispAnimation(.feedback, value: previewing)
            }
            #endif
            .contextMenu {
                if document.deleted != nil {
                    Button("Restore", systemImage: "arrow.uturn.backward") { library.change([document.id]) { $0.deleted = nil } }
                    Button("Delete forever", systemImage: "trash", role: .destructive) { browser.purging = [document.id] }
                } else {
                    Button("View document", systemImage: "doc") { browser.preview = document.id }
                    Button("Edit details", systemImage: "pencil") { browser.show(.edit(document)) }
                    Button(document.favorite ? "Remove favorite" : "Favorite", systemImage: "star") { library.favorite(document.id) }
                    Button("Move", systemImage: "folder") { browser.show(.move([document.id])) }
                    Button("Duplicate", systemImage: "plus.square.on.square") { library.duplicate(document.id) }
                    Button("Share original", systemImage: "square.and.arrow.up") {
                        library.perform {
                            let item = try await library.transfer(document, original: true, share: true)
                            browser.show(.transfer(item))
                        }
                    }
                    Button("Select", systemImage: "checkmark.square") { browser.selected = [document.id]; browser.selecting = true }
                    Button("Delete", systemImage: "trash", role: .destructive) { library.change([document.id]) { $0.deleted = .now } }
                }
            }
            if divider && !browser.grid { RowSeparator() }
        }
    }
}

struct FolderMenu: View {
    let folder: Folder
    @Environment(Browser.self) var browser
    @Environment(Library.self) var library

    var body: some View {
        Button("Edit folder", systemImage: "pencil") { browser.show(.folder(folder)) }
        Button("Add subfolder", systemImage: "folder.badge.plus") { browser.show(.folder(Folder(name: "", parent: folder.id))) }
        Button(folder.favoriteOrder == nil ? "Favorite" : "Remove favorite", systemImage: "star") { library.favorite(folder.id) }
        Button("Delete folder", systemImage: "trash", role: .destructive) { browser.deletingFolder = folder }
    }
}

struct FolderRow: View {
    let folder: Folder
    @Environment(Browser.self) var browser
    var body: some View {
        VStack(spacing: 0) {
            Button {
                browser.go(.folders, folder: folder.id)
            } label: {
                let layout = browser.grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
                    AnyLayout(HStackLayout(spacing: WispStyle.Space.thumbnailGap))
                layout {
                    Image(systemName: folder.icon)
                        .font(.system(size: browser.grid ? 36 : 21, weight: .medium))
                        .frame(minWidth: 44, maxWidth: browser.grid ? .infinity : 44,
                               minHeight: browser.grid ? 104 : 44)
                        .background {
                            if browser.grid { WispStyle.rectangle.fill(WispStyle.surface) }
                            else { Circle().fill(WispStyle.surface) }
                        }
                        .accessibilityHidden(true)
                    Text(folder.name).font(.headline).tracking(-0.2).multilineTextAlignment(.leading)
                    if !browser.grid {
                        Spacer()
                        if folder.favoriteOrder != nil { Image(systemName: "star.fill").font(.caption) }
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                            .foregroundStyle(WispStyle.secondary).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, browser.grid ? 0 : 11)
                #if os(macOS)
                .padding(.horizontal, 8)
                .padding(.vertical, browser.grid ? 8 : 0)
                #endif
                .contentShape(Rectangle())
            }
            .buttonStyle(.wispPress).contextMenu { FolderMenu(folder: folder) }
            .accessibilityIdentifier("folder." + folder.name)
            if !browser.grid { RowSeparator() }
        }
    }
}

struct FavoriteRows: View {
    let documents: [Document]
    let folders: [Folder]
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser

    var body: some View {
        let docs = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        let nodes = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        let ordered = documents.map { ($0.id, $0.favoriteOrder ?? 0) } + folders.map { ($0.id, $0.favoriteOrder ?? 0) }
        let ids = ordered.sorted { $0.1 < $1.1 }.map(\.0)
        ForEach(Array(ids.enumerated()), id: \.element) { i, id in
            HStack {
                if let doc = docs[id] { DocumentCell(document: doc, divider: i + 1 < ids.count) }
                else if let node = nodes[id] { FolderRow(folder: node) }
                if !browser.grid && !browser.selecting && ids.count > 1 {
                    Menu {
                        Button("Move up") { shift(ids, i, i - 1) }.disabled(i == 0)
                        Button("Move down") { shift(ids, i, i + 1) }.disabled(i + 1 >= ids.count)
                        Button("Remove favorite") { library.favorite(id) }
                    } label: {
                        MediaGlyph("line.3.horizontal")
                    }.plainMenu().accessibilityLabel("Reorder favorite")
                }
            }
        }
    }

    private func shift(_ ids: [UUID], _ start: Int, _ end: Int) {
        guard ids.indices.contains(end) else { return }
        var order = ids
        order.swapAt(start, end)
        library.reorder(order)
    }
}

struct SelectionBar: View {
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser
    let ids: Set<UUID>
    var body: some View {
        HStack(spacing: 4) {
            if browser.destination == .trash {
                Button("Restore") {
                    library.change(ids) { $0.deleted = nil }
                    browser.finishSelection()
                }
                Spacer(minLength: 0)
                Button("Delete forever") { browser.purging = ids }.foregroundStyle(.red)
            } else {
                Button("Move") { browser.show(.move(ids)) }
                Spacer(minLength: 0)
                Button("Merge") {
                    library.perform {
                        try await library.merge(ids)
                        browser.finishSelection()
                        browser.go(.home)
                    }
                }.disabled(ids.count < 2)
                Spacer(minLength: 0)
                Button("Export") {
                    library.perform {
                        let item = try await library.exportSelection(ids)
                        browser.show(.transfer(item))
                    }
                }
                Spacer(minLength: 0)
                MediaIcon("Delete", "trash") {
                    library.change(ids) { $0.deleted = .now }
                    browser.finishSelection()
                }.foregroundStyle(.red)
            }
        }
        .font(.subheadline.weight(.semibold)).buttonStyle(SelectionActionStyle())
        .disabled(ids.isEmpty)
        .padding(.horizontal, 16).frame(minHeight: 56)
        .background(WispStyle.surface, in: Capsule())
        .padding(.vertical, 10)
    }
}

private struct SelectionActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.42)
            .wispAnimation(.feedback, value: enabled)
            .wispPressed(configuration.isPressed)
    }
}
