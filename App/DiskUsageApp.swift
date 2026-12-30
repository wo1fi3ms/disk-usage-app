import BrowseCore
import ScanCore
import SwiftUI
import TrashCore

#if UPDATE_CHECK
    import UpdateCheck
#endif

@main
struct DiskUsageApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var session: SessionModel
    @State private var language = LanguageSetting(
        defaults: .standard, domain: Bundle.main.bundleIdentifier ?? "")
    #if UPDATE_CHECK
        @State private var updates = UpdateModel.ofBundle()
    #endif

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
            rootView
                .onAppear { delegate.session = session }
        }
        .defaultSize(width: 980, height: 640)
        .commands {
            commands
        }
        Settings {
            settingsView
        }
    }

    private var rootView: RootView {
        var view = RootView(session: session)
        #if UPDATE_CHECK
            view.updates = updates
        #endif
        return view
    }

    private var commands: AppCommands {
        var commands = AppCommands(session: session)
        #if UPDATE_CHECK
            commands.updates = updates
        #endif
        return commands
    }

    private var settingsView: SettingsView {
        var view = SettingsView(session: session, language: language)
        view.restart = { [delegate] in delegate.restart() }
        #if UPDATE_CHECK
            view.updates = updates
        #endif
        return view
    }

    private static var displayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
    }
}
