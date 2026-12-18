import Foundation
import CoreImage
import ImageIO
import PDFKit

enum ScanColor: String, CaseIterable, Codable, Sendable {
    case original = "Original color"
    case grayscale = "Grayscale"
    case monochrome = "Black and white"
}

enum ScanMode: String, CaseIterable, Sendable {
    case document = "Document"
    case card = "ID card"
    case receipt = "Receipt"
    case multipage = "Multipage"
}

struct ScanAdjustments: Equatable, Sendable {
    var color: ScanColor = .original
    var brightness: Double = 0
    var contrast: Double = 1
    var shadows: Double = 0
    var rotation = 0
    var crop = CGRect(x: 0, y: 0, width: 1, height: 1)

    mutating func rotate() {
        rotation = (rotation + 1) % 4
        crop = CGRect(x: 1 - crop.maxY, y: crop.minX, width: crop.height, height: crop.width)
    }

    mutating func trim(to rect: CGRect) throws {
        let rect = try RenderedPage.normalized(rect)
        guard rect.width > 0.01, rect.height > 0.01 else { throw MediaFailure.invalidRegion }
        crop = CGRect(x: crop.minX + rect.minX * crop.width, y: crop.minY + rect.minY * crop.height,
                      width: crop.width * rect.width, height: crop.height * rect.height)
    }

    func render(_ input: CGImage, maxSide: CGFloat? = nil) throws -> CGImage {
        if maxSide == nil && self == ScanAdjustments() { return input }
        let orientation: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        var image = CIImage(cgImage: input).oriented(orientation[rotation])
        let frame = image.extent
        let area = CGRect(x: frame.minX + crop.minX * frame.width, y: frame.minY + (1 - crop.maxY) * frame.height,
                          width: frame.width * crop.width, height: frame.height * crop.height).integral.intersection(frame)
        guard !area.isEmpty else { throw MediaFailure.invalidRegion }
        image = image.cropped(to: area).transformed(by: CGAffineTransform(translationX: -area.minX, y: -area.minY))
        if let maxSide, maxSide < max(area.width, area.height) {
            let scale = maxSide / max(area.width, area.height)
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        if shadows > 0 {
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": shadows, "inputHighlightAmount": 1
            ])
        }
        if color != .original || brightness != 0 || contrast != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: color == .original ? 1 : 0,
                kCIInputBrightnessKey: brightness,
                kCIInputContrastKey: contrast
            ])
        }
        if color == .monochrome {
            image = image.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.36])
        }
        guard let result = CIContext().createCGImage(image, from: image.extent) else { throw MediaFailure.failedWrite }
        return result
    }
}

struct ScanPage: Identifiable, Sendable {
    enum Source: Sendable {
        case image(Data, Int)
        case pdf(Data, Int)
    }

    let id = UUID()
    let sourceID: UUID
    let source: Source
    var edits: ScanAdjustments

    static func availableBytes(after pages: [ScanPage]) throws -> Int {
        var remaining = PDFTools.interactiveLimit
        var seen = Set<UUID>()
        for page in pages where seen.insert(page.sourceID).inserted {
            switch page.source {
            case .image(let data, _), .pdf(let data, _):
                guard data.count <= remaining else { throw MediaFailure.tooLarge }
                remaining -= data.count
            }
        }
        return remaining
    }

    static func load(_ input: Data, color: ScanColor) throws -> [ScanPage] {
        guard input.count <= PDFTools.interactiveLimit else { throw MediaFailure.tooLarge }
        let sourceID = UUID()
        let settings = ScanAdjustments(color: color)
        if let images = CGImageSourceCreateWithData(input as CFData, nil),
           CGImageSourceGetType(images) as String? != "com.adobe.pdf" {
            let count = CGImageSourceGetCount(images)
            guard count > 0 else { throw MediaFailure.unreadable }
            return try (0..<count).map { index in
                try Task.checkCancellation()
                try autoreleasepool { _ = try PDFTools.image(images, index: index) }
                return ScanPage(sourceID: sourceID, source: .image(input, index), edits: settings)
            }
        }
        let pdf = try PDFTools.open(input)
        guard pdf.allowsCopying && pdf.allowsDocumentAssembly else { throw MediaFailure.restricted }
        return (0..<pdf.pageCount).map { ScanPage(sourceID: sourceID, source: .pdf(input, $0), edits: settings) }
    }

    func inspect() throws -> [ScanWarning] {
        // The contrast and sharpness checks use a 320-pixel sample. Avoid rendering
        // a print-size page just to reduce it again, but retain the true size check.
        if case .pdf(let data, let index) = source {
            let page = try RenderedPage(PDFTools.open(data), at: index)
            let size = try page.rasterSize()
            return try ScanWarning.inspect(page.bitmap(maxSide: 1024), shorterSide: min(size.width, size.height))
        }
        return try ScanWarning.inspect(original())
    }

