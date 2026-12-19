import SwiftUI
import UniformTypeIdentifiers

enum MediaWork {
    static func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        let job = Task.detached(priority: .userInitiated, operation: body)
        return try await withTaskCancellationHandler {
            let value = try await job.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            job.cancel()
        }
    }

    static func read(_ urls: [URL], maximumBytes: Int = PDFTools.interactiveLimit) throws -> [Data] {
        var total = 0
        return try urls.map { url in
            try Task.checkCancellation()
            guard url.isFileURL else { throw MediaFailure.unreadable }
            let permitted = url.startAccessingSecurityScopedResource()
            defer { if permitted { url.stopAccessingSecurityScopedResource() } }
            let limit = min(maximumBytes, PDFTools.interactiveLimit) - total
            guard let size = try? VaultFiles.length(url), size > 0 else { throw MediaFailure.unreadable }
            guard size <= limit else { throw MediaFailure.tooLarge }
            let data: Data
            do {
                data = try VaultFiles.read(url, limit: size)
            } catch is CancellationError {
                throw CancellationError()
            } catch { throw MediaFailure.unreadable }
            guard data.count == size else { throw MediaFailure.unreadable }
            total += data.count
            return data
        }
    }
}

struct MediaGlyph: View {
    let symbol: String

    init(_ symbol: String) { self.symbol = symbol }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .contentTransition(.opacity)
            .wispAnimation(.feedback, value: symbol)
            .frame(width: WispStyle.minimumTap, height: WispStyle.minimumTap)
            .background(WispStyle.surface, in: Circle().inset(by: 4))
            .contentShape(Rectangle())
    }
}

struct MediaIcon: View {
    let label: String
    let symbol: String
    let action: () -> Void

    init(_ label: String, _ symbol: String, action: @escaping () -> Void) {
        self.label = label
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) { MediaGlyph(symbol) }
            .buttonStyle(.wispPress)
            .accessibilityLabel(label)
            .help(label)
    }
}

struct MenuValue: View {
    let text: String
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(textSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.bold()).foregroundStyle(WispStyle.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .frame(minHeight: 36)
        .background(WispStyle.surface, in: WispStyle.rectangle)
        .frame(minHeight: WispStyle.minimumTap)
        .contentShape(Rectangle())
    }
}

struct MediaPicker<Option: RawRepresentable & Hashable & CaseIterable>: View where Option.RawValue == String {
    let title: String
    @Binding var value: Option
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize && !title.isEmpty
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        layout {
            if !title.isEmpty {
                Text(title).font(.body.weight(.medium))
                if !stacked { Spacer() }
            }
            Menu {
                ForEach(Array(Option.allCases), id: \.self) { item in
                    Button {
                        value = item
                    } label: {
                        if item == value { Label(item.rawValue, systemImage: "checkmark") }
                        else { Text(item.rawValue) }
                    }
                }
            } label: {
                MenuValue(value.rawValue)
                    .contentTransition(.opacity)
                    .wispAnimation(.feedback, value: value)
            }
            .plainMenu()
            .accessibilityLabel(title.isEmpty ? "File size unit" : title)
            .accessibilityValue(value.rawValue)
        }
    }
}

struct FileSizeLimit {
    var value = "5"
    var unit = Unit.megabytes

    enum Unit: String, CaseIterable {
        case kilobytes = "KB"
        case megabytes = "MB"
    }

    func bytes() throws -> Int {
        let number = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let amount = Double(number), amount.isFinite, amount > 0, amount <= 1_000_000 else {
            throw MediaFailure.invalidSize
        }
        let result = Int(amount * (unit == .kilobytes ? 1_000 : 1_000_000))
        guard result > 0 else { throw MediaFailure.invalidSize }
        return result
    }
}

