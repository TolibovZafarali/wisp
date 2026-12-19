import SwiftUI
#if DEBUG && (os(macOS) || targetEnvironment(simulator))
import CoreText
#endif

struct ScanWorkspace: View {
    let onSave: (Data, Data, String) async throws -> Void
    private let defaultColor: ScanColor
    @Environment(\.dismiss) private var dismiss
    @State private var quality: PDFQuality
    @State private var filing = ""
    @State private var limit = FileSizeLimit()
    @State private var mode = ScanMode.document
    @State private var combineSides = true
    @State private var pages = [ScanPage]()
    @State private var warnings = [UUID: [ScanWarning]]()
    @State private var removed: (index: Int, page: ScanPage, warnings: [ScanWarning])?
    @State private var current = 0
    @State private var retake: Int?
    @State private var showImporter = false
    @State private var showCamera = false
    @State private var discard = false
    @State private var crop = false
    @State private var task: Task<Void, Never>?
    @State private var issue: String?
    @Environment(\.dynamicTypeSize) private var textSize

    init(color: ScanColor = .original, quality: PDFQuality = .original,
         onSave: @escaping (Data, Data, String) async throws -> Void) {
        defaultColor = color
        _quality = State(initialValue: quality)
        self.onSave = onSave
    }

    var body: some View {
        MediaPanel(title: "Scan", close: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    MediaPicker(title: "Mode", value: $mode)
                    if !pages.isEmpty { filingField }
                    if let removed {
                        Button {
                            let index = min(removed.index, pages.count)
                            pages.insert(removed.page, at: index)
                            warnings[removed.page.id] = removed.warnings
                            current = index
                            self.removed = nil
                        } label: {
                            Label("Restore previous page", systemImage: "arrow.uturn.backward")
                                .frame(minHeight: WispStyle.minimumTap)
                        }.buttonStyle(.wispPress)
                    }
                    if !pages.isEmpty, pages.indices.contains(current) {
                        editor(pages[current])
                    } else {
                        VStack(spacing: 16) {
                            WispBadge(modeSymbol)
                            Text(instructions).foregroundStyle(WispStyle.secondary)
                                .multilineTextAlignment(.center).lineSpacing(3)
                                .frame(maxWidth: 334).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .contentTransition(.opacity)
                        .wispAnimation(.change, value: mode)
                    }
                    capture
                    if pages.isEmpty { filingField.padding(.top, 8) }
                    if !pages.isEmpty {
                        Divider()
                        if mode == .card && pages.count == 2 {
                            Toggle("Both sides on one page", isOn: $combineSides).toggleStyle(CheckStyle())
                        }
                        QualityControls(quality: $quality, limit: $limit)
                            .wispAnimation(.change, value: quality == .custom)
                        Text("Saving keeps the unadjusted pages. Locking the vault discards unsaved scans.")
                            .font(.footnote).foregroundStyle(WispStyle.secondary)
                    }
                }
                .padding(.horizontal, WispStyle.Space.page)
                .padding(.top, 4).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            if !pages.isEmpty {
                Divider()
                let outputCount = mode == .card && combineSides ? 1 : pages.count
                Button(action: save) {
                    Text(outputCount == 1 ? "Save 1 page" : "Save \(outputCount) pages").frame(maxWidth: .infinity)
                        .contentTransition(.opacity)
                        .wispAnimation(.feedback, value: outputCount)
                }
                .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .disabled((mode == .card && pages.count > 2) || !InstructionField.isValid(filing))
                .padding(.horizontal, WispStyle.Space.page)
                .padding(.vertical, 12)
            }
        }
        .disabled(task != nil)
        .overlay { EditorProgress(busy: task != nil) }
        .interactiveDismissDisabled(!pages.isEmpty || removed != nil || task != nil)
        #if DEBUG && (os(macOS) || targetEnvironment(simulator))
        .onAppear {
            let arguments = ProcessInfo.processInfo.arguments
            guard arguments.contains("-WispFixtures"), arguments.contains("-WispScanPages"),
                  pages.isEmpty, removed == nil, task == nil else { return }
            mode = .multipage
            ingest { _ in try ScannerExamples.images() }
        }
        #endif
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): ingest { try MediaWork.read(urls, maximumBytes: $0) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { issue = MediaFailure.unreadable.localizedDescription }
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showCamera) {
            DocumentCamera(maximumBytes: availableBytes) { result in
                showCamera = false
                switch result {
                case .success(let data): if !data.isEmpty { ingest { _ in data } }
                case .failure(let error): issue = error.localizedDescription
                }
            }.ignoresSafeArea()
        }
        #endif
        .sheet(isPresented: $crop) {
            if pages.indices.contains(current) {
                CropScan(page: pages[current]) { value in
                    do { try pages[current].edits.trim(to: value) }
                    catch { issue = error.localizedDescription }
                }
            }
        }
        .alert("Scan", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") {}
        } message: { Text(issue ?? "") }
        .confirmationDialog("Discard unsaved scans?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var filingField: some View {
        InstructionField(text: $filing, identifier: "instructions.scan")
        if !filing.trimmed.isEmpty { InstructionNotice() }
    }

