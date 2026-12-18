import CoreText
import CryptoKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum FileIO {
    static func digest(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    static func hex(_ hash: SHA256.Digest) -> String {
        hash.map { String(format: "%02x", $0) }.joined()
    }

    @concurrent static func version(data: Data, name: String, vault: DocumentVault) async throws -> FileVersion {
        guard !data.isEmpty else { throw LibraryError.empty }
        guard ShareInbox.supported.contains((name as NSString).pathExtension.lowercased()) else { throw LibraryError.unsupported }
        let hash = digest(data)
        let blob = try await vault.store(data)
        return FileVersion(id: blob, filename: name, hash: hash, byteCount: data.count)
    }

    @concurrent static func version(file: URL, vault: DocumentVault) async throws -> FileVersion {
        guard file.isFileURL, ShareInbox.supported.contains(file.pathExtension.lowercased()) else { throw LibraryError.unsupported }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        let info = try file.resourceValues(forKeys: keys)
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0 else { throw LibraryError.empty }
        guard size <= Int.max - 8_388_608 else { throw LibraryError.size }
        if size > 1_048_576, let available = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           available < Int64(size) + 8_388_608 { throw LibraryError.storage }
        let stored = try await vault.ingest(file: file)
        var updated = file
        updated.removeAllCachedResourceValues()
        let final = try updated.resourceValues(forKeys: keys)
        guard stored.byteCount == size, final.fileSize == size, info.contentModificationDate == final.contentModificationDate else {
            throw VaultError.changed
        }
        return FileVersion(id: stored.id, filename: file.lastPathComponent, hash: hex(stored.hash), byteCount: size)
    }

    @concurrent static func thumbnail(_ data: Data, ext: String, password: String?) async -> Data? {
        let image: CGImage?
        if ext == "pdf" {
            guard let pdf = try? PDFTools.open(data, password: password ?? ""), pdf.allowsCopying else { return nil }
            image = try? RenderedPage(pdf, at: 0).bitmap(maxSide: 176)
        } else if UTType(filenameExtension: ext)?.conforms(to: .image) == true,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let identifier = CGImageSourceGetType(source) as String?,
                  UTType(identifier)?.conforms(to: .image) == true, CGImageSourceGetCount(source) > 0 {
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceThumbnailMaxPixelSize: 176, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true
            ] as CFDictionary)
        } else { return nil }
        let result = NSMutableData()
        guard let image, let destination = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.76] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }

    static func textPDF(_ text: String) throws -> Data {
        guard !text.isEmpty else { throw LibraryError.empty }
        let font = CTFontCreateWithName("Helvetica" as CFString, 13, nil)
        let input = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let setter = CTFramesetterCreateWithAttributedString(input)
        let rect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let path = CGPath(rect: rect.insetBy(dx: 48, dy: 52), transform: nil)
        let bytes = NSMutableData()
        guard let target = CGDataConsumer(data: bytes), let context = CGContext(consumer: target, mediaBox: nil, nil) else { throw LibraryError.invalid }
        do {
            defer { context.closePDF() }
            var start = 0
            while start < input.length {
                try Task.checkCancellation()
                let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), path, nil)
                let length = CTFrameGetVisibleStringRange(frame).length
                guard length > 0 else { throw LibraryError.invalid }
                PDFTools.beginPage(context, bounds: rect)
                CTFrameDraw(frame, context)
                context.endPDFPage()
                guard bytes.length <= PDFTools.interactiveLimit else { throw MediaFailure.tooLarge }
                start += length
            }
        }
        guard bytes.length <= PDFTools.interactiveLimit else { throw MediaFailure.tooLarge }
        return bytes as Data
    }
}

enum TemporaryOutput {
    // Older builds staged decrypted Mac shares here. Continue purging any stale copies.
    static var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Wisp-Transfers", isDirectory: true) }
    static func clean() { try? FileManager.default.removeItem(at: directory) }
}

#if DEBUG
@concurrent func makeFixtures() async throws -> [(Document, Data)] {
    try Document.samples.enumerated().map { index, sample in
        var doc = sample
        doc.created = Date().addingTimeInterval(-Double(index) * 86400)
        let text = sample.title + "\n\nFictional record for interface testing.\n\n" + sample.folder
        doc.pages = [text]
        doc.metadata.type = sample.title
        doc.confirmed = true
        if index == 0 { doc.favoriteOrder = 1 }
        return (doc, try FileIO.textPDF(text))
    }
}
#endif
