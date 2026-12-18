import CoreGraphics
import CoreTransferable
import Foundation
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Wisp

@Suite(.serialized)
struct MediaAuditTests {
    @Test func invalidMasksCannotReturnSourceBytes() throws {
        let source = try FileIO.textPDF("Fictional account details")
        let invalid: [[CGRect]] = [
            [],
            [CGRect(x: 1.0000001, y: 0, width: 0.0000001, height: 1)],
            [CGRect(x: 0.5, y: 0.25, width: -0.2, height: 0.3)],
            [CGRect(x: CGFloat.nan, y: 0, width: 0.5, height: 1)]
        ]
        for masks in invalid {
            #expect(throws: MediaFailure.self) { try PDFExport(redactions: [0: masks]).prepare(source) }
        }
        let edge = try RenderedPage.normalized(CGRect(x: 0.8, y: 0.2, width: 0.20000001, height: 0.8))
        #expect(edge.maxX == 1)
        #expect(try PDFExport().prepare(source).data == source)
    }

    @Test @MainActor func documentActionsAllowOnlyLocalReaderOperations() throws {
        let link = try #require(URL(string: "https://example.invalid/fictional"))
        #expect(!LocalPDFView.isLocal(PDFActionURL(url: link)))
        #expect(!LocalPDFView.isLocal(PDFActionNamed(name: .print)))
        #expect(LocalPDFView.isLocal(PDFActionNamed(name: .nextPage)))
        let view = LocalPDFView()
        view.restrictActions()
        #expect(view.delegate !== view)
        view.document = try PDFTools.open(FileIO.textPDF("Fictional page"))
        view.autoScales = true
        view.scaleFactor = 1.25
        #expect(view.document?.pageCount == 1)
        var blocked = 0
        view.blockedAction = { blocked += 1 }
        view.delegate?.pdfViewWillClick?(onLink: view, with: link)
        #expect(blocked == 1)
    }

    @Test func pageImportsRejectLinksAndEnforceAggregateLimit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Example.pdf")
        let link = root.appendingPathComponent("Reference.pdf")
        let bytes = try FileIO.textPDF("Fictional page import")
        try bytes.write(to: source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: MediaFailure.self) { try MediaWork.read([link]) }
        #expect(throws: MediaFailure.self) { try MediaWork.read([source, source], maximumBytes: bytes.count * 2 - 1) }
        #expect(try MediaWork.read([source], maximumBytes: bytes.count) == [bytes])
    }

    @Test func mixedScanPreservesReorderedPagesAndCountsEachSourceOnce() throws {
        let first = try FileIO.textPDF("Fictional first page")
        let second = try FileIO.textPDF("Fictional second page")
        let combined = try PDFTools.merge([first, second])
        let images = try RenderedPage(PDFTools.open(first), at: 0).bitmap(maxSide: 320)
        let png = try PDFTools.encode(images, type: .png)
        let imported = try ScanPage.load(combined, color: .original)
        let photo = try #require(ScanPage.load(png, color: .original).first)
        try #require(imported.count == 2)
        let pages = [imported[1], photo, imported[0]]
        #expect(try ScanPage.availableBytes(after: pages) == PDFTools.interactiveLimit - combined.count - png.count)
        #expect(try !pages[0].inspect().contains(.resolution))
        #expect(try photo.inspect().contains(.resolution))
        let scan = try ScanJob(pages: pages, mode: .multipage).prepare()
        let result = try PDFTools.open(scan.original)
        #expect(result.pageCount == 3)
        #expect(result.page(at: 0)?.string?.contains("Fictional second") == true)
        #expect(result.page(at: 2)?.string?.contains("Fictional first") == true)
        #expect(scan.edited == scan.original)
    }

    @Test func thumbnailHonorsLockedPDF() async throws {
        let document = try PDFTools.open(FileIO.textPDF("Fictional sample"))
        let page = try RenderedPage(document, at: 0).bitmap(maxSide: 100)
        let photo = try PDFTools.encode(page, type: .png)
        #expect(await FileIO.thumbnail(photo, ext: "png", password: nil) != nil)
        #expect(await FileIO.thumbnail(photo, ext: "txt", password: nil) == nil)
        let locked = try #require(document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "fixture-owner",
            PDFDocumentWriteOption.userPasswordOption: "fixture-reader"
        ]))
        #expect(await FileIO.thumbnail(locked, ext: "pdf", password: nil) == nil)
        #expect(await FileIO.thumbnail(locked, ext: "pdf", password: "incorrect") == nil)
        #expect(await FileIO.thumbnail(locked, ext: "pdf", password: "fixture-owner") != nil)
    }

    #if os(macOS)
    @Test func macShareProvidesOnlyRequestedTypeAndBytes() async throws {
        let bytes = Data("Fictional sharing fixture".utf8)
        for ext in ShareInbox.supported + ["zip"] {
            let item = TransferItem(bytes: bytes, title: "Fixture", ext: ext, share: true)
            let provider = NSItemProvider()
            provider.register(item)
            #expect(provider.registeredTypeIdentifiers == [item.type.identifier])
            #expect(provider.suggestedName == item.filename)
            let loaded: Data? = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: item.type.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            #expect(loaded == bytes)
        }
    }
    #endif

    #if DEBUG
    @Test @MainActor func staleSelectionDoesNotSilentlyExportOrMergeASubset() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = Library(testDirectory: root)
        defer {
            library.lock()
            try? FileManager.default.removeItem(at: root)
        }
        await library.access(.create(DocumentVault.newRecoveryKey(), .init()))
        try await library.importData(FileIO.textPDF("Example A"), name: "A.pdf")
        try await library.importData(FileIO.textPDF("Example B"), name: "B.pdf")
        await library.worker?.value
        var ids = Set(library.state.active.map(\.id))
        try #require(ids.count == 2)
        ids.insert(UUID())
        let stale = ids
        await #expect(throws: LibraryError.missing) { try await library.exportSelection(stale) }
        await #expect(throws: LibraryError.missing) { try await library.merge(stale) }
        #expect(library.state.active.count == 2)
        try await library.vault.verifyIntegrity()
    }
    #endif
}
