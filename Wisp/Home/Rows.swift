import SwiftUI

struct DocumentCell: View {
    @Environment(Browser.self) var browser
    @Environment(Library.self) var library
    @Environment(\.pixelLength) var pixel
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
            }.background(browser.preview == document.id ? Color(white: 0.95) : .white)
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
            if divider && !browser.grid { WispStyle.separator.frame(height: pixel) }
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
    @Environment(\.pixelLength) var pixel
    var body: some View {
        VStack(spacing: 0) {
            Button {
                browser.go(.folders, folder: folder.id)
            } label: {
                let layout = browser.grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
                    AnyLayout(HStackLayout(spacing: 16))
                layout {
                    Image(systemName: folder.icon).font(.system(size: 26)).frame(width: 44, height: 38)
                    Text(folder.name).font(.headline).multilineTextAlignment(.leading)
                    if !browser.grid {
                        Spacer()
                        if folder.favoriteOrder != nil { Image(systemName: "star.fill").font(.caption) }
                        Image(systemName: "chevron.right").font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12).contentShape(Rectangle())
            }
            .buttonStyle(.plain).contextMenu { FolderMenu(folder: folder) }
            .accessibilityIdentifier("folder." + folder.name)
            if !browser.grid { WispStyle.separator.frame(height: pixel) }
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
                if let doc = docs[id] { DocumentCell(document: doc) }
                else if let node = nodes[id] { FolderRow(folder: node) }
                if !browser.grid && !browser.selecting && ids.count > 1 {
                    Menu {
                        Button("Move up") { shift(ids, i, i - 1) }.disabled(i == 0)
                        Button("Move down") { shift(ids, i, i + 1) }.disabled(i + 1 >= ids.count)
                        Button("Remove favorite") { library.favorite(id) }
                    } label: {
                        Image(systemName: "line.3.horizontal").frame(width: 44, height: 44)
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
    var body: some View {
        let ids = browser.selected
        HStack {
            if browser.destination == .trash {
                Button("Restore") {
                    library.change(ids) { $0.deleted = nil }
                    browser.finishSelection()
                }
                Spacer()
                Button("Delete forever") { browser.purging = ids }
            } else {
                Button("Move") { browser.show(.move(ids)) }
                Spacer()
                Button("Merge") {
                    library.perform {
                        try await library.merge(ids)
                        browser.finishSelection()
                        browser.go(.home)
                    }
                }.disabled(ids.count < 2)
                Spacer()
                Button("Export") {
                    library.perform {
                        let item = try await library.exportSelection(ids)
                        browser.show(.transfer(item))
                    }
                }
                Spacer()
                MediaIcon("Delete", "trash") {
                    library.change(ids) { $0.deleted = .now }
                    browser.finishSelection()
                }
            }
        }
        .font(.subheadline.weight(.medium)).buttonStyle(SelectionActionStyle())
        .disabled(ids.isEmpty).padding(.horizontal, 12).frame(minHeight: 56).wispOutline().padding(.vertical, 10)
    }
}

private struct SelectionActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}
