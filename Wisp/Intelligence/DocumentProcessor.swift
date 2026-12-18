import CoreText
import Foundation
import ImageIO
import PDFKit
import Vision
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum ExtractionError: LocalizedError, Equatable {
    case locked, unreadable, unsupported, tooLarge, noText, restricted

    var errorDescription: String? {
        switch self {
        case .locked: "This document needs a valid password."
        case .unreadable: "The document could not be read. Check the original file."
        case .unsupported: "Text extraction is unavailable for this format."
        case .tooLarge: "The document exceeds the limits for on-device text extraction."
        case .noText: "No text was recognized. Check the scan or try another language."
        case .restricted: "The document restricts copying. Unlock it with the owner password."
        }
    }
}

enum DocumentProcessor {
    private static let images = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp", "webp"]
    private static let textLimit = 16 * 1024 * 1024

    @concurrent
    static func extract(
        data: Data, extension ext: String, password: String? = nil,
        resuming: [String] = [], forceOCR: Bool = false,
        checkpoint: (@Sendable (String, Int, Int) async -> Void)? = nil,
        progress: @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async throws -> [String] {
        try Task.checkCancellation()
        let source = try Source(data: data, ext: ext.lowercased(), password: password)
        let total = source.count
        guard total > 0 else { throw ExtractionError.unreadable }
        guard total <= 10_000 else { throw ExtractionError.tooLarge }
        var pages = resuming.count <= total ? resuming : []
        var length = pages.reduce(0) { $0 + $1.utf8.count }
        guard length <= textLimit else { throw ExtractionError.tooLarge }
        for index in pages.count..<total {
            try Task.checkCancellation()
            let text: String
            if case .text(let strings) = source {
                text = strings[index]
            } else {
                let page = try autoreleasepool { try source.page(index, forExport: false) }
                let original = page.digitalText
                if !forceOCR && !original.isEmpty {
                    text = original
                } else {
                    let lines = try await recognize(page)
                    let result = lines.map(\.text).joined(separator: "\n")
                    text = result.isEmpty ? original : result
                }
            }
            try Task.checkCancellation()
            length += text.utf8.count
            guard length <= textLimit else { throw ExtractionError.tooLarge }
            pages.append(text)
            await checkpoint?(text, index + 1, total)
            await progress(index + 1, total)
        }
        guard pages.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw ExtractionError.noText
        }
        return pages
    }

    /// Creates a separate copy. Each raster-only page gets a selectable, invisible text layer.
    @concurrent
    static func searchablePDF(
        data: Data, extension ext: String, password: String? = nil,
        progress: @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async throws -> Data {
        let source = try Source(data: data, ext: ext.lowercased(), password: password)
        guard source.count > 0 else { throw ExtractionError.unreadable }
        guard source.count <= 10_000 else { throw ExtractionError.tooLarge }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw ExtractionError.unreadable }
        var hasText = false
        for index in 0..<source.count {
            try Task.checkCancellation()
            let page = try autoreleasepool { try source.page(index, forExport: true) }
            let digitalText = page.digitalText
            let lines = digitalText.isEmpty ? try await recognize(page) : []
            hasText = hasText || !lines.isEmpty || !digitalText.isEmpty
            try Task.checkCancellation()
            autoreleasepool {
                var bounds = page.bounds
                let mediaBox = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
                context.beginPDFPage([kCGPDFContextMediaBox: mediaBox] as CFDictionary)
                context.saveGState()
                page.draw(in: context)
                context.restoreGState()
                for line in lines { line.add(to: context, size: bounds.size) }
                context.endPDFPage()
            }
            await progress(index + 1, source.count)
        }
        context.closePDF()
        guard hasText else { throw ExtractionError.noText }
        let result = output as Data
        guard let copy = PDFDocument(data: result), copy.pageCount == source.count else {
            throw ExtractionError.unreadable
        }
        return result
    }

    private enum Source {
        case pdf(PDFDocument)
        case image(CGImageSource)
        case text([String])

