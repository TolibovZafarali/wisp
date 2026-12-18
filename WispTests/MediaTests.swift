import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import Wisp

@Suite(.serialized)
struct MediaTests {
    private func sample(count: Int = 2) throws -> Data {
        try PDFTools.makePDF(pageCount: count) { context, index in
            let bounds = CGRect(x: 0, y: 0, width: 240, height: 360)
            PDFTools.beginPage(context, bounds: bounds)
            context.setFillColor(gray: 0.72, alpha: 1)
            context.fill(CGRect(x: 0, y: 270, width: 120, height: 90))
            context.setFillColor(gray: 0, alpha: 1)
            context.textPosition = CGPoint(x: 12, y: 310)
            let string = NSAttributedString(string: "Example \(index + 1)", attributes: [
                .font: CTFontCreateWithName("Helvetica" as CFString, 15, nil)
            ])
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
            context.endPDFPage()
        }
    }

    private func brightness(_ image: CGImage, x: CGFloat, y: CGFloat) throws -> Int {
        let sample = try #require(image.cropping(to: CGRect(x: CGFloat(image.width) * x, y: CGFloat(image.height) * y,
                                                            width: 1, height: 1)))
        var pixel: UInt8 = 0
        let result = try withUnsafeMutableBytes(of: &pixel) { buffer in
            let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                 bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
                                                 bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Int(buffer[0])
        }
        return result
    }

    @Test func preservesNativePagesAndOrder() throws {
        let input = try sample()
        let edited = try PDFTools.edited(input, pages: [PageEdit(index: 1, turns: 1), PageEdit(index: 0)])
        let pdf = try PDFTools.open(edited)
        #expect(pdf.pageCount == 2)
        #expect(pdf.page(at: 0)?.rotation == 90)
        #expect(pdf.page(at: 0)?.string?.contains("Example 2") == true)
        #expect(try PDFTools.open(input).page(at: 0)?.rotation == 0)
        let single = try PDFExport(selection: "2").prepare(edited)
        #expect(try PDFTools.open(single.data).pageCount == 1)
        #expect(try PDFTools.open(single.data).string?.contains("Example 1") == true)
        let joined = try PDFTools.merge([edited, single.data])
        #expect(try PDFTools.open(joined).pageCount == 3)
        #expect(try PDFExport().prepare(input).data == input)
    }

    @Test func invalidSelectionsAndDamagedInputFail() throws {
        #expect(try PDFTools.pageIndices("4, 1–3,2", count: 4) == [3, 0, 1, 2])
        for value in ["0", "1-", "1--3", "-3", "2-1", "1,5", "abc", "2,,4"] {
            #expect(throws: MediaFailure.self) { try PDFTools.pageIndices(value, count: 4) }
        }
        let data = try sample()
        #expect(throws: MediaFailure.self) { try PDFTools.edited(data, pages: []) }
        #expect(throws: MediaFailure.self) { try PDFTools.edited(data, pages: [PageEdit(index: 2)]) }
        #expect(throws: MediaFailure.self) { try PDFTools.asPDF(Data("fictional invalid format".utf8)) }
        #expect(throws: MediaFailure.self) { try PDFTools.merge([]) }
    }

    @Test func wrongPasswordDoesNotRevealContent() throws {
        let input = try PDFTools.open(sample())
        let locked = try #require(input.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: "test-only",
                                                                     PDFDocumentWriteOption.ownerPasswordOption: "owner-test-only"]))
        #expect(throws: MediaFailure.self) { try PDFTools.open(locked) }
        #expect(throws: MediaFailure.self) { try PDFTools.open(locked, password: "wrong") }
        #expect(try PDFTools.open(locked, password: "test-only").pageCount == 2)
    }

    @Test func redactionRemovesSourceTextMetadataAndAnnotations() throws {
        let input = try PDFTools.open(sample())
        input.documentAttributes = [PDFDocumentAttribute.authorAttribute: "Fictional author"]
        let annotation = PDFAnnotation(bounds: CGRect(x: 100, y: 300, width: 30, height: 20), forType: .text, withProperties: nil)
        annotation.contents = "Fictional annotation"
        input.page(at: 0)?.addAnnotation(annotation)
        let original = try #require(input.dataRepresentation())
        let region = CGRect(x: 0, y: 0, width: 0.7, height: 0.3)
        let output = try PDFExport(redactions: [0: [region]]).prepare(original)
        let redacted = try PDFTools.open(output.data)
        #expect(redacted.pageCount == 2)
        #expect(redacted.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
        #expect(redacted.page(at: 0)?.annotations.isEmpty == true)
        #expect(redacted.documentAttributes?[PDFDocumentAttribute.authorAttribute] == nil)
        for marker in ["Fictional annotation", "Fictional author", "Example 1"] {
            #expect(output.data.range(of: Data(marker.utf8)) == nil)
        }
        let protected = try RenderedPage(redacted, at: 0).bitmap(dpi: 72)
        let unaffected = try RenderedPage(redacted, at: 1).bitmap(dpi: 72)
        #expect(try brightness(protected, x: 0.2, y: 0.1) == 0)
        #expect(try brightness(protected, x: 0.2, y: 0.9) == 255)
        #expect(try (50...230).contains(brightness(unaffected, x: 0.2, y: 0.1)))
        #expect(try PDFTools.open(original).string?.contains("Example 1") == true)
    }

    @Test func redactionRemovesAllSourceMarksAtEveryOrientationAndRenderScale() throws {
        // The sample's only ink is the top-left rectangle and its text. Check the
        // entire remaining area, so centered or rescaled copies cannot escape the mark.
        let original = try sample(count: 1)
        var mask = CGRect(x: 0, y: 0, width: 0.55, height: 0.30)
        for turns in 0...3 {
            let rotated = try PDFTools.edited(original, pages: [PageEdit(index: 0, turns: turns)])
            let page = try RenderedPage(PDFTools.open(rotated), at: 0)
            for side: CGFloat in [180, 360, 768, 2650] {
                let preview = try page.bitmap(maxSide: side)
                #expect(try brightness(preview, x: mask.midX, y: mask.midY) < 230)
            }
            for quality in [PDFQuality.original, .small, .custom] {
                let copy = try PDFExport(quality: quality, maximumBytes: 300_000, redactions: [0: [mask]]).prepare(rotated)
                let bitmap = try RenderedPage(PDFTools.open(copy.data), at: 0).bitmap(dpi: 72)
                #expect(try brightness(bitmap, x: mask.midX, y: mask.midY) < 5)
                let width = bitmap.width
                let height = bitmap.height
                let outside = mask.insetBy(dx: -0.02, dy: -0.02)
                var pixels = [UInt8](repeating: 0, count: width * height)
                try pixels.withUnsafeMutableBytes { bytes in
                    let context = try #require(CGContext(data: bytes.baseAddress, width: width, height: height,
                                                         bitsPerComponent: 8, bytesPerRow: width,
                                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
                    context.draw(bitmap, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                let uncovered = pixels.indices.contains { index in
                    guard pixels[index] < 240 else { return false }
                    let point = CGPoint(x: CGFloat(index % width) / CGFloat(width), y: CGFloat(index / width) / CGFloat(height))
                    return !outside.contains(point)
                }
                #expect(!uncovered)
            }
            mask = CGRect(x: 1 - mask.maxY, y: mask.minX, width: mask.height, height: mask.width)
        }
    }

    @Test func rotatedRedactionUsesDisplayCoordinatesAndFailsClosed() throws {
        let original = try PDFTools.edited(sample(), pages: [PageEdit(index: 0, turns: 1)])
        let mask = CGRect(x: 0.7, y: 0, width: 0.3, height: 0.55)
        let result = try PDFExport(quality: .custom, maximumBytes: 300_000, redactions: [0: [mask]]).prepare(original)
        let bitmap = try RenderedPage(PDFTools.open(result.data), at: 0).bitmap(dpi: 72)
        #expect(bitmap.width == 360)
        #expect(bitmap.height == 240)
        #expect(try brightness(bitmap, x: 0.9, y: 0.25) < 5)
        #expect(try brightness(bitmap, x: 0.1, y: 0.25) > 250)
        #expect(throws: MediaFailure.self) { try PDFExport(redactions: [1: [mask]]).prepare(original) }
        #expect(throws: MediaFailure.self) { try PDFExport(redactions: [0: [.zero]]).prepare(original) }
        #expect(throws: MediaFailure.self) {
            try PDFExport(redactions: [0: [CGRect(x: -0.2, y: 0.1, width: 1, height: 0.2)]]).prepare(original)
        }
    }

    @Test func zipContainsOnlyConvertedCopies() throws {
        let input = try sample()
        for format in [PDFExport.Format.jpeg, .png, .split] {
            let mask = CGRect(x: 0, y: 0, width: 0.5, height: 0.4)
            let result = try PDFExport(format: format, redactions: [0: [mask]]).prepare(input)
            #expect(result.data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
            #expect(result.ext == "zip")
            #expect(result.files.count == 2)
            #expect(result.data.range(of: input) == nil)
            if format == .split {
                let single = try PDFTools.open(result.files[0].data)
                #expect(single.pageCount == 1)
                #expect(single.string?.isEmpty != false)
            } else {
                let image = try #require(CGImageSourceCreateWithData(result.files[0].data as CFData, nil))
                #expect(try brightness(PDFTools.image(image, index: 0), x: 0.25, y: 0.08) < 5)
            }
        }
    }

    @Test func compressionRefusesUnrealisticTargets() throws {
        let input = try sample(count: 1)
        for quality in [PDFQuality.high, .balanced, .small] {
            let output = try PDFExport(quality: quality).prepare(input)
            #expect(try PDFTools.open(output.data).pageCount == 1)
        }
        let limit = try FileSizeLimit(value: "300", unit: .kilobytes).bytes()
        #expect(limit == 300_000)
        #expect(try FileSizeLimit(value: "5", unit: .megabytes).bytes() == 5_000_000)
        #expect(throws: MediaFailure.self) { try FileSizeLimit(value: "nan").bytes() }
        #expect(try PDFExport(quality: .custom, maximumBytes: limit).prepare(input).data.count <= limit)
        #expect(throws: MediaFailure.self) { try PDFExport(quality: .custom, maximumBytes: 4).prepare(input) }
    }

    @Test func imageScansKeepBothOriginalSidesAndSupportToneAndCrop() throws {
        let page = try RenderedPage(PDFTools.open(sample()), at: 0)
        let input = try page.bitmap(dpi: 144)
        let encoded = try PDFTools.encode(input, type: .png)
        #expect(try PDFTools.open(PDFTools.asPDF(encoded)).pageCount == 1)
        var front = try #require(ScanPage.load(encoded, color: .grayscale).first)
        let back = try #require(ScanPage.load(encoded, color: .monochrome).first)
        try front.edits.trim(to: CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
        front.edits.rotate()
        front.edits.brightness = 0.1
        front.edits.contrast = 1.1
        front.edits.shadows = 0.2
        let adjusted = try front.edits.render(input)
        #expect(adjusted.width == input.height)
        #expect(adjusted.height == input.width / 2)
        let job = ScanJob(pages: [front, back], mode: .card)
        let result = try job.prepare()
        #expect(try PDFTools.open(result.original).pageCount == 2)
        #expect(try PDFTools.open(result.edited).pageCount == 1)
        #expect(try front.original().width == input.width)
        let separate = try ScanJob(pages: [front, back], mode: .card, bothSidesTogether: false).prepare()
        #expect(try PDFTools.open(separate.edited).pageCount == 2)
        let receipt = try ScanJob(pages: [front], mode: .receipt).prepare()
        #expect(try PDFTools.open(receipt.edited).pageCount == 1)
    }

    @Test func documentFindPrefersEmbeddedTextAndFallsBackToRecognizedPages() throws {
        let results = try PDFTextMatch.find("example 1", data: sample(), password: "", recognized: ["Example 1", "Example 1"])
        #expect(results.map(\.page) == [0, 1])
        #expect(results.first?.range != nil)
        #expect(results.last?.range == nil)
    }

    @Test func warningsNoticeFeaturelessSoftAndClippedImages() throws {
        let context = try #require(CGContext(data: nil, width: 320, height: 320, bitsPerComponent: 8, bytesPerRow: 320,
                                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0.45, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
        let flat = ScanWarning.inspect(try #require(context.makeImage()))
        #expect(flat.contains(.resolution))
        #expect(flat.contains(.contrast))
        #expect(!flat.contains(.glare))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 128, y: 128, width: 32, height: 32))
        #expect(ScanWarning.inspect(try #require(context.makeImage())).contains(.glare))
        for x in 0..<320 {
            context.setFillColor(gray: CGFloat(x) / 320, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: 320))
        }
        #expect(ScanWarning.inspect(try #require(context.makeImage())).contains(.blur))
    }

    @Test func multipageScanPreviewStaysWithinBoundsAndPreservesPageText() throws {
        let input = try sample()
        let pages = try ScanPage.load(input, color: .original)
        #expect(pages.count == 2)
        let preview = try pages[0].preview(maxSide: 150)
        #expect(max(preview.width, preview.height) <= 150)
        let output = try ScanJob(pages: pages.reversed(), mode: .multipage).prepare()
        #expect(output.edited == output.original)
        #expect(try PDFTools.open(output.original).page(at: 0)?.string?.contains("Example 2") == true)
        #expect(throws: MediaFailure.self) { try ScanJob(pages: pages + pages, mode: .card).prepare() }
        #expect(throws: MediaFailure.self) { try ScanJob(pages: [], mode: .document).prepare() }
    }

    @Test func protectedPDFRequiresCredentialsForExportAndStripsSourcePasswordFromCopy() throws {
        let source = try PDFTools.open(sample())
        let locked = try #require(source.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: "fixture",
            PDFDocumentWriteOption.ownerPasswordOption: "fixture-owner"
        ]))
        #expect(throws: MediaFailure.self) { try PDFExport().prepare(locked) }
        let edited = try PDFExport(selection: "1").prepare(locked, password: "fixture-owner")
        let copy = try PDFTools.open(edited.data)
        #expect(!copy.isEncrypted)
        #expect(copy.pageCount == 1)
        #expect(throws: MediaFailure.self) { try PDFTools.open(locked) }
    }

    @Test func cancelledOperationProducesNoPartialResult() async throws {
        let input = try sample(count: 64)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PDFTools.merge([input, input])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
