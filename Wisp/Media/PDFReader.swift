import PDFKit
import SwiftUI

// PDFKit's default URL handler hands links to the system. Keep imported documents
// inside the reader and leave printing to the explicit toolbar command.
@MainActor final class LocalPDFView: PDFView {
    // PDFKit forwards other callbacks such as scale changes. Never make the view its own delegate.
    private final class LinkDelegate: NSObject, @MainActor PDFViewDelegate {
        @MainActor func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            (sender as? LocalPDFView)?.blockedAction?()
        }
    }

    private let linkDelegate = LinkDelegate()

    func restrictActions() { delegate = linkDelegate }

    var blockedAction: (() -> Void)?

    override func perform(_ action: PDFAction) {
        guard Self.isLocal(action) else { blockedAction?(); return }
        super.perform(action)
    }

    static func isLocal(_ action: PDFAction) -> Bool {
        if action is PDFActionGoTo { return true }
        guard let named = action as? PDFActionNamed else { return false }
        switch named.name {
        case .nextPage, .previousPage, .firstPage, .lastPage, .goBack, .goForward, .goToPage, .find, .zoomIn, .zoomOut:
            return true
        default: return false
        }
    }

}

struct PDFTextMatch: Sendable {
    let page: Int
    let range: NSRange?

    static func find(_ term: String, data: Data, password: String, recognized: [String]) throws -> [Self] {
        let pdf = try PDFTools.open(data, password: password)
        guard !term.isEmpty else { return [] }
        var hits = [Self]()
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            autoreleasepool {
                let text = (pdf.page(at: index)?.string ?? "") as NSString
                var start = 0
                while start < text.length {
                    let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive],
                                           range: NSRange(location: start, length: text.length - start))
                    guard range.location != NSNotFound, range.length > 0 else { break }
                    hits.append(Self(page: index, range: range))
                    start = NSMaxRange(range)
                }
                if hits.last?.page != index, recognized.indices.contains(index),
                   recognized[index].localizedStandardContains(term) {
                    hits.append(Self(page: index, range: nil))
                }
            }
        }
        return hits
    }
}

struct PDFReader<Actions: View>: View {
    let data: Data
    var password = ""
    var recognizedPages = [String]()
    @Binding var current: Int
    @ViewBuilder let actions: () -> Actions
    @State private var view: PDFView?
    @State private var finding = false
    @State private var thumbnails = false
    @State private var term = ""
    @State private var matches = [PDFTextMatch]()
    @State private var match = 0
    @State private var searching = false
    @State private var blockedAction = false
    @State private var error: String?
    @FocusState private var focused: Bool
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSize
    #endif

    private var compactSearch: Bool {
        #if os(iOS)
        focused && verticalSize == .compact
        #else
        false
        #endif
    }