        init(data: Data, ext: String, password: String?) throws {
            guard !data.isEmpty else { throw ExtractionError.unreadable }
            switch ext {
            case "pdf":
                guard let pdf = PDFDocument(data: data) else { throw ExtractionError.unreadable }
                if let password, pdf.isLocked || !pdf.allowsCopying {
                    _ = pdf.unlock(withPassword: password)
                }
                guard !pdf.isLocked else { throw ExtractionError.locked }
                guard pdf.allowsCopying else { throw ExtractionError.restricted }
                self = .pdf(pdf)
            case "txt", "csv", "tsv", "md":
                guard data.count <= textLimit else { throw ExtractionError.tooLarge }
                let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
                guard let string = String(data: data, encoding: utf16 ? .utf16 : .utf8),
                      !string.contains("\0") else { throw ExtractionError.unreadable }
                self = .text(try DocumentProcessor.plainPages(string))
            case "rtf":
                guard data.count <= textLimit else { throw ExtractionError.tooLarge }
                // Require an actual RTF header and explicitly select the native RTF decoder.
                // Never let an untrusted file trigger HTML decoding or resource loading.
                guard data.starts(with: Data(#"{\rtf"#.utf8)),
                      let text = try? NSAttributedString(
                        data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                        documentAttributes: nil
                      ).string else { throw ExtractionError.unreadable }
                self = .text(try DocumentProcessor.plainPages(text))
            case "docx", "xlsx", "doc", "xls":
                self = .text(try OfficeText.extract(data, ext: ext))
            case let format where images.contains(format):
                guard let image = CGImageSourceCreateWithData(data as CFData, nil) else {
                    throw ExtractionError.unreadable
                }
                self = .image(image)
            default:
                throw ExtractionError.unsupported
            }
        }

        var count: Int {
            switch self {
            case .pdf(let pdf): pdf.pageCount
            case .image(let image): CGImageSourceGetCount(image)
            case .text(let pages): pages.count
            }
        }

        func page(_ index: Int, forExport: Bool) throws -> Page {
            switch self {
            case .pdf(let pdf):
                guard let page = pdf.page(at: index) else { throw ExtractionError.unreadable }
                let size = page.bounds(for: .cropBox).size
                guard size.width >= 1, size.height >= 1, max(size.width, size.height) <= 100_000 else {
                    throw ExtractionError.unreadable
                }
                return .pdf(page)
            case .image(let source):
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: forExport ? 8192 : 3600,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
                      CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else {
                    throw ExtractionError.unreadable
                }
                return .image(image)
            case .text:
                throw ExtractionError.unsupported
            }
        }
    }

    static func plainPages(_ text: String) throws -> [String] {
        guard text.utf8.count <= textLimit else { throw ExtractionError.tooLarge }
        let pages = text.split(separator: "\u{c}", maxSplits: 10_000, omittingEmptySubsequences: false)
        guard pages.count <= 10_000 else { throw ExtractionError.tooLarge }
        return pages.map(String.init)
    }

    private enum Page {
        case pdf(PDFPage)
        case image(CGImage)

        var digitalText: String {
            guard case .pdf(let page) = self else { return "" }
            return autoreleasepool {
                page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
        }

        var bounds: CGRect {
            switch self {
            case .pdf(let page):
                let size = page.bounds(for: .cropBox).size
                let rotated = page.rotation % 180 != 0
                return CGRect(origin: .zero, size: rotated ? CGSize(width: size.height, height: size.width) : size)
            case .image(let image):
                let scale = min(1, 792 / CGFloat(max(image.width, image.height)))
                return CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            }
        }

        func draw(in context: CGContext) {
            switch self {
            case .pdf(let page):
                page.draw(with: .cropBox, to: context)
            case .image(let image):
                context.draw(image, in: bounds)
            }
        }

        func rasterized() throws -> CGImage {
            if case .image(let image) = self, max(image.width, image.height) <= 3600 { return image }
            let scale = min(4, 3600 / max(bounds.width, bounds.height))
            let width = max(1, Int(ceil(bounds.width * scale)))
            let height = max(1, Int(ceil(bounds.height * scale)))
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { throw ExtractionError.unreadable }
            context.scaleBy(x: scale, y: scale)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            draw(in: context)
            guard let result = context.makeImage() else { throw ExtractionError.unreadable }
            return result
        }
    }

    private static func recognitionRequest() -> RecognizeTextRequest {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = request.supportedRecognitionLanguages
        let preferred = ["en", "ru", "uz"].compactMap { code in
            supported.first { $0.languageCode?.identifier == code }
        }
        if !preferred.isEmpty { request.recognitionLanguages = preferred }
        return request
    }

    static var supportedLanguages: [String] {
        Set(recognitionRequest().supportedRecognitionLanguages.compactMap { $0.languageCode?.identifier }).sorted()
    }

    private static func recognize(_ page: Page) async throws -> [Line] {
        let image = try autoreleasepool { try page.rasterized() }
        let observations = try await recognitionRequest().perform(on: image)
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty else { return nil }
            return Line(text: candidate.string, rect: observation.boundingBox.cgRect)
        }
    }

    private struct Line {
        let text: String
        let rect: CGRect

        func add(to context: CGContext, size: CGSize) {
            let box = rect.applying(CGAffineTransform(scaleX: size.width, y: size.height))
            guard box.width > 0, box.height > 0 else { return }
            let font = CTFontCreateWithName("Helvetica" as CFString, box.height, nil)
            let string = NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            )
            let line = CTLineCreateWithAttributedString(string)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            guard width > 0 else { return }
            context.saveGState()
            context.translateBy(x: box.minX, y: box.minY + CTFontGetDescent(font))
            context.scaleBy(x: box.width / width, y: 1)
            context.textMatrix = .identity
            context.textPosition = .zero
            context.setTextDrawingMode(.invisible)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}
