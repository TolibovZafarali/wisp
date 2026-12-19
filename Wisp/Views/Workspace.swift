import SwiftUI
import PhotosUI

struct Workspace: View {
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser
    @State private var photos = [PhotosPickerItem]()
    @Binding var incomingFiles: [URL]

    var body: some View {
        @Bindable var nav = browser
        content
            .sheet(item: $nav.panel) { presentation in
                switch presentation.panel {
                case .scan:
                    ScanWorkspace(color: library.preferences.color, quality: library.preferences.quality) { original, edited, instructions in
                        try await library.scanned(original, edited: edited, into: nav.folderID, instructions: instructions)
                    }
                case .reviewImport(let request): ImportReview(request: request)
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
                case .success(let urls):
                    if let replacement {
                        library.perform { await library.importFiles(urls, replacing: replacement) }
                    } else {
                        start(.files(urls, into: nav.folderID))
                    }
                case .failure(let error): library.report(error)
                }
            } onCancellation: { nav.replacing = nil }
            .photosPicker(isPresented: $nav.pickPhotos, selection: $photos, selectionBehavior: .ordered,
                          matching: .images, preferredItemEncoding: .current)
            .onChange(of: photos) { _, new in
                guard !new.isEmpty else { return }
                photos = []
                start(.photos(new, into: nav.folderID))
            }
            .task(id: incomingReady) {
                guard incomingReady else { return }
                // Finder can deliver one open event per file. Review them as a batch.
                if nav.reviewImports { try? await Task.sleep(for: .milliseconds(100)) }
                guard !Task.isCancelled, incomingReady else { return }
                let files = incomingFiles
                incomingFiles.removeAll()
                start(.files(files, into: nil))
            }
            #if DEBUG
            .onAppear {
                if library.fixture && ProcessInfo.processInfo.arguments.contains("-WispImportReview") {
                    nav.reviewImports = true
                    start(.examples)
                }
            }
            #endif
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

    private var incomingReady: Bool {
        guard !incomingFiles.isEmpty, library.phase == .open else { return false }
        if !browser.reviewImports { return true }
        #if os(iOS)
        if browser.preview != nil { return false }
        #endif
        return browser.panel == nil && !browser.pickFiles && !browser.pickPhotos
    }

    private func start(_ request: ImportRequest) {
        guard !request.names.isEmpty, library.phase == .open else { return }
        if browser.reviewImports { browser.show(.reviewImport(request)) }
        else { request.commit(to: library) }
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
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty, browser.panel == nil else { return false }
            start(.files(files, into: browser.folderID))
            return true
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
        @Bindable var nav = browser
        VStack(alignment: .leading, spacing: 12) {
            Text("Wisp").font(.system(size: 32, weight: .bold)).padding(.bottom, 8)
            Button { browser.pickFiles = true } label: {
                Label("Import", systemImage: "plus").frame(maxWidth: .infinity)
            }.buttonStyle(MediaButtonStyle(primary: true))
            Button { browser.show(.scan) } label: {
                Label("Scan", systemImage: "doc.viewfinder").frame(maxWidth: .infinity)
            }.buttonStyle(MediaButtonStyle()).accessibilityIdentifier("scan")
            Toggle("Review imports", isOn: $nav.reviewImports)
                .toggleStyle(CheckStyle())
                .help("Review files and photos to add optional filing instructions before import.")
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
