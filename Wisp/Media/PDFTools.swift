import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum PDFQuality: String, CaseIterable, Codable, Sendable {
    case original = "Original quality"
    case high = "High quality"
    case balanced = "Balanced"
    case small = "Small file size"
    case custom = "Custom maximum"

    var rasterSettings: [(dpi: CGFloat, compression: CGFloat)] {
        switch self {
        case .original: [(300, 1)]
        case .high: [(240, 0.92)]
        case .balanced: [(180, 0.8)]
        case .small: [(140, 0.66)]
        case .custom: [(260, 0.94), (220, 0.88), (180, 0.8), (160, 0.72), (140, 0.66)]
        }
    }
}

enum ScanFormat: String, CaseIterable, Codable, Sendable {
    case pdf = "PDF"
    case jpeg = "JPEG"
    case png = "PNG"
}

enum MediaFailure: LocalizedError {
    case unreadable, locked, restricted, invalidSize, invalidPage, tooLarge, failedWrite, invalidRegion, noCamera, printFailed
    case impossibleSize(Int)

    var errorDescription: String? {
        switch self {
        case .unreadable: "This page could not be read. Choose a readable PDF or image."
        case .locked: "This PDF needs a valid password before it can be opened."
        case .restricted: "This PDF does not allow the requested operation."
        case .invalidSize: "Enter a positive maximum file size in KB or MB."
        case .invalidPage: "Choose at least one page in the document. Use page numbers or ranges such as 1, 3-5."
        case .tooLarge: "This exceeds the interactive processing limit. Try a smaller image or fewer pages."
        case .failedWrite: "The new copy could not be created. The source has not been changed."
        case .invalidRegion: "Draw a region within the page and try again."
        case .noCamera: "The scanner is unavailable. Allow camera access in Settings or add a document from Files."
        case .printFailed: "Printing is unavailable for this document."
        case .impossibleSize(let bytes):
            "The smallest copy within the quality limits was \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)). Increase the maximum or export fewer pages."
        }
    }
}

struct PageEdit: Equatable, Sendable, Identifiable {
    let index: Int
    var turns = 0
    var id: Int { index }
}

enum PDFTools {
    static let interactiveLimit = 256 * 1024 * 1024

    static func open(_ data: Data, password: String = "") throws -> PDFDocument {
        guard let pdf = PDFDocument(data: data) else { throw MediaFailure.unreadable }
        if pdf.isLocked && !pdf.unlock(withPassword: password) { throw MediaFailure.locked }
        guard pdf.pageCount > 0 else { throw MediaFailure.unreadable }
        return pdf
    }

    /// Keep the source bytes intact unless image conversion is required.
    static func asPDF(_ data: Data, password: String = "") throws -> Data {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetType(source) as String? != UTType.pdf.identifier {
            let count = CGImageSourceGetCount(source)
            guard count > 0 else { throw MediaFailure.unreadable }
            return try makePDF(pageCount: count) { context, index in
                let image = try image(source, index: index)
                let size = imageSize(image)
                let page = CGRect(origin: .zero, size: size)
                beginPage(context, bounds: page)
                context.draw(image, in: page)
                context.endPDFPage()
            }
        }
        _ = try open(data, password: password)
        return data
    }

    static func merge(_ documents: [Data]) throws -> Data {
        guard !documents.isEmpty else { throw MediaFailure.invalidPage }
        let output = PDFDocument()
        for data in documents {
            try Task.checkCancellation()
            let input = try open(asPDF(data))
            guard input.allowsDocumentAssembly && input.allowsCopying else { throw MediaFailure.restricted }
            for index in 0..<input.pageCount {
                try append(input, to: output, edit: PageEdit(index: index))
            }
        }
        return try serialized(output)
    }

    // Copy native pages straight into the result. Splitting an imported PDF into
    // individual files first reopens the same input and duplicates shared resources.
    static func assembleScan(_ pages: [ScanPage]) throws -> Data {
        guard !pages.isEmpty else { throw MediaFailure.invalidPage }
        let output = PDFDocument()
        var previous: (id: UUID, document: PDFDocument)?
        for page in pages {
            try Task.checkCancellation()
            try autoreleasepool {
                let input: PDFDocument
                let index: Int
                switch page.source {
                case .pdf(let data, let position):
                    if let previous, previous.id == page.sourceID {
                        input = previous.document
                    } else {
                        input = try open(data)
                        previous = (page.sourceID, input)
                    }
                    index = position
                case .image:
                    input = try open(page.uneditedPDF())
                    index = 0
                }
                guard input.allowsDocumentAssembly && input.allowsCopying else { throw MediaFailure.restricted }
                try append(input, to: output, edit: PageEdit(index: index))
            }
        }
        return try serialized(output)
    }

