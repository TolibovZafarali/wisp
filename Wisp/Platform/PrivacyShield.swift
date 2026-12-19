import SwiftUI
#if os(iOS)
import UIKit
import UniformTypeIdentifiers

@MainActor enum PrivateClipboard {
    @discardableResult static func copy(_ text: String) -> Bool {
        let board = UIPasteboard.general
        let previous = board.changeCount
        board.setItems([[UTType.plainText.identifier: text]],
                       options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        return board.changeCount != previous
    }
}

private final class ActivityObserver: UIGestureRecognizer {
    weak var library: Library?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        library?.recordActivity()
        state = .failed
    }
}

@MainActor final class PrivacyShield {
    private var shields = [UIView]()
    private weak var library: Library?
    private var observer: ActivityObserver?
    private var windows: [UIWindow] {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
    }
    func observe(_ library: Library) {
        self.library = library
        let gesture = ActivityObserver()
        gesture.library = library
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        windows.first(where: \.isKeyWindow)?.addGestureRecognizer(gesture)
        observer = gesture
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(typing), name: UITextField.textDidChangeNotification, object: nil)
    }
    @objc func typing() { library?.recordActivity() }
    @objc func hide() {
        for window in windows where window.windowLevel == .normal {
            if let existing = shields.first(where: { $0.superview === window }) {
                window.bringSubviewToFront(existing)
                continue
            }
            let cover = UIView(frame: window.bounds)
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.backgroundColor = .white
            window.addSubview(cover)
            let mark = UIImageView(image: UIImage(named: "InkStar"))
            mark.tintColor = .black
            mark.frame = CGRect(x: cover.bounds.midX - 32, y: cover.bounds.midY - 32, width: 64, height: 64)
            mark.autoresizingMask = [.flexibleTopMargin, .flexibleBottomMargin, .flexibleLeftMargin, .flexibleRightMargin]
            cover.addSubview(mark)
            shields.append(cover)
        }
    }
    func reveal() {
        for cover in shields { cover.removeFromSuperview() }
        shields = []
    }
}
#else
import AppKit

@MainActor enum PrivateClipboard {
    private static var ownedChange: Int?
    private static var expiry: Task<Void, Never>?

    @discardableResult static func copy(_ text: String) -> Bool {
        let board = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        guard item.setString(text, forType: .string) else { return false }
        expiry?.cancel()
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { ownedChange = nil; return false }
        ownedChange = board.changeCount
        expiry = Task {
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            clearIfOwned()
        }
        return true
    }

    static func clearIfOwned() {
        expiry?.cancel()
        expiry = nil
        if let ownedChange, NSPasteboard.general.changeCount == ownedChange {
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        }
        ownedChange = nil
    }
}

@MainActor final class PrivacyShield {
    private var monitor: Any?
    private weak var library: Library?
    private var shields = [NSView]()
    func observe(_ library: Library) {
        guard monitor == nil else { return }
        self.library = library
        for notification in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleep), name: notification, object: nil)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak library] event in
            library?.recordActivity()
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: NSApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reveal), name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    @objc func hide() {
        for window in NSApplication.shared.windows where window.isVisible && window.level == .normal {
            guard let content = window.contentView, let host = content.superview,
                  !shields.contains(where: { $0.superview === host }) else { continue }
            let cover = NSView(frame: content.frame)
            cover.wantsLayer = true
            cover.layer?.backgroundColor = NSColor.white.cgColor
            cover.autoresizingMask = [.width, .height]
            host.addSubview(cover, positioned: .above, relativeTo: content)
            let mark = NSImageView(frame: NSRect(x: cover.bounds.midX - 32, y: cover.bounds.midY - 32, width: 64, height: 64))
            mark.image = NSImage(named: "InkStar")
            mark.contentTintColor = .black
            mark.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
            cover.addSubview(mark)
            shields.append(cover)
        }
    }
    @objc func sleep() {
        hide()
        library?.lock()
        if NSApplication.shared.isActive {
            Task { @MainActor in
                await Task.yield()
                if NSApplication.shared.isActive { reveal() }
            }
        }
    }

    @objc func reveal() {
        library?.tick()
        shields.forEach { $0.removeFromSuperview() }
        shields = []
    }
}
#endif

/// A vault lock still dismisses the interface and cancels processing immediately.
/// Give the single atomic disk commit already underway time to finish before suspension.
@MainActor final class CommitAllowance {
    #if os(iOS)
    private var identifier = UIBackgroundTaskIdentifier.invalid
    #endif

    init() {
        #if os(iOS)
        identifier = UIApplication.shared.beginBackgroundTask(withName: "Save encrypted catalog") { [weak self] in
            self?.finish()
        }
        #endif
    }

    func finish() {
        #if os(iOS)
        guard identifier != .invalid else { return }
        let current = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(current)
        #endif
    }
}
