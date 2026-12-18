import SwiftUI

#if os(iOS)
import AVFoundation
import VisionKit

struct DocumentCamera: UIViewControllerRepresentable {
    var maximumBytes = PDFTools.interactiveLimit
    let finish: (Result<[Data], Error>) -> Void

    static var supported: Bool { VNDocumentCameraViewController.isSupported }

    static func authorized() async -> Bool {
        guard supported else { return false }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(maximumBytes: maximumBytes, finish: finish) }

    @MainActor
    final class Coordinator: NSObject, @MainActor VNDocumentCameraViewControllerDelegate {
        let finish: (Result<[Data], Error>) -> Void
        let maximumBytes: Int

        init(maximumBytes: Int, finish: @escaping (Result<[Data], Error>) -> Void) {
            self.maximumBytes = maximumBytes
            self.finish = finish
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            finish(.success([]))
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            finish(.failure(MediaFailure.noCamera))
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            controller.view.isUserInteractionEnabled = false
            let progress = UIActivityIndicatorView(style: .large)
            progress.center = CGPoint(x: controller.view.bounds.midX, y: controller.view.bounds.midY)
            progress.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleRightMargin, .flexibleLeftMargin]
            controller.view.addSubview(progress)
            progress.startAnimating()
            Task {
                do {
                    var pages = [Data]()
                    var remaining = maximumBytes
                    for index in 0..<scan.pageCount {
                        let image = scan.imageOfPage(at: index)
                        let encoded = try await MediaWork.run {
                            // PNG retains the pixels returned by VisionKit before Wisp applies edits.
                            if image.imageOrientation == .up, let data = image.pngData() { return data }
                            guard let oriented = CIImage(image: image, options: [.applyOrientationProperty: true]),
                                  let pixels = CIContext().createCGImage(oriented, from: oriented.extent)
                            else { throw MediaFailure.failedWrite }
                            return try PDFTools.encode(pixels, type: .png)
                        }
                        guard encoded.count <= remaining else { throw MediaFailure.tooLarge }
                        remaining -= encoded.count
                        pages.append(encoded)
                    }
                    finish(.success(pages))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }
}
#elseif os(macOS)
import AppKit

struct ContinuityScanButton: NSViewRepresentable {
    let label: String
    let receive: (Data) -> Void
    let fromFinder: () -> Void
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> RequestButton {
        let button = RequestButton(title: label, target: nil, action: #selector(RequestButton.showMenu))
        button.target = button
        button.isBordered = false
        button.font = .systemFont(ofSize: 14, weight: .medium)
        button.contentTintColor = .black
        return button
    }

    func updateNSView(_ view: RequestButton, context: Context) {
        view.title = label
        view.receive = receive
        view.fromFinder = fromFinder
        view.isEnabled = enabled
    }

    final class RequestButton: NSButton, @MainActor NSServicesMenuRequestor {
        var receive: ((Data) -> Void)?
        var fromFinder: (() -> Void)?
        override var acceptsFirstResponder: Bool { true }

        @objc func showMenu() {
            guard let event = NSApp.currentEvent else { return }
            window?.makeFirstResponder(self)
            let menu = NSMenu()
            let item = NSMenuItem(title: "Choose from Finder…", action: #selector(chooseFile), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            // AppKit contributes the nearby devices and scanning commands for supported requestors.
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func chooseFile() { fromFinder?() }

        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                     returnType: NSPasteboard.PasteboardType?) -> Any? {
            if isEnabled, let type = returnType, type == .pdf || NSImage.imageTypes.contains(type.rawValue) {
                return self
            }
            return super.validRequestor(forSendType: sendType, returnType: returnType)
        }

        func readSelection(from pasteboard: NSPasteboard) -> Bool {
            guard isEnabled, let receive else { return false }
            if let pdf = pasteboard.data(forType: .pdf) {
                receive(pdf)
                return true
            }
            guard let image = NSImage(pasteboard: pasteboard)?.tiffRepresentation else { return false }
            receive(image)
            return true
        }
    }
}
#endif