    private var modeSymbol: String {
        switch mode {
        case .document: "doc.viewfinder"
        case .card: "person.text.rectangle"
        case .receipt: "receipt"
        case .multipage: "doc.on.doc"
        }
    }

    private var instructions: String {
        switch mode {
        case .document: "Capture a page or add images from Files. Check the edges and adjust the scan before saving."
        case .card: "Scan the front, then the back. Save on a single page or on separate pages."
        case .receipt: "Capture the full receipt, including the total. Pages will follow the length of the receipt."
        case .multipage: "Capture all pages in sequence. Review, rotate and rearrange them before saving one PDF."
        }
    }

    private var captureLabel: String {
        if mode == .card { return pages.isEmpty ? "Scan front" : "Scan back" }
        if !pages.isEmpty { return "Add pages" }
        return mode == .multipage ? "Scan pages" : "Scan \(mode.rawValue.lowercased())"
    }

    @ViewBuilder private var capture: some View {
        if mode == .card && pages.count > 2 {
            Text("ID cards have up to two sides. Remove extra pages or switch to Multipage.")
                .foregroundStyle(.red)
        } else if mode != .card || pages.count < 2 {
            #if os(iOS)
            if DocumentCamera.supported {
                Button { captureCamera(replacing: nil) } label: {
                    Label(captureLabel, systemImage: "viewfinder").frame(maxWidth: .infinity)
                }.buttonStyle(WispButtonStyle(primary: pages.isEmpty))
                    .controlSize(pages.isEmpty ? .large : .regular)
            } else if pages.isEmpty {
                Text("The document camera is unavailable on this device.")
                    .font(.footnote).foregroundStyle(WispStyle.secondary)
            }
            #else
            continuityButton(replacing: nil, title: "Scan with iPhone")
            if pages.isEmpty {
                Text("Choose Scan Documents in the device menu when a nearby iPhone is available.")
                    .font(.footnote).foregroundStyle(WispStyle.secondary)
            }
            #endif
            Button {
                retake = nil
                showImporter = true
            } label: {
                Label("Add from Files", systemImage: "folder").frame(maxWidth: .infinity)
            }
            #if os(iOS)
            .buttonStyle(WispButtonStyle(primary: pages.isEmpty && !DocumentCamera.supported))
            #else
            .buttonStyle(WispButtonStyle(primary: pages.isEmpty))
            #endif
            .controlSize(pages.isEmpty ? .large : .regular)
        }
    }

