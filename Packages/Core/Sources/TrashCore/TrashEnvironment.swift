import AppKit
import ScanCore
import VolumeInfo

struct RunningApplication: Sendable {
    var name: String
    var path: String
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
    /// İnceleme bitince, son kimlik denetiminden önce; yarış testleri için
    /// After the inspection and before the last identity check; for race tests
    var didInspect: @Sendable () -> Void = {}

    static var system: TrashEnvironment {
        TrashEnvironment(
            userID: getuid(),
            // Sandbox'ta `NSHomeDirectory` kapsayıcıyı verirdi
            // In a sandbox `NSHomeDirectory` would give the container
            homePath: getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? "",
            applicationPath: Bundle.main.bundlePath,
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
            syncState: { url in
                let values = try? url.resourceValues(
                    forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsSharedKey])
                return SyncState(
                    isSynced: values?.isUbiquitousItem == true,
                    isShared: values?.ubiquitousItemIsShared == true)
            },
            moveToTrash: moveWithFileManager)
    }

    /// Gerçek taşıma; paketin tamamında yalnızca burada çağrılır
    /// The real move; the only place in the package that calls it
    static let moveWithFileManager: @Sendable (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}
