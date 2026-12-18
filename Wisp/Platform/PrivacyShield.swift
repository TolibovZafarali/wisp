import SwiftUI
#if os(iOS)
import UIKit

private final class ActivityObserver: UIGestureRecognizer {
    weak var library: Library?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        library?.lastActivity = .now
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
    @objc func typing() { library?.lastActivity = .now }
    @objc func hide() {
        guard shields.isEmpty else { return }
        for window in windows where window.windowLevel == .normal {
            let cover = UIView(frame: window.bounds)
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.backgroundColor = .white
            window.addSubview(cover)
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
            library?.lastActivity = .now
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(hide), name: NSApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reveal), name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    @objc func hide() {
        guard shields.isEmpty else { return }
        for window in NSApplication.shared.windows where window.isVisible && window.level == .normal {
            guard let content = window.contentView else { continue }
            let cover = NSView(frame: content.bounds)
            cover.wantsLayer = true
            cover.layer?.backgroundColor = NSColor.white.cgColor
            cover.autoresizingMask = [.width, .height]
            content.addSubview(cover)
            shields.append(cover)
        }
    }
    @objc func sleep() {
        hide()
        library?.lock()
        if NSApplication.shared.isActive { reveal() }
    }

    @objc func reveal() {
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
