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
    private var pending: [(index: Int, provider: NSItemProvider)]
    private var queued = 0
    private var saving = false
    let filenames: [String]
    var remaining: [Int] { pending.map(\.index) }

    init(_ providers: [NSItemProvider]) {
        let items = providers.count <= 25 ? providers : []
        pending = items.enumerated().map { ($0.offset, $0.element) }
        filenames = items.map { provider in
            guard let name = try? Self.representation(for: provider).filename else { return "Unsupported file" }
            return name.replacingOccurrences(of: #"[\p{C}]"#, with: " ", options: .regularExpression)
        }
    }

    func instructions(forAll text: String, overrides: [Int: String]) -> [String] {
        let defaults = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return filenames.indices.map { index in
            let local = overrides[index]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return local.isEmpty ? defaults : local
        }
    }

    func save(to directory: URL, instructions: [String] = []) async throws -> (queued: Int, remaining: Int) {
        guard !saving, (1...25).contains(pending.count + queued),
              instructions.isEmpty || instructions.count == filenames.count,
              instructions.allSatisfy(InstructionLimits.accepts) else { throw CocoaError(.fileReadUnknown) }
        saving = true
        defer { saving = false }
        var failed = [(index: Int, provider: NSItemProvider)]()
        for item in pending {
            do {
                let text = instructions.isEmpty ? "" : instructions[item.index]
                try await Self.enqueue(item.provider, at: directory, instructions: text.isEmpty ? nil : text)
                queued += 1
            } catch { failed.append(item) }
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

    private static func enqueue(_ provider: NSItemProvider, at directory: URL, instructions: String?) async throws {
        let (type, filename) = try representation(for: provider)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { source, _ in
                do {
                    guard let source else { throw CocoaError(.fileReadUnknown) }
                    let data = try ShareInbox.readFile(source)
                    try ShareInbox.enqueue(.init(name: filename, data: data, instructions: instructions), at: directory)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

final class ShareController: BaseController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let batch = ShareBatch(items.flatMap { $0.attachments ?? [] })
        preferredContentSize = CGSize(width: 440, height: batch.filenames.count > 1 ? 470 : 335)
        let screen = InboxView(batch: batch) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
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
        view = NSView(frame: CGRect(x: 0, y: 0, width: 440, height: 335))
        #endif
    }
}

private struct InboxView: View {
    let batch: ShareBatch
    let finish: () -> Void
    @State private var busy = false
    @State private var queued = 0
    @State private var issue: String?
    @State private var instructions = ""
    @State private var overrides: [Int: String] = [:]
    @State private var expanded = Set<Int>()

    private var canSave: Bool {
        !batch.filenames.isEmpty && InstructionField.isValid(instructions)
            && overrides.values.allSatisfy(InstructionLimits.accepts)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WispWordmark(size: 26)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if batch.filenames.isEmpty {
                        Text("Share up to 25 supported files at a time.")
                    } else {
                        Text(issue ?? "Save an encrypted copy. Unlock Wisp to finish importing.")
                            .foregroundStyle(issue == nil ? Color.black : .red)
                            .fixedSize(horizontal: false, vertical: true)
                        if batch.filenames.count > 1 {
                            Text("All files").font(.headline)
                        }
                        InstructionField(text: $instructions, identifier: "share.instructions")
                        Text("Wisp processes instructions on device and keeps them encrypted while waiting.")
                            .font(.footnote).foregroundStyle(WispStyle.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if batch.filenames.count > 1 { individualFields }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.scrollDismissesKeyboard(.interactively)
            HStack {
                Button(queued == 0 ? "Cancel" : "Done", action: finish)
                    .buttonStyle(WispButtonStyle())
                Button(action: save) {
                    Text(busy ? "Saving…" : (issue == nil ? "Save to Wisp" : "Retry failed files"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(WispButtonStyle(primary: true))
                .disabled(!canSave)
            }
        }
        .disabled(busy)
        .buttonStyle(.plain).padding(22).foregroundStyle(.black).tint(.black)
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white).preferredColorScheme(.light)
    }

    @ViewBuilder private var individualFields: some View {
        Text("Individual instructions replace the ones above for that file.")
            .font(.footnote).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(batch.remaining, id: \.self) { index in
                Button {
                    if !expanded.insert(index).inserted { expanded.remove(index) }
                } label: {
                    HStack {
                        Text("\(index + 1). \(batch.filenames[index])")
                            .font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if let text = overrides[index], !InstructionField.isValid(text) {
                            Text("Too long").font(.footnote.weight(.medium)).foregroundStyle(.red)
                        } else if !(overrides[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Custom").font(.footnote.weight(.medium))
                        }
                        Image(systemName: expanded.contains(index) ? "chevron.up" : "chevron.down")
                            .font(.footnote.bold()).foregroundStyle(WispStyle.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .wispSurface()
                }
                if expanded.contains(index) {
                    InstructionField(text: Binding(get: { overrides[index] ?? "" }, set: { overrides[index] = $0 }),
                                     identifier: "share.instructions.\(index)")
                        .padding(.bottom, 12)
                }
            }
        }
    }

    private func save() {
        guard canSave, !busy else { return }
        guard let directory = ShareInbox.directory else {
            issue = "Open and unlock Wisp first, then try again."
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let resolved = batch.instructions(forAll: instructions, overrides: overrides)
                let result = try await batch.save(to: directory, instructions: resolved)
                queued = result.queued
                overrides = overrides.filter { batch.remaining.contains($0.key) }
                if result.remaining == 0 {
                    instructions = ""
                    finish()
                    return
                }
                issue = "Queued \(queued). Failed \(result.remaining). Unlock Wisp first. Use Import in Wisp for supported files above 24 MB."
            } catch {
                issue = "Open and unlock Wisp first. Share up to 25 supported files at a time."
            }
        }
    }
}
