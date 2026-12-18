#if os(macOS) && DEBUG
import Darwin
import Foundation

// From the repository root in zsh, run each case in a fresh process to isolate peak RSS.
// work=$(mktemp -d)
// swiftc -swift-version 6 -parse-as-library -D DEBUG -O -whole-module-optimization \
//   Wisp/{Intelligence,Security,Shared}/*.swift Wisp/Library/{FileIO,Library,Reminders,Ingestion,WispZIP}.swift \
//   Wisp/Platform/PrivacyShield.swift Wisp/Media/{PDFTools,PageRendering,ScanProcessing}.swift \
//   Transfer/ShareInbox.swift Tools/LibraryBenchmark.swift -o "$work/measure"
// for mode in 100 1000 10000 batch parallel; do "$work/measure" "$mode" || break; done
//
// Test authentication is memory-only. Every run uses a new temporary directory, no supplied paths.
// Each size stages unique encrypted objects and commits one prepared catalog. The import cases
// exercise the normal importer, processing queue and automatic filing with default preferences.
@main @MainActor
enum LibraryBenchmark {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { throw LibraryError.invalid }
            let mode = CommandLine.arguments[1]
            let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: root) }
            let library = Library(testDirectory: root)
            guard library.fixture, !library.cloudAvailable else { throw LibraryError.invalid }
            await library.access(.create(DocumentVault.newRecoveryKey(), .init()))
            guard library.phase == .open else { throw LibraryError.locked }
            print("Mode", mode)
            let count: Int
            switch mode {
            case "batch", "parallel":
                count = mode == "batch" ? 100 : 24
                try await importFiles(into: library, root: root, count: count, parallel: mode == "parallel")
            case "100", "1000", "10000":
                guard let size = Int(mode) else { throw LibraryError.invalid }
                count = size
                try await populate(library, count: count)
            default: throw LibraryError.invalid
            }
            try await verify(library, count: count)
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw LibraryError.invalid }
            print("Peak RSS in bytes", usage.ru_maxrss)
            library.lock()
        } catch {
            print("Measurement failed", error)
            exit(1)
        }
    }

    private static let body = String(repeating: "Cedar Port sample ledger. Fictional payment and credit. ", count: 18)

    private static func pages(_ i: Int) -> [String] {
        ["Bank Statement\nBank: Cedar Port\nStatement date: 2026-05-31\nExample \(i)\n" + body,
         "Continuation \(i)\n" + body]
    }

    private static func data(_ i: Int) -> Data { Data(pages(i).joined(separator: "\u{c}").utf8) }

    private static func populate(_ library: Library, count: Int) async throws {
        let start = ContinuousClock.now
        var documents = [Document]()
        let meta = Organizer.classify(pages(0)[0]).metadata
        let folder = library.state.folders.first { $0.name == "Banking" }
        for i in 0..<count {
            let version = try await FileIO.version(data: data(i), name: "\(i).txt", vault: library.vault)
            documents.append(Document(title: "Example \(i)", folder: "Banking", folderID: folder?.id,
                                      metadata: meta, versions: [version], pages: pages(i), pending: false))
        }
        let staged = ContinuousClock.now
        try await library.update { $0.documents = documents }
        print("Prepare and seal", start.duration(to: staged), "commit", staged.duration(to: .now))
    }

    private static func importFiles(into library: Library, root: URL, count: Int, parallel: Bool) async throws {
        let files = try (0..<count).map { index in
            let url = root.appendingPathComponent("\(index).txt")
            try data(index).write(to: url, options: .withoutOverwriting)
            return url
        }
        let start = ContinuousClock.now
        if parallel {
            await withTaskGroup(of: Void.self) { group in
                for file in files { group.addTask { await library.importFiles([file]) } }
            }
        } else {
            await library.importFiles(files)
        }
        let imported = ContinuousClock.now
        await library.worker?.value
        let finished = ContinuousClock.now
        guard library.notice == nil, library.state.documents.allSatisfy({
            !$0.pending && $0.problem == nil && $0.metadata.type == "Bank Statement" && $0.folderID != nil
        }) else { throw LibraryError.invalid }
        for (i, url) in files.enumerated() {
            guard try Data(contentsOf: url) == data(i) else { throw LibraryError.invalid }
        }
        print("Import calls", start.duration(to: imported), "including processing", start.duration(to: finished))
    }

    private static func verify(_ library: Library, count: Int) async throws {
        guard library.state.documents.count == count, let id = library.state.documents.last?.id else {
            throw LibraryError.missing
        }
        let start = ContinuousClock.now
        try await library.update { $0.change([id]) { $0.favoriteOrder = 1 } }
        let edited = ContinuousClock.now
        library.lock()
        await library.access(.unlock)
        let reopened = ContinuousClock.now
        guard library.phase == .open, library.state.document(id)?.favorite == true,
              library.state.documents.count == count else { throw LibraryError.invalid }
        try await library.vault.verifyIntegrity()
        let verified = ContinuousClock.now
        var remaining = Set(0..<count)
        for doc in library.state.documents {
            guard let file = doc.current, let i = Int((file.filename as NSString).deletingPathExtension),
                  remaining.remove(i) != nil, doc.pages == pages(i),
                  file.hash == FileIO.digest(data(i)), try await library.vault.read(file.id) == data(i)
            else { throw LibraryError.invalid }
        }
        guard remaining.isEmpty else { throw LibraryError.missing }
        print("One edit", start.duration(to: edited), "lock and reopen", edited.duration(to: reopened),
              "verify integrity", reopened.duration(to: verified), "compare all", verified.duration(to: .now))
        print("Catalog bytes", try VaultFiles.length(library.vault.files.catalog))
    }
}
#endif