    var body: some View {
        Group {
            if let view, let document = view.document {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if finding {
                            search(view)
                                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -4)),
                                                        removal: .identity))
                        }
                    }
                    .wispAnimation(.change, value: finding)
                    #if os(macOS)
                    HStack(spacing: 0) {
                        if thumbnails { NativeThumbnails(reader: view).frame(width: 104) }
                        NativePDF(reader: view)
                    }
                    #else
                    NativePDF(reader: view)
                    if thumbnails && !focused { NativeThumbnails(reader: view).frame(height: 90) }
                    #endif
                    if !compactSearch {
                        Divider()
                        tools(view, count: document.pageCount)
                    }
                }
                .id(ObjectIdentifier(view))
                .onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: view)) { _ in
                    guard let page = view.currentPage else { return }
                    let index = document.index(for: page)
                    if (0..<document.pageCount).contains(index) { current = index }
                }
                .onAppear { go(to: current, in: view) }
                .onChange(of: current) {
                    guard let page = view.currentPage, document.index(for: page) != current else { return }
                    go(to: current, in: view)
                }
            } else if let error { Text(error).font(.subheadline).padding() }
            else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("Document action blocked", isPresented: $blockedAction) {
            Button("OK") {}
        } message: {
            Text("For your privacy, Wisp blocks external links and embedded commands in PDFs.")
        }
        .task(id: data) {
            error = nil
            view = nil
            matches = []
            term = ""
            do {
                let document = try PDFTools.open(data, password: password)
                let reader = LocalPDFView()
                reader.restrictActions()
                reader.blockedAction = { [flag = $blockedAction] in flag.wrappedValue = true }
                reader.displayMode = .singlePageContinuous
                reader.displayDirection = .vertical
                reader.backgroundColor = .init(WispStyle.surface)
                reader.pageShadowsEnabled = false
                reader.document = document
                reader.autoScales = true
                current = min(current, document.pageCount - 1)
                view = reader
            } catch { self.error = error.localizedDescription }
        }
    }

    private func tools(_ reader: PDFView, count: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            #if os(macOS)
            bar(reader, count: count, compact: false).fixedSize(horizontal: true, vertical: false)
            #endif
            bar(reader, count: count, compact: true)
        }
        .frame(height: WispStyle.minimumTap)
        .padding(.vertical, 4)
    }

    private func bar(_ reader: PDFView, count: Int, compact: Bool) -> some View {
        HStack(spacing: 0) {
            PageStep(index: Binding(get: { current }, set: { go(to: $0, in: reader) }), count: count)
            MediaIcon("Thumbnails", thumbnails ? "rectangle.grid.1x2.fill" : "rectangle.grid.1x2") { thumbnails.toggle() }
            MediaIcon("Find in document", "magnifyingglass") {
                finding.toggle()
                focused = finding
                if !finding { term = ""; reader.clearSelection() }
            }
            #if os(macOS)
            if compact {
                Menu {
                    Button("Zoom in") { reader.zoomIn(nil) }
                    Button("Zoom out") { reader.zoomOut(nil) }
                    Button("Fit page") { reader.autoScales = true }
                } label: {
                    MediaGlyph("plus.magnifyingglass")
                }
                .plainMenu().accessibilityLabel("Zoom")
            } else {
                MediaIcon("Zoom out", "minus.magnifyingglass") { reader.zoomOut(nil) }
                MediaIcon("Zoom in", "plus.magnifyingglass") { reader.zoomIn(nil) }
                MediaIcon("Fit page", "arrow.down.right.and.arrow.up.left") { reader.autoScales = true }
            }
            #endif
            actions()
        }
    }

    private func go(to index: Int, in reader: PDFView) {
        guard let document = reader.document, (0..<document.pageCount).contains(index),
              let target = document.page(at: index) else { return }
        current = index
        reader.go(to: target)
    }

    private func search(_ reader: PDFView) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                TextField("Find in document", text: $term)
                    .textFieldStyle(.plain).focused($focused)
                    .autocorrectionDisabled().writingToolsBehavior(.disabled).submitLabel(.search)
                    .onSubmit { focused = false }
                    .padding(.horizontal, 14)
                    .frame(minHeight: WispStyle.minimumTap)
                    .background(WispStyle.surface, in: WispStyle.rectangle)
                    .padding(.trailing, 4)
                if searching { ProgressView().controlSize(.small) }
                else if !term.isEmpty {
                    Text(matches.isEmpty ? "No match" : "\(match + 1)/\(matches.count)")
                        .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                        .foregroundStyle(WispStyle.secondary)
                        .contentTransition(.opacity)
                        .wispAnimation(.feedback, value: match)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                MediaIcon("Previous match", "chevron.up") { select(match - 1, in: reader) }.disabled(matches.isEmpty)
                MediaIcon("Next match", "chevron.down") { select(match + 1, in: reader) }.disabled(matches.isEmpty)
                MediaIcon("Close search", "xmark") {
                    term = ""
                    finding = false
                    reader.clearSelection()
                }
            }
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
            if matches.indices.contains(match), matches[match].range == nil {
                Text("Found in recognized text on this page").font(.footnote).foregroundStyle(WispStyle.secondary)
                    .padding(.horizontal, 10).padding(.bottom, 6)
            }
            Divider()
        }
        .task(id: term) {
            let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
            matches = []
            match = 0
            reader.clearSelection()
            searching = !query.isEmpty
            guard !query.isEmpty else { return }
            do {
                try await Task.sleep(for: .milliseconds(240))
                let results = try await MediaWork.run { [data, password, recognizedPages] in
                    try PDFTextMatch.find(query, data: data, password: password, recognized: recognizedPages)
                }
                matches = results
                select(0, in: reader)
                searching = false
            } catch is CancellationError {
            } catch { searching = false }
        }
    }

    private func select(_ index: Int, in reader: PDFView) {
        guard !matches.isEmpty else { return }
        match = (index + matches.count) % matches.count
        let result = matches[match]
        reader.clearSelection()
        guard let range = result.range, let page = reader.document?.page(at: result.page),
              let selection = page.selection(for: range) else {
            go(to: result.page, in: reader)
            return
        }
        selection.color = .lightGray
        reader.setCurrentSelection(selection, animate: false)
        reader.go(to: selection)
    }
}

#if os(iOS)
private struct NativePDF: UIViewRepresentable {
    let reader: PDFView
    func makeUIView(context: Context) -> PDFView { reader }
    func updateUIView(_ view: PDFView, context: Context) {}
}

private struct NativeThumbnails: UIViewRepresentable {
    let reader: PDFView
    func makeUIView(context: Context) -> PDFThumbnailView {
        let strip = PDFThumbnailView()
        strip.backgroundColor = .white
        strip.layoutMode = .horizontal
        strip.thumbnailSize = CGSize(width: 52, height: 72)
        strip.pdfView = reader
        return strip
    }
    func updateUIView(_ view: PDFThumbnailView, context: Context) { view.pdfView = reader }
}
#else
private struct NativePDF: NSViewRepresentable {
    let reader: PDFView
    func makeNSView(context: Context) -> PDFView { reader }
    func updateNSView(_ view: PDFView, context: Context) {}
}

private struct NativeThumbnails: NSViewRepresentable {
    let reader: PDFView
    func makeNSView(context: Context) -> PDFThumbnailView {
        let strip = PDFThumbnailView()
        strip.backgroundColor = .white
        strip.maximumNumberOfColumns = 1
        strip.thumbnailSize = CGSize(width: 66, height: 86)
        strip.pdfView = reader
        return strip
    }
    func updateNSView(_ view: PDFThumbnailView, context: Context) { view.pdfView = reader }
}
#endif
