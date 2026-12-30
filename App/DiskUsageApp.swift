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
            AppCommands(session: session)
        }
    }

    private static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
    }
}
