import SwiftUI

@main
struct WispApp: App {
    @State private var library = Library()
    @State private var browser = Browser()

    var body: some Scene {
        #if os(macOS)
        Window("Wisp", id: "library") {
            root.frame(minWidth: 830, minHeight: 530)
        }
        .defaultSize(width: 1140, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Documents…") { browser.pickFiles = true }.keyboardShortcut("o").disabled(library.phase != .open)
                Toggle("Review Imports for Instructions", isOn: $browser.reviewImports)
                    .disabled(library.phase != .open)
                Button("New Folder…") { browser.show(.folder(Folder(name: "", parent: browser.folderID))) }
                    .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(library.phase != .open)
                Button("Scan…") { browser.show(.scan) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(library.phase != .open)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { browser.show(.settings) }.keyboardShortcut(",").disabled(library.phase != .open)
            }
            CommandMenu("Library") {
                Button("Find") { browser.searchSignal += 1 }.keyboardShortcut("f")
                Button("Home") { browser.go(.home) }.keyboardShortcut("1")
                Button("Folders") { browser.go(.folders) }.keyboardShortcut("2")
                Button("Favorites") { browser.go(.favorites) }.keyboardShortcut("3")
                Button("Lock Vault") { library.lock() }.keyboardShortcut("l")
            }
        }
        #else
        WindowGroup { root }
        #endif
    }

    private var root: some View {
        RootView()
            .environment(library).environment(browser)
            .preferredColorScheme(.light).tint(.black)
    }
}

struct RootView: View {
    @Environment(Library.self) var library
    @Environment(Browser.self) var browser
    @Environment(\.scenePhase) private var phase
    @State private var shield = PrivacyShield()
    @State private var incomingFiles = [URL]()

    var body: some View {
        @Bindable var store = library
        Group {
            switch library.phase {
            case .checking:
                WispMark().frame(width: 64, height: 64)
                    .overlay(alignment: .bottom) { ProgressView().offset(y: 46) }
            case .locked, .setup:
                AccessView(requiresPIN: library.phase == .locked && library.vault.requiresPIN)
                    .id(library.phase)
            case .open: Workspace(incomingFiles: $incomingFiles).id(library.session)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.black).background(Color.white.ignoresSafeArea())
        .task {
            if !library.fixture { browser.reviewImports = UserDefaults.standard.bool(forKey: "reviewImports") }
            await library.start()
            shield.observe(library)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { break }
                library.tick()
            }
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            incomingFiles.append(url)
        }
        .onChange(of: browser.reviewImports) { _, review in
            if !library.fixture { UserDefaults.standard.set(review, forKey: "reviewImports") }
        }
        .onChange(of: library.phase) { previous, current in
            if previous == .open { incomingFiles = [] }
            if current != .open { browser.reset() }
        }
        .onChange(of: phase) { _, newValue in
            switch newValue {
            case .active:
                library.tick()
                shield.reveal()
                Task { await library.drainInbox() }
            case .background:
                shield.hide()
                #if os(iOS)
                library.lock()
                #endif
            default: shield.hide()
            }
        }
        .alert("Wisp", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("OK") { store.notice = nil }
        } message: { Text(library.notice ?? "") }
    }
}
