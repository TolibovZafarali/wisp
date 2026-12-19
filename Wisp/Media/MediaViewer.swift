import PDFKit
import SwiftUI

struct MediaViewer: View {
    let data: Data
    var password = ""
    var quality = PDFQuality.original
    var format = ScanFormat.pdf
    var recognizedPages = [String]()
    let onSave: (Data) async throws -> Void
    let onExport: (Data, String, Bool) -> Void

    @State private var prepared: Data?
    @State private var current = 0
    @State private var route: Route?
    @State private var fullscreen = false
    @State private var pending: (PDFOutput, Bool)?
    @State private var error: String?
    @State private var loadError: String?

    private enum Route: String, Identifiable {
        case pages, export, redact
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if let source = prepared {
                PDFReader(data: source, password: password, recognizedPages: recognizedPages, current: $current) {
                    MediaIcon("Full screen", "arrow.up.left.and.arrow.down.right") { fullscreen = true }
                    tools(source)
                }
                .sheet(item: $route, onDismiss: completeExport) { route in
                    switch route {
                    case .pages:
                        PageOrganizer(data: source, password: password, onSave: onSave)
                    case .export, .redact:
                        ExportWorkspace(data: source, password: password, quality: quality, format: format,
                                        startPage: current, redact: route == .redact) { result, share in
                            pending = (result, share)
                            self.route = nil
                        }
                    }
                }
                #if os(iOS)
                .fullScreenCover(isPresented: $fullscreen) { expanded(source) }
                #else
                .sheet(isPresented: $fullscreen) {
                    let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
                    expanded(source)
                        .frame(width: size.width * 0.86, height: size.height * 0.8)
                }
                #endif
            } else if let loadError {
                Text(loadError).foregroundStyle(WispStyle.secondary).padding()
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Input(data: data, password: password)) {
            prepared = nil
            loadError = nil
            current = 0
            do {
                prepared = try await MediaWork.run { [data, password] in try PDFTools.asPDF(data, password: password) }
            } catch is CancellationError {
            } catch { loadError = error.localizedDescription }
        }
        .alert("Document", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private struct Input: Equatable {
        let data: Data
        let password: String
    }

    private func expanded(_ source: Data) -> some View {
        PDFReader(data: source, password: password, recognizedPages: recognizedPages, current: $current) {
            MediaIcon("Exit full screen", "arrow.down.right.and.arrow.up.left") { fullscreen = false }
                .keyboardShortcut(.cancelAction)
        }
        .background(WispStyle.paper).foregroundStyle(WispStyle.ink).tint(WispStyle.ink)
        .preferredColorScheme(.light)
    }

    private func tools(_ source: Data) -> some View {
        Menu {
            Button("Edit or add pages", systemImage: "rectangle.stack.badge.plus") { route = .pages }
            Button("Export or split", systemImage: "square.and.arrow.up") { route = .export }
            Button("Redact a copy", systemImage: "rectangle.fill") { route = .redact }
            Button("Print", systemImage: "printer") { printPDF(source) }
        } label: {
            MediaGlyph("ellipsis")
        }
        .plainMenu()
        .accessibilityLabel("Page and export tools")
    }

    private func completeExport() {
        guard let (output, share) = pending else { return }
        pending = nil
        onExport(output.data, output.ext, share)
    }

    private func printPDF(_ source: Data) {
        do {
            let document = try PDFTools.open(source, password: password)
            guard document.allowsPrinting else { throw MediaFailure.restricted }
            #if os(iOS)
            guard UIPrintInteractionController.isPrintingAvailable,
                  UIPrintInteractionController.canPrint(source) else { throw MediaFailure.printFailed }
            let printer = UIPrintInteractionController.shared
            let info = UIPrintInfo(dictionary: nil)
            info.outputType = .general
            info.jobName = "Document"
            printer.printInfo = info
            printer.printingItem = source
            guard printer.present(animated: true, completionHandler: { controller, _, issue in
                controller.printingItem = nil
                if issue != nil { error = MediaFailure.printFailed.localizedDescription }
            }) else {
                printer.printingItem = nil
                throw MediaFailure.printFailed
            }
            #else
            guard let operation = document.printOperation(for: nil, scalingMode: .pageScaleDownToFit, autoRotate: true)
            else { throw MediaFailure.printFailed }
            operation.jobTitle = "Document"
            operation.run()
            #endif
        } catch { self.error = error.localizedDescription }
    }
}

private struct PageOrganizer: View {
    let data: Data
    let password: String
    let onSave: (Data) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var edits: [PageEdit] = []
    @State private var amended: Data?
    @State private var showFiles = false
    @State private var showCamera = false
    @State private var protectedSource = false
    @State private var changed = false
    @State private var confirmDiscard = false
    @State private var task: Task<Void, Never>?
    @State private var issue: String?

    private var source: Data { amended ?? data }
    private var key: String { amended == nil ? password : "" }

