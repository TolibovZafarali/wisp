import SwiftUI

struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(Browser.self) private var browser
    @FocusState private var searchFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = WispStyle.Typography.title
    @Environment(\.pixelLength) private var pixel
    @Environment(\.dynamicTypeSize) private var textSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSize
    #endif
    @State private var results: [UUID]?
    @State private var suggestions: [String] = []
    @State private var searching = false

    private var scrollsHeader: Bool {
        #if os(iOS)
        verticalSize == .compact || textSize.isAccessibilitySize
        #else
        false
        #endif
    }

    private var main: Bool { browser.destination == .home }
    private var searchingText: Bool { !browser.query.trimmed.isEmpty }
    private var controlsTransition: AnyTransition { .asymmetric(insertion: .opacity, removal: .identity) }

    private var title: String {
        if let folder = library.state.folder(browser.folderID) { return folder.name }
        return browser.destination.rawValue
    }

    private var section: String? {
        if searchingText || browser.filters.isActive { return "Results" }
        if main && library.state.documents.contains(where: { $0.deleted == nil }) { return "Recent" }
        return nil
    }

    private var searchKey: String {
        [browser.query, browser.destination.rawValue, browser.folderID?.uuidString ?? "",
         String(library.generation), browser.sorting.rawValue, String(describing: browser.filters)].joined(separator: "|")
    }

    var body: some View {
        GeometryReader { visible in
            VStack(spacing: 0) {
                content.frame(maxHeight: visible.size.height).layoutPriority(1)
                Spacer(minLength: 0)
                ZStack(alignment: .bottom) {
                    if browser.selecting {
                        let ids = browser.visibleSelection(in: library.state, results: results)
                        SelectionBar(ids: ids)
                            .transition(controlsTransition)
                            .onChange(of: ids != browser.selected, initial: true) { _, stale in
                                if stale { browser.selected = [] }
                            }
                    }
                    #if os(iOS)
                    if !browser.selecting {
                        BottomNavigation(selection: browser.tab) { item in
                            searchFocused = false
                            browser.go(item == .home ? .home : item == .folders ? .folders : .favorites)
                        } onScan: { browser.show(.scan) }
                        .transition(controlsTransition)
                    }
                    #endif
                }
                .wispAnimation(.change, value: browser.selecting)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .clipped()
        .padding(.horizontal, WispStyle.Space.page)
        .foregroundStyle(WispStyle.ink)
        .background(WispStyle.paper.ignoresSafeArea())
        .task(id: searchKey) { await search() }
        .onChange(of: browser.searchSignal) { searchFocused = true }
    }

    private func search() async {
        guard searchingText else { results = nil; suggestions = []; searching = false; return }
        searching = true
        results = nil
        suggestions = []
        do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
        let records = browser.scoped(library.state).map(\.record)
        let query = browser.query
        let prefs = library.preferences
        var ids = await SearchEngine.search(query, in: records, family: prefs.family)
        guard !Task.isCancelled else { return }
        if prefs.localModel, ids.count > 1, query.split(separator: " ").count >= 4 {
            results = ids
            searching = false
            ids = await SearchEngine.search(query, in: records, family: prefs.family, useModel: true)
            guard !Task.isCancelled else { return }
        }
        let hints = ids.isEmpty ? await Self.suggestions(query, in: records) : []
        guard !Task.isCancelled else { return }
        results = ids
        suggestions = hints
        searching = false
    }

    @concurrent private static func suggestions(_ query: String, in records: [SearchRecord]) async -> [String] {
        SearchEngine.suggestions(query, in: records)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !scrollsHeader { header }
            GeometryReader { viewport in
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Color.clear.frame(height: 0).id("start")
                            if scrollsHeader { header }
                            if main && !searchingText && !browser.filters.isActive &&
                                library.state.active.contains(where: \.needsReview) {
                                ActionRow("Needs Review", "tray") { browser.go(.review) }
                                    .padding(.top, 12)
                            }
                            if let section, !(scrollsHeader && searchFocused) {
                                Text(section)
                                    .font(WispStyle.Typography.section).tracking(-0.45)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.top, WispStyle.Space.sectionTop)
                                    .padding(.bottom, WispStyle.Space.sectionBottom)
                            }
                            rows(height: viewport.size.height)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollIndicators(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: browser.destination) { reader.scrollTo("start", anchor: .top) }
                    .onChange(of: browser.folderID) { reader.scrollTo("start", anchor: .top) }
                    .onChange(of: browser.query) { reader.scrollTo("start", anchor: .top) }
                    .refreshable { await library.drainInbox(); library.retryWork(); await library.synchronize() }
                }
            }.clipped()
        }
    }

    private var header: some View {
        @Bindable var nav = browser
        return VStack(alignment: .leading, spacing: 0) {
            if !searchFocused || !scrollsHeader {
                HStack(spacing: 4) {
                    if browser.folderID != nil || [.review,.opened,.trash].contains(browser.destination) {
                        MediaIcon("Back", "chevron.left") {
                            if let node = library.state.folder(nav.folderID) { nav.go(.folders, folder: node.parent) }
                            else { nav.go(.home) }
                        }
                    }
                    #if os(iOS)
                    if main {
                        WispWordmark(size: min(titleSize, 56))
                    } else {
                        pageTitle.font(.title.bold())
                    }
                    #else
                    pageTitle.font(.system(size: 26, weight: .bold))
                    #endif
                    Spacer(minLength: 0)
                    if browser.destination == .folders {
                        MediaIcon("New folder", "folder.badge.plus") { nav.show(.folder(Folder(name: "", parent: nav.folderID))) }
                    }
                    LibraryMenu()
                }.padding(.bottom, WispStyle.Space.headerBottom)
            }
            HStack(spacing: 8) {
                DocumentSearchField(query: $nav.query, focused: $searchFocused)
                if searchingText || browser.filters.isActive {
                    MediaIcon("Filter", "line.3.horizontal.decrease") { browser.show(.filters) }
                }
            }
            if let status = library.activity ?? library.processing {
                Text(status).font(.footnote).foregroundStyle(WispStyle.secondary).padding(.top, 10)
            }
            VStack(spacing: 0) {
                if browser.selecting {
                    HStack {
                        Button("Select all") {
                            let ids = searchingText ? (results ?? []) : nav.scoped(library.state).map(\.id)
                            nav.selected = Set(ids)
                        }
                        .disabled(searching)
                        Spacer()
                        Text("\(nav.selected.count) selected").fontWeight(.medium).foregroundStyle(WispStyle.secondary)
                            .monospacedDigit()
                        Spacer()
                        Button("Done") { nav.finishSelection() }
                    }
                    .font(.subheadline.bold()).buttonStyle(.wispPress).padding(.vertical, 12)
                    .transition(controlsTransition)
                }
            }
            .wispAnimation(.change, value: browser.selecting)
            if section == nil { Spacer().frame(height: 14) }
        }.padding(.top, WispStyle.Space.headerTop)
    }

    private var pageTitle: some View {
        Text(title).tracking(-0.8).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func rows(height: CGFloat) -> some View {
        let scoped = browser.scoped(library.state)
        let lookup = searchingText ? Dictionary(uniqueKeysWithValues: scoped.map { ($0.id, $0) }) : [:]
        let docs = searchingText ? (results ?? []).compactMap { lookup[$0] } : scoped
        let folders = browser.folderList(library.state)
        let layout = browser.grid ? [GridItem(.adaptive(minimum: 130), spacing: 16, alignment: .topLeading)] :
            [GridItem(.flexible(), spacing: 0, alignment: .leading)]
        let inset = rowInset(in: height, count: scoped.count)
        if searching && searchingText { ProgressView().padding(.top, 28) }
        else if docs.isEmpty && folders.isEmpty {
            empty
        } else {
            LazyVGrid(columns: layout, alignment: .leading, spacing: browser.grid ? 18 : 0) {
                if browser.destination == .favorites && !searchingText {
                    FavoriteRows(documents: docs, folders: folders)
                } else {
                    ForEach(folders) { folder in FolderRow(folder: folder) }
                    ForEach(docs) { doc in DocumentCell(document: doc, inset: inset, divider: doc.id != docs.last?.id) }
                }
            }
            .wispAnimation(.change, value: browser.grid)
        }
    }

    @ViewBuilder private var empty: some View {
        if searchingText || browser.filters.isActive {
            VStack(spacing: 10) {
                emptyMessage("No matching documents", "Try another search or change the filters.", "magnifyingglass")
                ForEach(suggestions, id: \.self) { word in
                    ActionRow(word, "magnifyingglass") { browser.query = word }
                }
                Button("Clear search and filters") { browser.filters = Filters(); browser.query = "" }
                    .buttonStyle(WispButtonStyle())
            }
        } else if main || browser.destination == .folders {
            VStack(spacing: 10) {
                emptyMessage("No documents yet", "Scan a document or import a file to get started.", "folder")
                Button { browser.pickFiles = true } label: {
                    Label("Import files", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
                Button { browser.pickPhotos = true } label: {
                    Label("Choose photos", systemImage: "photo").frame(maxWidth: .infinity)
                }
                .buttonStyle(WispButtonStyle()).controlSize(.large)
                #if os(iOS)
                @Bindable var nav = browser
                Toggle("Review imports to add instructions", isOn: $nav.reviewImports)
                    .toggleStyle(CheckStyle()).font(.subheadline)
                #endif
            }
            .frame(maxWidth: 360).frame(maxWidth: .infinity)
        } else {
            switch browser.destination {
            case .favorites: emptyMessage("No favorites yet", "Favorite a folder or document to keep it here.", "star")
            case .opened: emptyMessage("No recently opened documents", "Documents appear here when you open them.", "clock")
            case .review: emptyMessage("Nothing to review", "Your filing is up to date.", "checkmark")
            default: emptyMessage("No deleted documents", "Deleted documents are kept here for 30 days.", "trash")
            }
        }
    }

    private func emptyMessage(_ title: String, _ message: String, _ icon: String) -> some View {
        VStack(spacing: 10) {
            #if os(iOS)
            if main && !searchingText && !browser.filters.isActive && !scrollsHeader {
                VaultArtwork().frame(width: 184)
            } else {
                WispBadge(icon).padding(.bottom, 8)
            }
            #else
            WispBadge(icon).padding(.bottom, 8)
            #endif
            Text(title).font(.title2.bold()).tracking(-0.5).accessibilityAddTraits(.isHeader)
            Text(message).lineSpacing(3).foregroundStyle(WispStyle.secondary).frame(maxWidth: 290)
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }

    private func rowInset(in height: CGFloat, count: Int) -> CGFloat {
        guard main, !scrollsHeader, count > 0 else { return WispStyle.Space.rowInset }
        let rows = CGFloat(count)
        let header = WispStyle.Space.sectionTop + WispStyle.Space.sectionBottom + 27
        let row = (height - header - (rows - 1) * pixel) / rows
        let available = (row - WispStyle.Icon.document.height) / 2
        return min(WispStyle.Space.rowInset, max(WispStyle.Space.minimumRowInset, (available / pixel).rounded(.down) * pixel))
    }
}

struct LibraryMenu: View {
    @Environment(Browser.self) private var browser
    @Environment(Library.self) private var library

    var body: some View {
        @Bindable var nav = browser
        Menu {
            Button("Import files", systemImage: "square.and.arrow.down") { nav.pickFiles = true }
            Button("Choose photos", systemImage: "photo") { nav.pickPhotos = true }
            Button("Import instructions", systemImage: nav.reviewImports ? "checkmark.square.fill" : "square") {
                nav.reviewImports.toggle()
            }
            .accessibilityValue(nav.reviewImports ? "On" : "Off")
            .accessibilityHint("Review files and photos to add instructions before import.")
            #if os(iOS)
            .menuActionDismissBehavior(.disabled)
            #endif
            Button("Scan", systemImage: "doc.viewfinder") { nav.show(.scan) }
            Divider()
            if !nav.scoped(library.state).isEmpty {
                Button("Select documents", systemImage: "checkmark.square") { nav.selecting = true }
            }
            Button(nav.grid ? "List view" : "Grid view", systemImage: nav.grid ? "list.bullet" : "square.grid.2x2") {
                nav.grid.toggle()
            }
            if nav.canSort {
                Menu("Sort", systemImage: "arrow.up.arrow.down") {
                    ForEach(SortMode.allCases, id: \.self) { sort in
                        Button { nav.sorting = sort } label: {
                            if sort == nav.sorting { Label(sort.rawValue, systemImage: "checkmark") }
                            else { Text(sort.rawValue) }
                        }
                    }
                }
            }
            Button("Filters", systemImage: "line.3.horizontal.decrease") { nav.show(.filters) }
            if let folder = library.state.folder(nav.folderID) { FolderMenu(folder: folder) }
            Divider()
            Button("Recently opened", systemImage: "clock") { nav.go(.opened) }
            Button("Recently Deleted", systemImage: "trash") { nav.go(.trash) }
            Button("Settings", systemImage: "gearshape") { nav.show(.settings) }
            Button("Lock vault", systemImage: "lock") { library.lock() }
        } label: {
            MediaGlyph("ellipsis")
        }.plainMenu().accessibilityLabel("More options").accessibilityIdentifier("libraryMenu")
    }
}