    @ViewBuilder private func editor(_ page: ScanPage) -> some View {
        HStack {
            PageStep(index: $current, count: pages.count)
            Spacer()
            if mode == .card {
                Text(current == 0 ? "Front" : "Back").font(.headline)
                    .contentTransition(.opacity)
                    .wispAnimation(.feedback, value: current)
            }
        }
        if mode == .multipage && pages.count > 1 { overview }
        ScanPreview(page: page)
            .id(page.id)
            .padding(10)
            .frame(maxWidth: .infinity)
            .frame(height: 246)
            .background(WispStyle.surface, in: WispStyle.rectangle)
        if let alerts = warnings[page.id], !alerts.isEmpty {
            Label(alerts.map(\.rawValue).joined(separator: " · ") + ". Check this page before saving.",
                  systemImage: "exclamationmark.triangle")
                .font(.footnote.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
        let others = pages.indices.filter { $0 != current && !(warnings[pages[$0].id] ?? []).isEmpty }
        if !others.isEmpty {
            Button("Also check \(others.count) other \(others.count == 1 ? "page" : "pages")") {
                if let next = others.first(where: { $0 > current }) ?? others.first { current = next }
            }.buttonStyle(.wispPress).font(.footnote.bold()).underline()
        }
        HStack(spacing: 0) {
            MediaIcon("Rotate clockwise", "rotate.right") { pages[current].edits.rotate() }
            MediaIcon("Crop page", "crop") { crop = true }
            Spacer()
            MediaIcon("Move page earlier", "arrow.left") {
                pages.swapAt(current, current - 1)
                current -= 1
            }.disabled(current == 0)
            MediaIcon("Move page later", "arrow.right") {
                pages.swapAt(current, current + 1)
                current += 1
            }.disabled(current + 1 == pages.count)
            Spacer()
            MediaIcon("Delete page", "trash") {
                removed = (current, page, warnings.removeValue(forKey: page.id) ?? [])
                pages.remove(at: current)
                current = min(current, max(0, pages.count - 1))
            }.foregroundStyle(.red)
        }
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            #if os(iOS)
            if DocumentCamera.supported {
                Button("Retake") { captureCamera(replacing: current) }.buttonStyle(WispButtonStyle())
            }
            #else
            continuityButton(replacing: current, title: "Retake")
            #endif
            if !textSize.isAccessibilitySize { Spacer() }
            Button("Replace from Files") {
                retake = current
                showImporter = true
            }.buttonStyle(.wispPress).font(.subheadline.weight(.semibold))
        }
        Divider()
        scanAdjustments
    }

    private var overview: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 10) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                        Button {
                            current = index
                        } label: {
                            VStack(spacing: 4) {
                                ScanPreview(page: page, maxSide: 150)
                                    .frame(width: 48, height: 60).padding(4)
                                    .background(WispStyle.surface, in: RoundedRectangle(cornerRadius: 9))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 9).strokeBorder(lineWidth: 1.5)
                                            .opacity(current == index ? 1 : 0)
                                            .wispAnimation(.feedback, value: current == index)
                                    }
                                Text("\(index + 1)").font(.caption.monospacedDigit())
                                    .fontWeight(current == index ? .bold : .regular)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Page \(index + 1)")
                        .accessibilityAddTraits(current == index ? .isSelected : [])
                        .id(index)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: current) { reader.scrollTo(current, anchor: .center) }
        }
    }

    private var scanAdjustments: some View {
        let edits = Binding<ScanAdjustments>(
            get: { pages.indices.contains(current) ? pages[current].edits : ScanAdjustments() },
            set: { if pages.indices.contains(current) { pages[current].edits = $0 } }
        )
        return VStack(alignment: .leading, spacing: 10) {
            MediaPicker(title: "Color", value: edits.color)
            adjustment("Brightness", value: edits.brightness, in: -0.4...0.4)
            adjustment("Contrast", value: edits.contrast, in: 0.5...2)
            adjustment("Shadow reduction", value: edits.shadows, in: 0...1)
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout())
            layout {
                Button("Reset page") { edits.wrappedValue = ScanAdjustments() }
                if !textSize.isAccessibilitySize { Spacer() }
                if pages.count > 1 {
                    Button("Apply tone to all") {
                        let selected = edits.wrappedValue
                        for index in pages.indices {
                            pages[index].edits.color = selected.color
                            pages[index].edits.brightness = selected.brightness
                            pages[index].edits.contrast = selected.contrast
                            pages[index].edits.shadows = selected.shadows
                        }
                    }
                }
            }.buttonStyle(.wispPress).font(.subheadline.weight(.medium)).frame(minHeight: WispStyle.minimumTap)
        }
    }

    private func adjustment(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit()
                    .foregroundStyle(WispStyle.secondary)
            }.font(.subheadline)
            Slider(value: value, in: range, step: 0.01).accessibilityLabel(title)
        }
    }

    #if os(iOS)
    private func captureCamera(replacing index: Int?) {
        retake = index
        Task {
            if await DocumentCamera.authorized() { showCamera = true }
            else { issue = MediaFailure.noCamera.localizedDescription }
        }
    }
    #else
    private func continuityButton(replacing index: Int?, title: String) -> some View {
        ContinuityScanButton(label: title) { data in
            retake = index
            ingest { _ in [data] }
        } fromFinder: {
            retake = index
            showImporter = true
        }
        .frame(minWidth: 110, maxWidth: .infinity, minHeight: pages.isEmpty ? 54 : WispStyle.minimumTap)
        .background(WispStyle.surface, in: Capsule())
    }
    #endif

    private func close() {
        if pages.isEmpty && removed == nil { dismiss() }
        else { discard = true }
    }

    private var availableBytes: Int {
        var retained = pages
        if retake == nil, let removed { retained.append(removed.page) }
        return (try? ScanPage.availableBytes(after: retained)) ?? 0
    }

    private func ingest(_ read: @escaping @Sendable (Int) throws -> [Data]) {
        let color = defaultColor
        let index = retake
        let available = availableBytes
        retake = nil
        task = Task {
            defer { task = nil }
            do {
                let result = try await MediaWork.run {
                    var remaining = available
                    let incoming = try read(available).flatMap { bytes in
                        guard bytes.count <= remaining else { throw MediaFailure.tooLarge }
                        remaining -= bytes.count
                        return try ScanPage.load(bytes, color: color)
                    }
                    let warnings = try incoming.map { page in
                        try Task.checkCancellation()
                        return try autoreleasepool { (page.id, try page.inspect()) }
                    }
                    return (incoming, warnings)
                }
                guard !result.0.isEmpty else { return }
                if let index, pages.indices.contains(index) {
                    let prior = pages[index]
                    removed = (index, prior, warnings.removeValue(forKey: prior.id) ?? [])
                    pages.replaceSubrange(index...index, with: result.0)
                    current = index
                } else {
                    let first = pages.count
                    pages.append(contentsOf: result.0)
                    current = first
                }
                for (id, alerts) in result.1 { warnings[id] = alerts }
            } catch is CancellationError {
            } catch { issue = error.localizedDescription }
        }
    }

    private func save() {
        task = Task {
            defer { task = nil }
            do {
                let job = ScanJob(pages: pages, mode: mode, bothSidesTogether: combineSides, quality: quality,
                                  maximumBytes: try quality == .custom ? limit.bytes() : nil)
                let result = try await MediaWork.run { try job.prepare() }
                try await onSave(result.original, result.edited, filing.trimmed)
                dismiss()
            } catch is CancellationError {
            } catch { issue = error.localizedDescription }
        }
    }
}

