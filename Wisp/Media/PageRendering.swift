import CoreGraphics
import Foundation
import PDFKit

/// Runs in a worker task. Each page uses the visible crop box and the PDF's own rotation.
struct RenderedPage {
    let page: PDFPage
    let size: CGSize
    private let source: CGPDFPage

    init(_ document: PDFDocument, at index: Int) throws {
        guard (0..<document.pageCount).contains(index), let page = document.page(at: index),
              let source = page.pageRef else { throw MediaFailure.invalidPage }
        let crop = source.getBoxRect(.cropBox).intersection(source.getBoxRect(.mediaBox))
        guard !crop.isNull, crop.width.isFinite, crop.height.isFinite, crop.width >= 1, crop.height >= 1,
              max(crop.width, crop.height) <= 100_000 else { throw MediaFailure.unreadable }
        self.page = page
        self.source = source
        self.size = source.rotationAngle % 180 == 0 ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    func rasterSize(dpi: CGFloat = 300, maxSide: CGFloat = 8192) throws -> (width: Int, height: Int) {
        guard dpi.isFinite, maxSide.isFinite else { throw MediaFailure.tooLarge }
        let scale = min(dpi / 72, min(8192, maxSide) / max(size.width, size.height), sqrt(20_000_000 / (size.width * size.height)))
        guard scale.isFinite, scale > 0 else { throw MediaFailure.tooLarge }
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        return (width, height)
    }

    /// Redactions are fractions in top-left display coordinates. Apply them in an opaque,
    /// fresh bitmap, never to a PDF context that might retain the text or source pixels.
    func bitmap(dpi: CGFloat = 300, maxSide: CGFloat = 8192, removing regions: [CGRect] = []) throws -> CGImage {
        let (width, height) = try rasterSize(dpi: dpi, maxSide: maxSide)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw MediaFailure.failedWrite }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.saveGState()
        // Quartz fits a PDF into a smaller destination but centers it without enlarging
        // when the destination is larger. Scale explicitly so marks line up at every DPI.
        context.scaleBy(x: bounds.width / size.width, y: bounds.height / size.height)
        let natural = CGRect(origin: .zero, size: size)
        context.concatenate(source.getDrawingTransform(.cropBox, rect: natural, rotate: 0, preserveAspectRatio: false))
        context.drawPDFPage(source)
        for annotation in page.annotations where annotation.shouldDisplay {
            annotation.draw(with: .cropBox, in: context)
        }
        context.restoreGState()
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        context.setFillColor(gray: 0, alpha: 1)
        for region in regions {
            let rect = try Self.normalized(region)
            let pixels = CGRect(x: rect.minX * bounds.width, y: (1 - rect.maxY) * bounds.height,
                                width: rect.width * bounds.width, height: rect.height * bounds.height)
            context.fill(pixels.integral.insetBy(dx: -1, dy: -1))
        }
        guard let image = context.makeImage() else { throw MediaFailure.failedWrite }
        return image
    }

    static func normalized(_ region: CGRect) throws -> CGRect {
        guard region.origin.x.isFinite, region.origin.y.isFinite,
              region.size.width > 0, region.size.height > 0,
              region.minX >= 0, region.minY >= 0, region.minX < 1, region.minY < 1,
              region.maxX <= 1.000001, region.maxY <= 1.000001 else { throw MediaFailure.invalidRegion }
        let clipped = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isEmpty else { throw MediaFailure.invalidRegion }
        return clipped
    }
}

struct PDFOutput: Sendable {
    let data: Data
    let ext: String
    var files: [(name: String, data: Data)] = []

    var size: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
}

struct PDFExport: Sendable {
    enum Format: String, CaseIterable {
        case pdf = "PDF"
        case jpeg = "JPEG"
        case png = "PNG"
        case split = "One PDF per page"
    }

    var format: Format = .pdf
    var quality: PDFQuality = .original
    var maximumBytes: Int?
    var selection = ""
    var redactions: [Int: [CGRect]] = [:]

    func prepare(_ data: Data, password: String = "") throws -> PDFOutput {
        let document = try PDFTools.open(data, password: password)
        guard document.allowsCopying else { throw MediaFailure.restricted }
        let pages = try PDFTools.pageIndices(selection, count: document.pageCount)
        let sanitizing = !redactions.isEmpty
        if sanitizing {
            // Never fall back to a source page or an unredacted export on invalid input.
            guard Set(redactions.keys).isSubset(of: pages),
                  !redactions.values.contains(where: { $0.isEmpty }) else { throw MediaFailure.invalidRegion }
            for region in redactions.values.joined() { _ = try RenderedPage.normalized(region) }
        }
        if format == .pdf {
            return PDFOutput(data: try pdf(data, document, pages, password: password, sanitizing: sanitizing), ext: "pdf")
        }

        var entries: [(String, Data)] = []
        var remaining = 180_000_000
        for index in pages {
            try Task.checkCancellation()
            let output: PDFOutput = try autoreleasepool {
                if format == .split {
                    return PDFOutput(data: try pdf(data, document, [index], password: password, sanitizing: sanitizing), ext: "pdf")
                }
                let page = try RenderedPage(document, at: index)
                let image = try page.bitmap(removing: redactions[index, default: []])
                let result = try PDFTools.encode(image, type: format == .jpeg ? .jpeg : .png, quality: 0.96)
                return PDFOutput(data: result, ext: format == .jpeg ? "jpg" : "png")
            }
            if pages.count == 1 { return output }
            remaining -= output.data.count
            guard remaining >= 0 else { throw MediaFailure.tooLarge }
            entries.append(("Page-\(index + 1).\(output.ext)", output.data))
        }
        return PDFOutput(data: try WispZIP.archive(entries), ext: "zip", files: entries)
    }

    private func pdf(_ data: Data, _ document: PDFDocument, _ pages: [Int], password: String, sanitizing: Bool) throws -> Data {
        var smallest = Int.max
        let custom = quality == .custom
        if custom && (maximumBytes ?? 0) <= 0 { throw MediaFailure.invalidSize }
        if !sanitizing && (custom || quality == .original) {
            let allPages = pages.elementsEqual(0..<document.pageCount)
            let exact = allPages && !document.isEncrypted
                ? data
                : try PDFTools.edited(data, pages: pages.map { PageEdit(index: $0) }, password: password)
            if !custom || exact.count <= (maximumBytes ?? 0) { return exact }
            smallest = exact.count
        }
        for settings in quality.rasterSettings {
            let result = try PDFTools.makePDF(pageCount: pages.count) { context, position in
                let index = pages[position]
                let page = try RenderedPage(document, at: index)
                let pixels = try page.bitmap(dpi: settings.dpi, removing: redactions[index, default: []])
                let output = quality == .original ? pixels : try PDFTools.jpeg(pixels, compression: settings.compression)
                let bounds = CGRect(origin: .zero, size: page.size)
                PDFTools.beginPage(context, bounds: bounds)
                context.draw(output, in: bounds)
                context.endPDFPage()
            }
            if !custom || result.count <= (maximumBytes ?? 0) { return result }
            smallest = min(smallest, result.count)
        }
        throw MediaFailure.impossibleSize(smallest)
    }
}
