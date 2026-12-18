import Testing
@testable import Wisp

struct DocumentTests {
    @Test(arguments: ["", "   \n\t"])
    func emptyQueryKeepsAllDocuments(_ query: String) {
        #expect(Document.matching(query, in: Document.samples) == Document.samples)
    }

    @Test
    func titleSearchIgnoresCaseAndSurroundingWhitespace() {
        let matches = Document.matching("  y STu\n", in: Document.samples)
        #expect(matches.map(\.kind) == [.payStub])
    }

    @Test
    func folderSearchPreservesRecentOrder() {
        let matches = Document.matching("home", in: Document.samples)
        #expect(matches.map(\.kind) == [.lease, .utilityBill])
    }

    @Test
    func searchMatchesVisibleDates() {
        let matches = Document.matching("dec", in: Document.samples)
        #expect(matches.map(\.kind) == [.payStub, .taxReturn])
    }

    @Test
    func unknownQueryHasNoMatches() {
        #expect(Document.matching("passport", in: Document.samples).isEmpty)
    }
}