#if DEBUG && (os(macOS) || targetEnvironment(simulator))
/// The first fictional page is sideways so a clockwise turn corrects it in the editor.
private enum ScannerExamples {
    static func images() throws -> [Data] {
        try [true, false].map { front in
            guard let canvas = CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw MediaFailure.failedWrite }
            canvas.scaleBy(x: 2, y: 2)
            canvas.setFillColor(gray: 0.96, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
            func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 17, bold: Bool = false) {
                let name = bold ? "Helvetica-Bold" : "Helvetica"
                let font = CTFontCreateWithName(name as CFString, size, nil)
                let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
                let string = NSAttributedString(string: text, attributes: attributes)
                canvas.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(string), canvas)
            }
            canvas.setFillColor(gray: 0.1, alpha: 1)
            line("Example Office Supply", 52, 712, 28, bold: true)
            line(front ? "Invoice" : "Packing list", 52, 622, 40, bold: true)
            line("December 12, 2026", 52, 584)
            line("Description", 52, 490, bold: true)
            line(front ? "Amount" : "Quantity", 454, 490, bold: true)
            canvas.fill(CGRect(x: 52, y: 476, width: 508, height: 1))
            line("Recycled copy paper", 52, 432)
            line(front ? "$18.00" : "2", 454, 432)
            line("Document folders", 52, 390)
            line(front ? "$10.00" : "1", 454, 390)
            canvas.fill(CGRect(x: 52, y: 358, width: 508, height: 1))
            line("Total", 52, 312, 20, bold: true)
            line(front ? "$28.00" : "3", 454, 312, 20, bold: true)
            line("Fictional document for interface testing", 52, 56, 13)
            line(front ? "1 / 2" : "2 / 2", 520, 56, 13)
            guard let image = canvas.makeImage() else { throw MediaFailure.failedWrite }
            let input = front ? try ScanAdjustments(rotation: 3).render(image) : image
            return try PDFTools.encode(input, type: .png)
        }
    }
}
#endif

private struct ScanPreview: View {
    let page: ScanPage
    var maxSide: CGFloat = 1050
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if failed { Text("Could not preview this page.") }
            else if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay(Rectangle().strokeBorder(WispStyle.separator, lineWidth: 0.5))
            } else { ProgressView() }
        }
        .task(id: page.edits) {
            do {
                try await Task.sleep(for: .milliseconds(65))
                image = try await MediaWork.run { [page, maxSide] in try page.preview(maxSide: maxSide) }
                failed = false
            } catch is CancellationError {
            } catch { failed = true }
        }
    }
}

private struct CropScan: View {
    let page: ScanPage
    let commit: (CGRect) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var selection: CGRect?
    @State private var failed = false

    var body: some View {
        MediaPanel(title: "Crop page", close: { dismiss() }) {
            Text("Drag around the part to keep.").font(.subheadline)
                .foregroundStyle(WispStyle.secondary)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(8)
            if let image {
                RegionCanvas(image: image, regions: selection.map { [$0] } ?? [], cropping: true) { selection = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(WispStyle.surface)
            } else if failed { Text("This page cannot be previewed.") }
            else { ProgressView() }
            Button {
                if let selection { commit(selection); dismiss() }
            } label: {
                Text("Crop").frame(maxWidth: .infinity)
            }
            .buttonStyle(WispButtonStyle(primary: true)).controlSize(.large)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .disabled(selection == nil)
            .padding(.horizontal, WispStyle.Space.page).padding(.vertical, 12)
        }
        .task {
            do { image = try await MediaWork.run { try page.preview(maxSide: 2200) } }
            catch { failed = true }
        }
    }
}
