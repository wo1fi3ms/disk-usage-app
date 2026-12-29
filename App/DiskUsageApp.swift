import BrowseCore
import ScanCore
import SwiftUI

@main
struct DiskUsageApp: App {
    @State private var session: SessionModel

    init() {
        // Herhangi bir şey okunmadan önce: iCloud dosyaları hiçbir zaman indirilmez. Başarısız
        // olursa tarayıcı başlamayı reddeder ve ekran bunu söyler.
        // Before anything is read: iCloud files are never downloaded. If this fails, the scanner
        // refuses to start and the screen says so.
        DatalessPolicy.disableDownloads()
        _session = State(initialValue: SessionModel())
    }

    var body: some Scene {
        // Ürün adı çevrilmez, tek yerden gelir (Config/App.xcconfig)
        // The product name is not translated and comes from one place (Config/App.xcconfig)
        Window(Text(verbatim: Self.displayName), id: "main") {
            RootView(session: session)
        }
        .defaultSize(width: 980, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {
                SessionCommands(session: session)
            }
        }
    }

    private static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
    }
}

/// Dosya menüsü / The File menu
private struct SessionCommands: View {
    let session: SessionModel

    var body: some View {
        Button("Choose Folder…") {
            Task { await session.chooseFolder() }
        }
        .keyboardShortcut("o")
        .disabled(session.isScanning)
        Button("Scan Again") {
            session.rescan()
        }
        .keyboardShortcut("r")
        .disabled(!session.canRescan)
        Button("Back to Start") {
            session.backToStart()
        }
        .disabled(isAtStart)
    }

    private var isAtStart: Bool {
        if case .start = session.screen {
            return true
        }
        return false
    }
}