struct QualityControls: View {
    @Binding var quality: PDFQuality
    @Binding var limit: FileSizeLimit
    @Environment(\.dynamicTypeSize) private var textSize
    var body: some View {
        MediaPicker(title: "Quality", value: $quality)
        if quality == .custom {
            let stacked = textSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
            layout {
                Text("Maximum").font(.body.weight(.medium))
                if !stacked { Spacer() }
                HStack {
                    TextField("Size", text: $limit.value)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .padding(.horizontal, 10)
                        .frame(width: stacked ? 156 : 96)
                        .frame(minHeight: WispStyle.minimumTap)
                        .wispSurface()
                    MediaPicker(title: "", value: $limit.unit).fixedSize()
                }
            }
        }
    }
}

struct MediaPanel<Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: title, close: close)
            content()
        }
        .foregroundStyle(WispStyle.ink)
        .background(WispStyle.paper)
        .tint(WispStyle.ink)
        .preferredColorScheme(.light)
        #if os(iOS)
        .presentationBackground(WispStyle.paper)
        #else
        .frame(minWidth: 500, idealWidth: 620, maxWidth: .infinity, minHeight: 480, idealHeight: 660, maxHeight: .infinity)
        #endif
    }
}

struct EditorProgress: View {
    let busy: Bool

    var body: some View {
        ZStack {
            if busy { ProgressView().padding().wispSurface() }
        }
        .wispAnimation(.feedback, value: busy)
        .allowsHitTesting(false)
    }
}

struct PageStep: View {
    @Binding var index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 0) {
            MediaIcon("Previous page", "chevron.left") { index -= 1 }.disabled(index <= 0)
            Text("\(index + 1) / \(count)").font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1)
                .contentTransition(.opacity)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .minimumScaleFactor(0.65)
                .accessibilityLabel("Page \(index + 1) of \(count)")
            MediaIcon("Next page", "chevron.right") { index += 1 }.disabled(index + 1 >= count)
        }
        .wispAnimation(.feedback, value: index)
    }
}

/// The displayed image and saved rectangles share top-left, fractional coordinates.
struct RegionCanvas: View {
    let image: CGImage
    let regions: [CGRect]
    let cropping: Bool
    let commit: (CGRect) -> Void
    @GestureState private var draft: CGRect?

    var body: some View {
        Image(image, scale: 1, label: Text(cropping ? "Crop page" : "Redaction canvas"))
            .resizable()
            .aspectRatio(CGFloat(image.width) / CGFloat(image.height), contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        ForEach(Array(regions.enumerated()), id: \.offset) { _, rect in
                            mark(rect, in: size)
                        }
                        if let draft { mark(draft, in: size) }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2)
                        .updating($draft) { drag, rect, _ in rect = region(drag, in: size) }
                        .onEnded { drag in
                            let rect = region(drag, in: size)
                            if !rect.isEmpty { commit(rect) }
                        })
                }
            }
            .clipped()
            .overlay(Rectangle().strokeBorder(WispStyle.separator, lineWidth: 0.5).allowsHitTesting(false))
            .accessibilityElement(children: .ignore)
            .accessibilityHidden(false)
            .accessibilityLabel(cropping ? "Drag to crop the page" : "Drag to cover sensitive content")
    }

    private func mark(_ rect: CGRect, in size: CGSize) -> some View {
        Rectangle()
            .fill(cropping ? Color.clear : WispStyle.ink)
            .overlay { if cropping { Rectangle().strokeBorder(WispStyle.ink, style: StrokeStyle(lineWidth: 2, dash: [6, 3])) } }
            .frame(width: rect.width * size.width, height: rect.height * size.height)
            .offset(x: rect.minX * size.width, y: rect.minY * size.height)
    }

    private func region(_ value: DragGesture.Value, in size: CGSize) -> CGRect {
        let start = value.startLocation
        let end = value.location
        let bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(CGRect(origin: .zero, size: size))
        guard !bounds.isEmpty, size.width > 0, size.height > 0 else { return .zero }
        return CGRect(x: bounds.minX / size.width, y: bounds.minY / size.height,
                      width: bounds.width / size.width, height: bounds.height / size.height)
    }
}
