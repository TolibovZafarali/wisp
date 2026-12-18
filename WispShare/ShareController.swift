import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
typealias BaseController = UIViewController
#else
import AppKit
typealias BaseController = NSViewController
#endif

final class ShareController: BaseController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let screen = InboxView { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        } save: { [weak self] in
            guard let items = self?.extensionContext?.inputItems as? [NSExtensionItem],
                  let url = ShareInbox.directory else { throw CocoaError(.fileNoSuchFile) }
            let providers = items.flatMap { $0.attachments ?? [] }
            guard !providers.isEmpty else { throw CocoaError(.fileReadUnknown) }
            for provider in providers {
                let type = provider.registeredTypeIdentifiers.first { value in
                    guard let type = UTType(value) else { return false }
                    return ShareInbox.types.contains(where: { type.conforms(to: $0) })
                }
                guard let type, let ext = UTType(type)?.preferredFilenameExtension else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let name = ((provider.suggestedName ?? "Shared document") as NSString).lastPathComponent
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    _ = provider.loadFileRepresentation(forTypeIdentifier: type) { source, _ in
                        do {
                            guard let source else { throw CocoaError(.fileReadUnknown) }
                            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
                            guard size > 0, size <= 24 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                            let data = try Data(contentsOf: source, options: .mappedIfSafe)
                            let filename = ShareInbox.supported.contains((name as NSString).pathExtension.lowercased()) ? name : name + "." + ext
                            guard ShareInbox.supported.contains((filename as NSString).pathExtension.lowercased()) else {
                                throw CocoaError(.fileReadUnsupportedScheme)
                            }
                            try ShareInbox.enqueue(.init(name: filename, data: data), at: url)
                            continuation.resume()
                        } catch { continuation.resume(throwing: error) }
                    }
                }
            }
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
    let save: () async throws -> Void
    @State private var busy = false
    @State private var issue: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Wisp").font(.largeTitle.bold())
            Text(issue ?? "Save an encrypted copy. Unlock Wisp to finish importing.")
            HStack {
                Button("Cancel", action: finish)
                Spacer()
                Button(busy ? "Saving…" : "Save to Wisp") {
                    busy = true
                    Task {
                        do { try await save(); finish() }
                        catch {
                            issue = "Some files could not be queued. Open and unlock Wisp first. For files above 24 MB use Import in Wisp."
                            busy = false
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
