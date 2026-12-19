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
            DesktopSidebar().frame(minWidth: 188, idealWidth: 212, maxWidth: 236)
            HomeView().frame(minWidth: 296, idealWidth: 370, maxWidth: 398)
            Group {
                if let id = browser.preview, library.state.document(id) != nil {
                    DocumentDetail(id: id, embedded: true).id(id)
                } else {
                    VStack(spacing: 20) {
                        VaultArtwork().frame(maxWidth: 250)
                        Text("Select a document to preview")
                            .font(.title3.weight(.semibold)).tracking(-0.3)
                            .multilineTextAlignment(.center)
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(WispStyle.surface, in: RoundedRectangle(cornerRadius: 25))
                    .padding(16)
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
    @Namespace private var activeRow

    var body: some View {
        @Bindable var nav = browser
        let folders = library.state.folders.filter { $0.parent == nil }.sorted { $0.name < $1.name }
        VStack(alignment: .leading, spacing: 8) {
            WispWordmark(size: 28).padding(.leading, 6).padding(.top, 4).padding(.bottom, 14)
            Button { browser.pickFiles = true } label: {
                Label("Import", systemImage: "plus").frame(maxWidth: .infinity)
            }.buttonStyle(WispButtonStyle(primary: true))
            Button { browser.show(.scan) } label: {
                Label("Scan", systemImage: "doc.viewfinder").frame(maxWidth: .infinity)
            }.buttonStyle(WispButtonStyle()).accessibilityIdentifier("scan")
            Toggle("Review imports", isOn: $nav.reviewImports)
                .toggleStyle(CheckStyle())
                .padding(.horizontal, 8)
                .help("Review files and photos to add optional filing instructions before import.")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Destination.allCases) { page in
                        if page != .review || library.state.active.contains(where: \.needsReview) {
                            sidebarItem(page.rawValue, symbol: page.symbol,
                                        selected: browser.destination == page && browser.folderID == nil) {
                                browser.go(page)
                            }
                            .accessibilityIdentifier("navigation." + page.rawValue.lowercased())
                        }
                    }
                    if !folders.isEmpty {
                        Text("My folders").font(.subheadline.weight(.semibold))
                            .foregroundStyle(WispStyle.secondary).accessibilityAddTraits(.isHeader)
                            .padding(.leading, 10).padding(.top, 20).padding(.bottom, 4)
                        ForEach(folders) { folder in
                            sidebarItem(folder.name, symbol: folder.icon, selected: browser.folderID == folder.id) {
                                browser.go(.folders, folder: folder.id)
                            }
                            .contextMenu { FolderMenu(folder: folder) }
                        }
                    }
                }
                .wispAnimation(.navigation, value: browser.destination)
                .wispAnimation(.navigation, value: browser.folderID)
            }
            Divider()
            HStack {
                sidebarItem("Settings", symbol: "gearshape", selected: false) { browser.show(.settings) }
                MediaIcon("Lock vault", "lock") { library.lock() }
            }
        }.padding(16).background(WispStyle.paper)
    }

    private func sidebarItem(_ name: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).symbolVariant(selected ? .fill : .none)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 20).accessibilityHidden(true)
                Text(name).fontWeight(selected ? .semibold : .regular).multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .background {
                if selected {
                    WispStyle.rectangle.fill(WispStyle.surface)
                        .matchedGeometryEffect(id: "selection", in: activeRow)
                        .transition(.identity)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.wispPress)
        .zIndex(selected ? 0 : 1)
        .transition(.identity)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