    static func edited(_ data: Data, pages: [PageEdit], password: String = "") throws -> Data {
        let input = try open(data, password: password)
        guard input.allowsDocumentAssembly && input.allowsCopying else { throw MediaFailure.restricted }
        guard !pages.isEmpty else { throw MediaFailure.invalidPage }
        let output = PDFDocument()
        for edit in pages {
            try Task.checkCancellation()
            try append(input, to: output, edit: edit)
        }
        return try serialized(output)
    }

    private static func append(_ source: PDFDocument, to target: PDFDocument, edit: PageEdit) throws {
        guard (0..<source.pageCount).contains(edit.index),
              let page = source.page(at: edit.index)?.copy() as? PDFPage else { throw MediaFailure.invalidPage }
        page.rotation = (page.rotation + 90 * (edit.turns % 4) + 360) % 360
        target.insert(page, at: target.pageCount)
    }

    private static func serialized(_ document: PDFDocument) throws -> Data {
        guard let output = document.dataRepresentation(),
              let result = PDFDocument(data: output), !result.isLocked, result.pageCount == document.pageCount else {
            throw MediaFailure.failedWrite
        }
        guard output.count <= interactiveLimit else { throw MediaFailure.tooLarge }
        return output
    }

    static func pageIndices(_ text: String, count: Int) throws -> [Int] {
        guard count > 0 else { throw MediaFailure.invalidPage }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return Array(0..<count) }
        var seen = Set<Int>()
        var pages = [Int]()
        for item in text.replacingOccurrences(of: "–", with: "-").split(separator: ",", omittingEmptySubsequences: false) {
            let range = item.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(range.count), let start = Int(range[0]), let end = Int(range[range.count - 1]),
                  start >= 1, start <= end, end <= count else { throw MediaFailure.invalidPage }
            for page in (start - 1)..<end where seen.insert(page).inserted { pages.append(page) }
        }
        return pages
    }

    static func makePDF(pageCount: Int, draw: (CGContext, Int) throws -> Void) throws -> Data {
        guard pageCount > 0 else { throw MediaFailure.invalidPage }
        let buffer = NSMutableData()
        guard let consumer = CGDataConsumer(data: buffer as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw MediaFailure.failedWrite }
        do {
            for page in 0..<pageCount {
                try Task.checkCancellation()
                try autoreleasepool { try draw(context, page) }
                guard buffer.length <= interactiveLimit else { throw MediaFailure.tooLarge }
            }
        } catch {
            context.closePDF()
            throw error
        }
        context.closePDF()
        guard buffer.length <= interactiveLimit else { throw MediaFailure.tooLarge }
        let data = buffer as Data
        guard let provider = CGDataProvider(data: data as CFData),
              CGPDFDocument(provider)?.numberOfPages == pageCount else { throw MediaFailure.failedWrite }
        return data
    }

    static func beginPage(_ context: CGContext, bounds: CGRect) {
        var mediaBox = bounds
        let pageInfo = [kCGPDFContextMediaBox as String: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)]
        context.beginPDFPage(pageInfo as CFDictionary)
    }

    static func imageSize(_ image: CGImage) -> CGSize {
        // Keep all source pixels and fit a letter-sized sheet without changing the aspect ratio.
        let scale = min(612 / CGFloat(image.width), 792 / CGFloat(image.height))
        return CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
    }

    static func image(_ source: CGImageSource, index: Int) throws -> CGImage {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
              width > 0, height > 0, width <= 64_000_000 / height else { throw MediaFailure.tooLarge }
        guard let input = CGImageSourceCreateImageAtIndex(source, index, nil),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { throw MediaFailure.unreadable }
        let orientation = properties[kCGImagePropertyOrientation as String] as? Int32 ?? 1
        guard orientation != 1 else { return input }
        let normalized = CIImage(cgImage: input).oriented(forExifOrientation: orientation)
        guard let result = CIContext().createCGImage(normalized, from: normalized.extent) else { throw MediaFailure.unreadable }
        return result
    }

    static func encode(_ image: CGImage, type: UTType, quality: CGFloat = 1) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)
        else { throw MediaFailure.failedWrite }
        let properties = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaFailure.failedWrite }
        return data as Data
    }

    static func jpeg(_ image: CGImage, compression: CGFloat) throws -> CGImage {
        let encoded = try encode(image, type: .jpeg, quality: compression)
        guard let provider = CGDataProvider(data: encoded as CFData),
              let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MediaFailure.failedWrite }
        return jpeg
    }
}