    var body: some View {
        MediaPanel(title: "Edit pages", close: { if changed { confirmDiscard = true } else { dismiss() } }) {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(Array(edits.enumerated()), id: \.element.id) { offset, edit in
                        row(edit, at: offset)
                    }
                }
                .padding(.horizontal, WispStyle.Space.page)
                .padding(.vertical, 8)
            }
            Divider()
            if protectedSource && changed {
                Text("The edited version will have no PDF password. The protected original stays in version history.")
                    .font(.footnote).foregroundStyle(WispStyle.secondary).padding(.horizontal, 14)
            }
            HStack(spacing: 8) {
                MediaIcon("Add PDF or images", "folder.badge.plus") { showFiles = true }
                #if os(iOS)
                if DocumentCamera.supported {
                    MediaIcon("Scan more pages", "viewfinder") {
                        Task {
                            if await DocumentCamera.authorized() { showCamera = true }
                            else { issue = MediaFailure.noCamera.localizedDescription }
                        }
                    }
                }
                #else
                ContinuityScanButton(label: "Scan with iPhone", receive: { data in append { [data] } },
                                     fromFinder: { showFiles = true }).frame(width: 142, height: 44)
                    .background(WispStyle.surface, in: Capsule())
                #endif
                Spacer()
                Button("Reset") { reset() }.buttonStyle(WispButtonStyle()).disabled(!changed)
                Button("Save") { save() }.buttonStyle(WispButtonStyle(primary: true)).disabled(!changed)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .disabled(task != nil)
        .interactiveDismissDisabled(changed || task != nil)
        .overlay { EditorProgress(busy: task != nil) }
        .onAppear { if edits.isEmpty { reset() } }
        .onDisappear { task?.cancel() }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.pdf, .image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): append { try MediaWork.read(urls) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { issue = MediaFailure.unreadable.localizedDescription }
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showCamera) {
            DocumentCamera { result in
                showCamera = false
                switch result {
                case .success(let pages): if !pages.isEmpty { append { pages } }
                case .failure(let error): issue = error.localizedDescription
                }
            }.ignoresSafeArea()
        }
        #endif
        .alert("Edit pages", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") {}
        } message: { Text(issue ?? "") }
        .confirmationDialog("Discard page changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
    }

    private func row(_ edit: PageEdit, at index: Int) -> some View {
        HStack(spacing: 0) {
            PageMiniature(data: source, password: key, edit: edit)
                .frame(width: 56, height: 76).padding(6)
                .background(WispStyle.surface, in: RoundedRectangle(cornerRadius: 12))
            Text("\(index + 1)").font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                .contentTransition(.opacity)
                .wispAnimation(.feedback, value: index)
                .padding(.leading, 8)
            Spacer(minLength: 0)
            MediaIcon("Rotate page clockwise", "rotate.right") {
                edits[index].turns = (edits[index].turns + 1) % 4
                changed = true
            }
            MediaIcon("Move earlier", "arrow.up") {
                edits.swapAt(index, index - 1)
                changed = true
            }.disabled(index == 0)
            MediaIcon("Move later", "arrow.down") {
                edits.swapAt(index, index + 1)
                changed = true
            }.disabled(index + 1 == edits.count)
            MediaIcon("Remove page", "trash") {
                edits.remove(at: index)
                changed = true
            }.foregroundStyle(.red).disabled(edits.count == 1)
        }
    }

    private func reset() {
        do {
            let pdf = try PDFTools.open(data, password: password)
            protectedSource = pdf.isEncrypted
            edits = (0..<pdf.pageCount).map { PageEdit(index: $0) }
            amended = nil
            changed = false
        } catch { issue = error.localizedDescription }
    }

    private func append(_ read: @escaping @Sendable () throws -> [Data]) {
        task = Task {
            defer { task = nil }
            do {
                let result = try await MediaWork.run { [source, key, edits] in
                    let current = try PDFTools.edited(source, pages: edits, password: key)
                    let updated = try PDFTools.merge([current] + read())
                    return (updated, try PDFTools.open(updated).pageCount)
                }
                amended = result.0
                edits = (0..<result.1).map { PageEdit(index: $0) }
                changed = true
            } catch is CancellationError {
            } catch { issue = error.localizedDescription }
        }
    }

    private func save() {
        task = Task {
            defer { task = nil }
            do {
                let result = try await MediaWork.run { [source, edits, key] in
                    try PDFTools.edited(source, pages: edits, password: key)
                }
                try await onSave(result)
                dismiss()
            } catch is CancellationError {
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct PageMiniature: View {
    let data: Data
    let password: String
    let edit: PageEdit
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay(Rectangle().strokeBorder(WispStyle.separator, lineWidth: 0.5))
                    .rotationEffect(.degrees(Double(edit.turns * 90)))
                    .scaleEffect(edit.turns % 2 == 0 ? 1 : 0.75)
            } else if failed { Image(systemName: "exclamationmark.triangle").accessibilityLabel("Preview unavailable") }
            else { ProgressView().controlSize(.small) }
        }
        .task(id: data) {
            image = nil
            failed = false
            do {
                image = try await MediaWork.run { [data, password, edit] in
                    try RenderedPage(PDFTools.open(data, password: password), at: edit.index).bitmap(maxSide: 200)
                }
            } catch is CancellationError {
            } catch { failed = true }
        }
    }
}
