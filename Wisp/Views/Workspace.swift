import SwiftUI
import PhotosUI
import ImageIO
import UniformTypeIdentifiers

struct Workspace: View {
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser
    @State private var photos = [PhotosPickerItem]()

    var body: some View {
        @Bindable var nav = browser
        content
            .sheet(item: $nav.panel) { presentation in
                switch presentation.panel {
                case .scan:
                    ScanWorkspace(color: library.preferences.color, quality: library.preferences.quality) { original, edited in
                        try await library.scanned(original, edited: edited, into: nav.folderID)
                    }
                case .settings: SettingsView()
                case .folder(let folder): FolderEditor(folder: folder)
                case .edit(let doc): DetailsEditor(document: doc)
                case .filters: FilterPanel()
                case .move(let ids): MovePanel(ids: ids)
                case .detail(let id): DocumentDetail(id: id)
                case .transfer(let item): TransferPanel(item: item)
                }
            }
            .fileImporter(isPresented: $nav.pickFiles, allowedContentTypes: ShareInbox.types, allowsMultipleSelection: nav.replacing == nil) { result in
                let replacement = nav.replacing
                nav.replacing = nil
                switch result {
                case .success(let urls): Task { await library.importFiles(urls, replacing: replacement, into: nav.folderID) }
                case .failure(let error): library.report(error)
                }
            } onCancellation: { nav.replacing = nil }
            .photosPicker(isPresented: $nav.pickPhotos, selection: $photos, matching: .images, preferredItemEncoding: .current)
            .onChange(of: photos) { _, new in
                guard !new.isEmpty else { return }
                photos = []
                let token = library.session
                library.perform {
                    library.beginImport()
                    defer { library.endImport(token) }
                    var failures = 0
                    for (i, item) in new.enumerated() {
                        try library.requireOpen(token)
                        library.activity = "Importing photo \(i + 1) of \(new.count)"
                        do {
                            guard let data = try await item.loadTransferable(type: Data.self) else { throw LibraryError.invalid }
                            try library.requireOpen(token)
                            guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                                  let type = CGImageSourceGetType(image),
                                  let ext = UTType(type as String)?.preferredFilenameExtension else { throw LibraryError.unsupported }
                            try await library.importData(data, name: "Photo.\(ext)", into: nav.folderID)
                        } catch { failures += 1 }
                    }
                    try library.requireOpen(token)
                    library.activity = nil
                    if failures > 0 { library.notice = "Could not import \(failures) photo(s). The originals are unchanged." }
                }
            }
            .alert("Delete folder?", isPresented: Binding(get: { nav.deletingFolder != nil }, set: { if !$0 { nav.deletingFolder = nil } }),
                   presenting: nav.deletingFolder) { folder in
                Button("Delete folder", role: .destructive) {
                    library.perform {
                        try await library.update { try $0.removeFolder(folder.id) }
                        if nav.folderID == folder.id { nav.go(.folders, folder: folder.parent) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Documents and subfolders will move up one level. No documents will be deleted.") }
            .alert("Delete permanently?", isPresented: Binding(get: { !nav.purging.isEmpty }, set: { if !$0 { nav.purging = [] } }),
                   presenting: nav.purging) { ids in
                Button("Delete forever", role: .destructive) {
                    library.purge(ids)
                    nav.finishSelection()
                    nav.preview = nil
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("This removes all versions of the selected documents from this library. This cannot be undone.") }
    }

    @ViewBuilder private var content: some View {
        #if os(macOS)
        HSplitView {
            DesktopSidebar().frame(minWidth: 164, idealWidth: 202, maxWidth: 280)
            HomeView().frame(minWidth: 296, idealWidth: 388)
            Group {
                if let id = browser.preview, library.state.document(id) != nil {
                    DocumentDetail(id: id, embedded: true).id(id)
                } else {
                    Text("Select a document to preview").foregroundStyle(WispStyle.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(minWidth: 340, idealWidth: 520)
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await library.importFiles(urls.filter(\.isFileURL), into: browser.folderID) }
            return urls.contains(where: \.isFileURL)
        }
        #else
        @Bindable var nav = browser
        HomeView()
            .fullScreenCover(isPresented: Binding(get: { nav.preview != nil }, set: { if !$0 { nav.preview = nil } })) {
                if let id = nav.preview { DocumentDetail(id: id) }
            }
            .sensoryFeedback(.selection, trigger: nav.destination)
            .sensoryFeedback(.success, trigger: library.state.documents.count) { old, new in new > old }
        #endif
    }
}

#if os(macOS)
struct DesktopSidebar: View {
    @Environment(Library.self) var library
    @Environment(Browser.self) var browser

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Wisp").font(.system(size: 32, weight: .bold)).padding(.bottom, 8)
            Button { browser.pickFiles = true } label: {
                Label("Import", systemImage: "plus").frame(maxWidth: .infinity)
            }.buttonStyle(MediaButtonStyle(primary: true))
            Button { browser.show(.scan) } label: {
                Label("Scan", systemImage: "doc.viewfinder").frame(maxWidth: .infinity)
            }.buttonStyle(MediaButtonStyle()).accessibilityIdentifier("scan")
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Destination.allCases) { page in
                        if page != .review || library.state.active.contains(where: \.needsReview) {
                            Button { browser.go(page) } label: {
                                HStack {
                                    Image(systemName: page.symbol).frame(width: 20)
                                    Text(page.rawValue).fontWeight(browser.destination == page ? .bold : .regular)
                                    Spacer()
                                }.padding(.vertical, 10).padding(.horizontal, 8).contentShape(Rectangle())
                                    .background(browser.destination == page ? Color(white: 0.94) : .white, in: WispStyle.rectangle)
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("navigation." + page.rawValue.lowercased())
                        }
                    }
                    Divider().padding(.vertical, 10)
                    ForEach(library.state.folders.filter { $0.parent == nil }.sorted { $0.name < $1.name }) { folder in
                        Button { browser.go(.folders, folder: folder.id) } label: {
                            Label(folder.name, systemImage: folder.icon).padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .contextMenu { FolderMenu(folder: folder) }
                    }
                }
            }
            Divider()
            HStack {
                Button { browser.show(.settings) } label: { Label("Settings", systemImage: "gearshape") }.buttonStyle(.plain)
                Spacer()
                MediaIcon("Lock vault", "lock") { library.lock() }
            }
        }.padding(16).background(.white)
    }
}
#endif
