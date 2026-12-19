import SwiftUI

struct ExportWorkspace: View {
    let data: Data
    let password: String
    let startPage: Int
    @State private var requiresRedaction: Bool
    let finish: (PDFOutput, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var export: PDFExport
    @State private var limit = FileSizeLimit()
    @State private var redacting: Bool
    @State private var pageCount = 0
    @State private var encrypted = false
    @State private var result: PDFOutput?
    @State private var task: Task<Void, Never>?
    @State private var issue: String?
    @State private var previewPage = 0
    @Environment(\.dynamicTypeSize) private var textSize

    init(data: Data, password: String, quality: PDFQuality, format: ScanFormat, startPage: Int,
         redact: Bool, finish: @escaping (PDFOutput, Bool) -> Void) {
        self.data = data
        self.password = password
        self.startPage = startPage
        _requiresRedaction = State(initialValue: redact)
        self.finish = finish
        _export = State(initialValue: PDFExport(format: PDFExport.Format(rawValue: format.rawValue) ?? .pdf, quality: quality))
        _redacting = State(initialValue: redact)
    }

    private var maskCount: Int { export.redactions.values.reduce(0) { $0 + $1.count } }
    private var exportingPDF: Bool { export.format == .pdf || export.format == .split }

    var body: some View {
        Group {
            if redacting {
                RedactionEditor(data: data, password: password, current: startPage, count: pageCount,
                                regions: $export.redactions) { redacting = false }
            } else if let result {
                review(result)
            } else {
                options
            }
        }
        .interactiveDismissDisabled(maskCount > 0 || task != nil)
        .onAppear {
            do {
                let pdf = try PDFTools.open(data, password: password)
                pageCount = pdf.pageCount
                encrypted = pdf.isEncrypted
            } catch { issue = error.localizedDescription }
        }
        .onDisappear { task?.cancel() }
        .alert("Export", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") {}
        } message: { Text(issue ?? "") }
    }

    private var options: some View {
        MediaPanel(title: maskCount > 0 || requiresRedaction ? "Redacted copy" : "Export", close: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    MediaPicker(title: "Format", value: $export.format)
                    Divider()
                    Text("Pages").font(.body.weight(.medium))
                    TextField("All pages", text: $export.selection).wispField()
                    let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
                    layout {
                        Button("All \(pageCount)") { export.selection = "" }
                        if !textSize.isAccessibilitySize { Spacer() }
                        Button("Current page (\(startPage + 1))") { export.selection = String(startPage + 1) }
                    }.buttonStyle(WispButtonStyle())
                    Text("For a selection, enter numbers or ranges, such as 1, 3-5.")
                        .font(.footnote).foregroundStyle(WispStyle.secondary)
                    if export.format != .pdf {
                        Text("Multiple files are saved in a ZIP archive.")
                            .font(.footnote).foregroundStyle(WispStyle.secondary)
                    }
                    if exportingPDF {
                        Divider()
                        QualityControls(quality: $export.quality, limit: $limit)
                        if export.format == .split && export.quality == .custom {
                            Text("Maximum applies to each PDF.").font(.footnote)
                        }
                    }
                    Divider()
                    Button {
                        requiresRedaction = true
                        redacting = true
                    } label: {
                        Label(maskCount == 0 ? "Redact sensitive areas" : "Review redactions (\(maskCount))",
                              systemImage: "rectangle.fill")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(WispButtonStyle())
                    notices
                }
                .padding(.horizontal, WispStyle.Space.page)
                .padding(.top, 4).padding(.bottom, 24)
                .disabled(task != nil)
                .wispAnimation(.change, value: export.format)
                .wispAnimation(.change, value: export.quality)
            }
            .scrollDismissesKeyboard(.interactively)
            Divider()
            ZStack {
                if let task {
                    HStack {
                        ProgressView("Preparing copy")
                        Spacer()
                        Button("Cancel") { task.cancel() }.buttonStyle(WispButtonStyle())
                    }.padding()
                } else {
                    Button(action: prepare) { Text("Review copy").frame(maxWidth: .infinity) }
                        .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
                        .disabled(pageCount == 0 || (requiresRedaction && maskCount == 0))
                        .padding(.horizontal, WispStyle.Space.page).padding(.vertical, 12)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .wispAnimation(.feedback, value: task != nil)
        }
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 8) {
            if encrypted {
                Text("This copy will not have the original PDF password.").fontWeight(.semibold)
            }
            if maskCount > 0 || requiresRedaction {
                if maskCount == 0 {
                    Text("Add at least one redaction to continue.").fontWeight(.semibold)
                }
                Text("Cover every sensitive area. Wisp removes the covered pixels, embedded text and source metadata from the output. The original stays in the vault.")
            } else if exportingPDF && export.quality != .original {
                Text("Compression may replace selectable text with page images. Review fine print before sharing.")
            }
            if exportingPDF && (maskCount > 0 || export.quality != .original) {
                Text("Form fields and links become part of the page image.")
            }
        }.font(.footnote).foregroundStyle(WispStyle.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func prepare() {
        task = Task {
            defer { task = nil }
            do {
                guard !requiresRedaction || maskCount > 0 else { throw MediaFailure.invalidRegion }
                export.maximumBytes = try exportingPDF && export.quality == .custom ? limit.bytes() : nil
                let settings = export
                let output = try await MediaWork.run { [data, password] in try settings.prepare(data, password: password) }
                previewPage = 0
                result = output
            } catch is CancellationError {
            } catch { issue = error.localizedDescription }
        }
    }

    private func review(_ copy: PDFOutput) -> some View {
        MediaPanel(title: "Review copy", close: { result = nil }) {
            HStack {
                Text(copy.ext.uppercased()).font(.subheadline.bold())
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(WispStyle.surface, in: Capsule())
                Spacer()
                Text(copy.size).monospacedDigit().foregroundStyle(WispStyle.secondary)
            }.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, WispStyle.Space.page).padding(.bottom, 12)
            if maskCount > 0 {
                Text(maskCount == 1 ? "Check the covered area before sharing." : "Check all \(maskCount) covered areas before sharing.")
                    .font(.footnote.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(.horizontal).padding(.bottom, 8)
            }
            if copy.ext == "pdf" {
                PDFReader(data: copy.data, current: $previewPage) { EmptyView() }
            } else if !copy.files.isEmpty {
                let file = copy.files[previewPage]
                Text(file.name).font(.subheadline).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                if file.name.hasSuffix(".pdf") {
                    PDFReader(data: file.data, current: .constant(0)) { EmptyView() }.id(previewPage)
                } else {
                    OutputImage(data: file.data).id(previewPage)
                }
                PageStep(index: $previewPage, count: copy.files.count)
            } else {
                OutputImage(data: copy.data)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    Button("Options") { result = nil }.buttonStyle(WispButtonStyle())
                    Button("Save") { finish(copy, false) }.buttonStyle(WispButtonStyle())
                    Button("Share") { finish(copy, true) }.buttonStyle(WispButtonStyle(primary: true))
                }.fixedSize(horizontal: true, vertical: false)
                HStack(spacing: 28) {
                    MediaIcon("Options", "slider.horizontal.3") { result = nil }
                    MediaIcon("Save", "square.and.arrow.down") { finish(copy, false) }
                    MediaIcon("Share", "square.and.arrow.up") { finish(copy, true) }
                }
            }.padding(12)
        }
    }
}

private struct OutputImage: View {
    let data: Data
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else if failed { Text("Could not display the image.") }
            else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WispStyle.surface)
        .task {
            do {
                image = try await MediaWork.run { [data] in
                    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw MediaFailure.unreadable }
                    return try PDFTools.image(source, index: 0)
                }
            } catch { failed = true }
        }
    }
}

