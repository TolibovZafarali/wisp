import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
typealias BaseController = UIViewController
#else
import AppKit
typealias BaseController = NSViewController
#endif

// Keep the original provider order for this request. A retry must leave already
// sealed copies alone, even if the main app has since consumed them.
@MainActor final class ShareBatch {
    private var pending: [NSItemProvider]
    private var queued = 0
    private var saving = false

    init(_ providers: [NSItemProvider]) { pending = providers }

    func save(to directory: URL) async throws -> (queued: Int, remaining: Int) {
        guard !saving, (1...25).contains(pending.count + queued) else { throw CocoaError(.fileReadUnknown) }
        saving = true
        defer { saving = false }
        var failed = [NSItemProvider]()
        for provider in pending {
            do {
                try await Self.enqueue(provider, at: directory)
                queued += 1
            } catch { failed.append(provider) }
        }
        pending = failed
        return (queued, pending.count)
    }

    static func representation(for provider: NSItemProvider) throws -> (type: String, filename: String) {
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = UTType(identifier),
                  let ext = type.preferredFilenameExtension?.lowercased(),
                  ShareInbox.supported.contains(ext),
                  let canonical = UTType(filenameExtension: ext), type.conforms(to: canonical) else { continue }
            let leaf = ((provider.suggestedName ?? "Shared document") as NSString).lastPathComponent as NSString
            let suffix = leaf.pathExtension.lowercased()
            let base = ShareInbox.supported.contains(suffix) ? leaf.deletingPathExtension : leaf as String
            let stem = base.isEmpty || base.utf8.count > 1000 || base == "." || base == ".." ? "Shared document" : base
            let actual = ShareInbox.supported.contains(suffix) && UTType(filenameExtension: suffix) == canonical ? suffix : ext
            return (identifier, stem + "." + actual)
        }
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    private static func enqueue(_ provider: NSItemProvider, at directory: URL) async throws {
        let (type, filename) = try representation(for: provider)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { source, _ in
                do {
                    guard let source else { throw CocoaError(.fileReadUnknown) }
                    let data = try ShareInbox.readFile(source)
                    try ShareInbox.enqueue(.init(name: filename, data: data), at: directory)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

final class ShareController: BaseController {
    private var batch: ShareBatch?

    override func viewDidLoad() {
        super.viewDidLoad()
        let screen = InboxView { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        } save: { [weak self] in
            guard let self, let url = ShareInbox.directory,
                  let items = self.extensionContext?.inputItems as? [NSExtensionItem] else { throw CocoaError(.fileNoSuchFile) }
            let batch = self.batch ?? ShareBatch(items.flatMap { $0.attachments ?? [] })
            self.batch = batch
            return try await batch.save(to: url)
        }
        #if os(iOS)
        let host = UIHostingController(rootView: screen)
        #else
        let host = NSHostingController(rootView: screen)
        #endif
        addChild(host)
        host.view.frame = view.bounds
        #if os(iOS)
        host.view.autoresizingMask = [.flexibleHeight, .flexibleWidth]
        #else
        host.view.autoresizingMask = [.width, .height]
        #endif
        view.addSubview(host.view)
        #if os(iOS)
        host.didMove(toParent: self)
        #endif
    }

    override func loadView() {
        #if os(iOS)
        view = UIView()
        #else
        view = NSView(frame: CGRect(x: 0, y: 0, width: 420, height: 260))
        #endif
    }
}

private struct InboxView: View {
    let finish: () -> Void
    let save: () async throws -> (queued: Int, remaining: Int)
    @State private var busy = false
    @State private var queued = 0
    @State private var issue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Wisp").font(.largeTitle.bold())
            Text(issue ?? "Save an encrypted copy. Unlock Wisp to finish importing.")
            HStack {
                Button(queued == 0 ? "Cancel" : "Done", action: finish)
                Spacer()
                Button(busy ? "Saving…" : (issue == nil ? "Save to Wisp" : "Retry failed files")) {
                    guard !busy else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let result = try await save()
                            queued = result.queued
                            if result.remaining == 0 { finish(); return }
                            issue = "Queued \(queued). Failed \(result.remaining). Unlock Wisp first. Use Import in Wisp for supported files above 24 MB."
                        } catch {
                            issue = "Open and unlock Wisp first. Share up to 25 supported files at a time."
                        }
                    }
                }
                .fontWeight(.bold)
            }
            .disabled(busy)
        }
        .buttonStyle(.plain).padding(24).foregroundStyle(.black)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white).preferredColorScheme(.light)
    }
}
