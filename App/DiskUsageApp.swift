import AppKit
import BrowseCore
import ScanCore
import SwiftUI
import TrashCore

@main
struct DiskUsageApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var session: SessionModel

    init() {
        // Herhangi bir şey okunmadan önce: iCloud dosyaları hiçbir zaman indirilmez. Başarısız
        // olursa tarayıcı başlamayı reddeder ve ekran bunu söyler.
        // Before anything is read: iCloud files are never downloaded. If this fails, the scanner
        // refuses to start and the screen says so.
        DatalessPolicy.disableDownloads()
        // Bir kez, açılışta: uygulamanın kendi kimliği bu anda okunur
        // Once, at launch: the identity of the app itself is read now
        var environment = SessionEnvironment()
        environment.trash = SystemTrashService()
        _session = State(initialValue: SessionModel(environment: environment))
    }

    var body: some Scene {
        // Ürün adı çevrilmez, tek yerden gelir (Config/App.xcconfig)
        // The product name is not translated and comes from one place (Config/App.xcconfig)
        Window(Text(verbatim: Self.displayName), id: "main") {
            RootView(session: session)
                .onAppear { delegate.session = session }
        }
        .defaultSize(width: 980, height: 640)
        .commands {
            CommandGroup(replacing: .newItem) {
                SessionCommands(session: session)
                Divider()
                TrashCommands(session: session)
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
        .disabled(!session.canChooseLocation)
        Button("Scan Again") {
            session.rescan()
        }
        .keyboardShortcut("r")
        .disabled(!session.canRescan)
        Button("Back to Start") {
            session.backToStart()
        }
        .disabled(isAtStart || session.trash.isActive)
    }

    private var isAtStart: Bool {
        if case .start = session.screen {
            return true
        }
        return false
    }
}

/// Komut yalnızca onay penceresini açar; hiçbir kısayol taşımayı başlatmaz
/// The command only opens the confirmation; no shortcut starts a move
private struct TrashCommands: View {
    let session: SessionModel

    var body: some View {
        Button("Move to Trash…") {
            session.requestTrash()
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(session.trashRefusal != nil)
    }
}

/// Taşıma sürerken çıkışı reddeder; sonuç görülmeden uygulama kapanmaz
/// Refuses to quit while a move runs; the app does not close before the result is seen
final class AppDelegate: NSObject, NSApplicationDelegate {
    var session: SessionModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard session?.trash.isMoving == true else {
            return .terminateNow
        }
        NSSound.beep()
        return .terminateCancel
    }
}