private struct RedactionEditor: View {
    let data: Data
    let password: String
    @State var current: Int
    let count: Int
    @Binding var regions: [Int: [CGRect]]
    let done: () -> Void
    @State private var zoom: CGFloat = 1
    @State private var pan = false

    var body: some View {
        MediaPanel(title: "Redact", close: done) {
            Text(pan ? "Pan to the area, then choose Draw." : "Drag over private details, leaving a margin.")
                .font(.subheadline).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(WispStyle.secondary)
                .padding(.horizontal).padding(.vertical, 8)
            HStack(spacing: 0) {
                PageStep(index: $current, count: count)
                Spacer()
                MediaIcon("Zoom out", "minus.magnifyingglass") {
                    zoom -= 1
                    if zoom == 1 { pan = false }
                }.disabled(zoom == 1)
                MediaIcon("Zoom in", "plus.magnifyingglass") { zoom += 1; pan = true }.disabled(zoom >= 5)
                Button(pan ? "Draw" : "Pan") { pan.toggle() }
                    .buttonStyle(.wispPress).font(.subheadline.weight(.semibold))
                    .frame(minWidth: 52, minHeight: 44).disabled(zoom == 1)
            }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(.horizontal, 8).padding(.bottom, 6)
            RedactionPage(data: data, password: password, page: current, zoom: zoom, pan: pan, regions: $regions)
                .id(current)
                .background(WispStyle.surface)
            Divider()
            HStack {
                Button("Undo mark") {
                    _ = regions[current]?.popLast()
                    if regions[current]?.isEmpty == true { regions.removeValue(forKey: current) }
                }
                .buttonStyle(WispButtonStyle())
                .disabled(regions[current, default: []].isEmpty)
                Spacer()
                Button("Done", action: done).buttonStyle(WispButtonStyle(primary: true))
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, WispStyle.Space.page).padding(.vertical, 12)
        }
        .onChange(of: current) { zoom = 1; pan = false }
    }
}

private struct RedactionPage: View {
    let data: Data
    let password: String
    let page: Int
    let zoom: CGFloat
    let pan: Bool
    @Binding var regions: [Int: [CGRect]]
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { proxy in
            if let image {
                ScrollView([.horizontal, .vertical]) {
                    RegionCanvas(image: image, regions: regions[page, default: []], cropping: false) { rect in
                        regions[page, default: []].append(rect)
                    }
                    .accessibilityIdentifier("redactionCanvas")
                    .frame(width: proxy.size.width * zoom, height: proxy.size.height * zoom)
                    .allowsHitTesting(!pan)
                }.scrollDisabled(!pan)
            } else {
                Group {
                    if failed { Text("This page could not be rendered.") }
                    else { ProgressView() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            do {
                image = try await MediaWork.run { [data, password, page] in
                    let pdf = try PDFTools.open(data, password: password)
                    guard pdf.allowsCopying else { throw MediaFailure.restricted }
                    return try RenderedPage(pdf, at: page).bitmap(maxSide: 2650)
                }
            } catch { failed = true }
        }
    }
}
