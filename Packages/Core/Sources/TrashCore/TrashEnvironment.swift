import AppKit
import ScanCore
import VolumeInfo

struct RunningApplication: Sendable {
    var name: String
    var path: String
    var identity: ApplicationIdentity?

    init(name: String, path: String) {
        self.name = name
        self.path = path
        identity = ApplicationIdentity(path: path)
    }
}

/// Servisin dış dünyası. Testler bunu uydurma bir ev ve sepeti imajın içinde kalan bir taşıma ile
/// kurar; `system` testlerde hiç kullanılmaz.
///
/// The outside world of the service. Tests build it with a made-up home folder and a move that
/// stays inside a disk image; they never use `system`.
struct TrashEnvironment: Sendable {
    var userID: uid_t
    var homePath: String
    var applicationPath: String
    /// Açılışta okunur: uygulama çalışırken taşınırsa yolu artık onu göstermez
    /// Read at launch: once the application is moved while it runs, its path no longer leads to it
    var application: ApplicationIdentity?
    var runningApplications: @Sendable () -> [RunningApplication]
    /// Yolun kendisi için; üst klasörler ayrıca sorulur
    /// For the path itself; the folders above are asked for separately
    var syncState: @Sendable (URL) -> SyncState
    /// Çöp Sepeti'ne taşır ve yeni konumu verir / Moves to the Trash and returns the new location
    var moveToTrash: @Sendable (URL) throws -> URL?
    var mountedVolumes: @Sendable () -> [MountedVolume] = { Volumes.mounted() }
    var downloadsAreDisabled: @Sendable () -> Bool = { DatalessPolicy.downloadsAreDisabled }
    /// Testler kuramayacakları bayrakları (`SF_RESTRICTED`, `SF_DATALESS`) verebilsin diye
    /// So that tests can give flags they cannot set up for real (`SF_RESTRICTED`, `SF_DATALESS`)
    var adjustStatus: (@Sendable (String, inout ItemStatus) -> Void)?
    /// Yarış testleri için: alt ağaç okununca ve politika son kez uygulanınca, son kimlik
    /// denetiminden önce
    /// For race tests: once the subtree was read, and once the policy was applied for the last
    /// time, before the last identity check
    var didInspect: @Sendable () -> Void = {}
    var didRecheck: @Sendable () -> Void = {}

    private static let applicationAtLaunch = ApplicationIdentity(path: Bundle.main.bundlePath)

    static var system: TrashEnvironment {
        TrashEnvironment(
            userID: getuid(),
            // Sandbox'ta `NSHomeDirectory` kapsayıcıyı verirdi
            // In a sandbox `NSHomeDirectory` would give the container
            homePath: getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? "",
            applicationPath: Bundle.main.bundlePath,
            application: applicationAtLaunch,
            runningApplications: {
                NSWorkspace.shared.runningApplications.compactMap { application in
                    guard let url = application.bundleURL ?? application.executableURL else {
                        return nil
                    }
                    return RunningApplication(
                        name: application.localizedName ?? url.lastPathComponent,
                        path: url.path(percentEncoded: false))
                }
            },
            syncState: askForSyncState,
            moveToTrash: moveWithFileManager)
    }

    /// Yanıtlanamayan soru "eşzamanlanıyor" sayılır
    /// A question that cannot be answered counts as "synced"
    static let askForSyncState: @Sendable (URL) -> SyncState = { url in
        guard
            let values = try? url.resourceValues(
                forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsSharedKey])
        else {
            return SyncState(isSynced: true)
        }
        return SyncState(
            isSynced: values.isUbiquitousItem == true,
            isShared: values.ubiquitousItemIsShared == true)
    }

    /// Gerçek taşıma; paketin tamamında yalnızca burada çağrılır
    /// The real move; the only place in the package that calls it
    static let moveWithFileManager: @Sendable (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}