    func original() throws -> CGImage {
        switch source {
        case .image(let data, let index):
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw MediaFailure.unreadable }
            return try PDFTools.image(source, index: index)
        case .pdf(let data, let index):
            return try RenderedPage(PDFTools.open(data), at: index).bitmap()
        }
    }

    func preview(maxSide: CGFloat) throws -> CGImage {
        let side = min(8192, maxSide / max(0.01, min(edits.crop.width, edits.crop.height)))
        let input: CGImage
        switch source {
        case .image(let data, let index):
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(side.rounded(.up))
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            else { throw MediaFailure.unreadable }
            input = image
        case .pdf(let data, let index):
            input = try RenderedPage(PDFTools.open(data), at: index).bitmap(maxSide: side)
        }
        return try edits.render(input, maxSide: maxSide)
    }

    func uneditedPDF() throws -> Data {
        switch source {
        case .pdf(let data, let index):
            if index == 0, try PDFTools.open(data).pageCount == 1 { return data }
            return try PDFTools.edited(data, pages: [PageEdit(index: index)])
        case .image:
            return try PDFTools.makePDF(pageCount: 1) { context, _ in
                let source = try original()
                let bounds = CGRect(origin: .zero, size: PDFTools.imageSize(source))
                PDFTools.beginPage(context, bounds: bounds)
                context.draw(source, in: bounds)
                context.endPDFPage()
            }
        }
    }
}

struct ScanJob: Sendable {
    var pages: [ScanPage]
    var mode: ScanMode
    var bothSidesTogether = true
    var quality: PDFQuality = .original
    var maximumBytes: Int?

    func prepare() throws -> (original: Data, edited: Data) {
        guard !pages.isEmpty, mode != .card || pages.count <= 2 else { throw MediaFailure.invalidPage }
        _ = try ScanPage.availableBytes(after: pages)
        let combined = mode == .card && bothSidesTogether && pages.count == 2
        let original: Data
        if pages.count == 1 {
            original = try pages[0].uneditedPDF()
        } else if pages.allSatisfy({ if case .image = $0.source { true } else { false } }) {
            original = try PDFTools.makePDF(pageCount: pages.count) { context, index in
                let input = try pages[index].original()
                let frame = CGRect(origin: .zero, size: PDFTools.imageSize(input))
                PDFTools.beginPage(context, bounds: frame)
                context.draw(input, in: frame)
                context.endPDFPage()
            }
        } else {
            original = try PDFTools.assembleScan(pages)
        }
        let unchanged = !combined && mode != .receipt && pages.allSatisfy { $0.edits == ScanAdjustments() }
        let fullQuality = unchanged ? original : try PDFTools.makePDF(pageCount: combined ? 1 : pages.count) { context, index in
            if combined {
                let size = CGSize(width: 612, height: 792)
                PDFTools.beginPage(context, bounds: CGRect(origin: .zero, size: size))
                for (offset, page) in pages.enumerated() {
                    try autoreleasepool {
                        let image = try page.edits.render(page.original())
                        let scale = min(500 / CGFloat(image.width), 320 / CGFloat(image.height))
                        let width = CGFloat(image.width) * scale
                        let height = CGFloat(image.height) * scale
                        let centerY: CGFloat = offset == 0 ? 580 : 212
                        context.draw(image, in: CGRect(x: (size.width - width) / 2, y: centerY - height / 2,
                                                       width: width, height: height))
                    }
                }
            } else {
                let page = pages[index]
                let image = try page.edits.render(page.original())
                var size = PDFTools.imageSize(image)
                if mode == .receipt {
                    // Use the width of a standard 80 mm thermal roll and retain the entire receipt.
                    let scale = min(226.77 / CGFloat(image.width), 14_400 / CGFloat(image.height))
                    size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                }
                let frame = CGRect(origin: .zero, size: size)
                PDFTools.beginPage(context, bounds: frame)
                context.draw(image, in: frame)
            }
            context.endPDFPage()
        }
        if quality == .original { return (original, fullQuality) }
        let export = PDFExport(quality: quality, maximumBytes: maximumBytes)
        return (original, try export.prepare(fullQuality).data)
    }
}

/// Conservative, local heuristics. These are retake suggestions, never grounds to discard a scan.
enum ScanWarning: String, Sendable, CaseIterable {
    case resolution = "Low resolution"
    case contrast = "Very little contrast"
    case blur = "Possible blur"
    case glare = "Possible glare"

    static func inspect(_ input: CGImage, shorterSide: Int? = nil) -> [ScanWarning] {
        let width = 320
        let height = 320
        var result = [ScanWarning]()
        if (shorterSide ?? min(input.width, input.height)) < 500 { result.append(.resolution) }
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            context.interpolationQuality = .high
            context.draw(input, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var edgeEnergy = 0
        var clipped = [Int](repeating: 0, count: 100)
        var dark = clipped
        var histogram = [Int](repeating: 0, count: 256)
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let center = Int(pixels[i])
                let laplace = 4 * center - Int(pixels[i - 1]) - Int(pixels[i + 1])
                    - Int(pixels[i - width]) - Int(pixels[i + width])
                edgeEnergy += laplace * laplace
                histogram[center] += 1
                let tile = (y / 32) * 10 + x / 32
                if center >= 252 { clipped[tile] += 1 }
                if center < 185 { dark[tile] += 1 }
            }
        }
        var sum = 0
        let lower = histogram.firstIndex { sum += $0; return sum > 300 } ?? 0
        sum = 0
        let upper = histogram.reversed().firstIndex { sum += $0; return sum > 300 }
            .map { histogram.index(before: $0.base) } ?? 255
        if upper - lower < 45 {
            result.append(.contrast)
        } else if edgeEnergy / pixels.count < 95 {
            result.append(.blur)
        }
        let hasGlare = (11..<89).contains { tile in
            guard tile % 10 != 0, tile % 10 != 9, clipped[tile] >= 890 else { return false }
            return [tile - 10, tile - 1, tile + 1, tile + 10].allSatisfy { dark[$0] > 115 && clipped[$0] < 460 }
        }
        if hasGlare { result.append(.glare) }
        return result
    }
}
