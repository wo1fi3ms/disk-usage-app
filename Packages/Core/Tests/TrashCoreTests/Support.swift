import Darwin
import Foundation
import LeasedAccess
import ScanCore
import TestSupport
import Testing

@testable import TrashCore

/// Sepeti imajın dışında kalan bir taşıma hiç başlamaz
/// A move whose Trash is outside the image never starts
struct TrashOutsideImage: Error {
    let path: String
}

/// Testlerin gerçek taşımaya ulaşabildiği tek yer. Her taşımadan önce imajın sepetinin imajın
/// içinde olduğunu ve öğenin imajda durduğunu denetler.
///
/// The only way for the tests to reach the real move. Before every move it checks that the Trash
/// of the image is inside the image and that the item is on the image.
struct ImageTrash: Sendable {
    let root: String

    init(root: String) throws {
        self.root = root
        try check()
    }

    private func isInside(_ path: String) -> Bool {
        guard let (folder, name) = splitLast(path), let resolved = realpath(folder, nil) else {
            return false
        }
        defer { free(resolved) }
        return join(String(cString: resolved), name).hasPrefix(root + "/")
    }

    private func check() throws {
        var status = statfs()
        guard statfs(root, &status) == 0 else {
            throw TrashOutsideImage(path: root)
        }
        let mountPoint = withUnsafeBytes(of: status.f_mntonname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard mountPoint == root, root.contains("/disk-usage-fixture-") else {
            throw TrashOutsideImage(path: mountPoint)
        }
        let trash = try FileManager.default.url(
            for: .trashDirectory, in: .userDomainMask,
            appropriateFor: URL(filePath: root, directoryHint: .isDirectory), create: true)
        guard isInside(TrashCore.path(of: trash)) else {
            throw TrashOutsideImage(path: trash.path(percentEncoded: false))
        }
    }

    func move(_ url: URL) throws -> URL? {
        try check()
        let path = TrashCore.path(of: url)
        var item = stat()
        var image = stat()
        guard isInside(path), lstat(path, &item) == 0, lstat(root, &image) == 0,
            item.st_dev == image.st_dev
        else {
            throw TrashOutsideImage(path: path)
        }
        let result = try TrashEnvironment.moveWithFileManager(url)
        if let result, !isInside(TrashCore.path(of: result)) {
            Issue.record("the item left the image: \(result)")
        }
        return result
    }
}

/// Uydurma bir ev; gerçek ev klasörü testlerde hiç okunmaz. Taşıma işlevi hep hata verir.
/// A made-up home folder; the tests never read the real one. Its move always fails.
func environment(home: String) -> TrashEnvironment {
    DatalessPolicy.disableDownloads()
    return TrashEnvironment(
        userID: getuid(), homePath: home, applicationPath: "/no-such-folder/Test.app",
        application: ApplicationIdentity(key: FileKey(device: -1, inode: 0)),
        runningApplications: { [] }, syncState: { _ in SyncState() },
        moveToTrash: { throw TrashOutsideImage(path: $0.path(percentEncoded: false)) })
}

/// Bağlı geçici bir imaj (`volume`) ve onun dışında uydurma bir ev (`home`)
/// A mounted temporary image (`volume`) and a made-up home folder (`home`) outside it
///
/// Kurulduktan sonra değişmez; testler onu ortak kullanabilir. `FixtureTree`'nin durum tutan
/// `restrict` işlevi burada kullanılmaz.
/// Unchanged once set up, so tests can share it. `restrict` of `FixtureTree`, which keeps state,
/// is not used here.
final class TestVolume: @unchecked Sendable {
    let tree: FixtureTree
    private var image: MountedImage
    let trash: ImageTrash

    init(_ fileSystem: String, ignoresOwnership: Bool = false) throws {
        tree = try FixtureTree()
        try tree.directory("home")
        try tree.directory("volume")
        image = try MountedImage(
            in: tree, image: "image.dmg", mountPoint: "volume", fileSystem: fileSystem,
            ignoresOwnership: ignoresOwnership)
        do {
            trash = try ImageTrash(root: tree.path("volume"))
        } catch {
            eject(image)
            throw error
        }
    }

    /// Aynı yere başka bir disk takar. Yalnızca tek testin kendi biriminde.
    /// Attaches another disk at the same place. Only for the volume of a single test.
    func replace() throws {
        eject(image)
        image = try MountedImage(
            in: tree, image: "other.dmg", mountPoint: "volume", ignoresOwnership: false)
    }

    func remove() {
        eject(image)
        tree.remove()
    }
}

/// Yeni bağlanan birim kısa süre meşgul olabilir / A volume mounted just now can be busy
private func eject(_ image: MountedImage) {
    for _ in 0..<20 {
        if (try? image.eject()) != nil {
            return
        }
        usleep(250_000)
    }
}

/// Bağlamak yavaştır: olağan bir birim yeten testler takım başına tek APFS ve tek HFS+ imajını
/// ayrı klasörlerde paylaşır.
/// Mounting is slow: tests that are fine with an ordinary volume share one APFS and one HFS+
/// image per suite, in folders of their own.
struct SharedVolumes: SuiteTrait, TestScoping {
    @TaskLocal static var current: [String: TestVolume] = [:]

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        var volumes: [String: TestVolume] = [:]
        defer {
            for volume in volumes.values {
                volume.remove()
            }
        }
        for fileSystem in ["APFS", "HFS+"] {
            volumes[fileSystem] = try TestVolume(fileSystem)
        }
        try await Self.$current.withValue(volumes) { try await function() }
    }
}

extension Trait where Self == SharedVolumes {
    static var sharedVolumes: Self { Self() }
}

/// Bir testin birimi ve içindeki kendi klasörü / The volume of a test and its own folder in it
final class ImageFixture {
    private let volume: TestVolume
    private let ownsVolume: Bool
    private var nested: [MountedImage] = []
    var tree: FixtureTree { volume.tree }
    /// Ağaca göre; taranan yer. Sepet bunun dışındadır.
    /// Relative to the tree; what is scanned. The Trash is outside it.
    let work: String
    var environment: TrashEnvironment

    /// Ortak birimde / On the shared volume
    convenience init(_ fileSystem: String = "APFS") throws {
        try self.init(try #require(SharedVolumes.current[fileSystem]), ownsVolume: false)
    }

    /// Köküne dokunulacak ya da başka türlü bağlanacak, yalnızca bu testin birimi
    /// A volume of this test alone, to touch its root or to mount it in another way
    convenience init(ownVolume fileSystem: String, ignoresOwnership: Bool = false) throws {
        try self.init(
            try TestVolume(fileSystem, ignoresOwnership: ignoresOwnership), ownsVolume: true)
    }

    private init(_ volume: TestVolume, ownsVolume: Bool) throws {
        self.volume = volume
        self.ownsVolume = ownsVolume
        work = "volume/work-" + UUID().uuidString
        environment = TrashCoreTests.environment(home: volume.tree.path("home"))
        let trash = volume.trash
        environment.moveToTrash = { try trash.move($0) }
        try volume.tree.directory(work)
    }

    func path(_ relative: String) -> String {
        tree.path(work + "/" + relative)
    }

    func directory(_ relative: String) throws {
        try tree.directory(work + "/" + relative)
    }

    func file(_ relative: String, size: Int = 10) throws {
        try tree.file(work + "/" + relative, size: size)
    }

    /// Yeni diskte de aynı çalışma klasörünü açar / Makes the same work folder on the new disk
    func replaceVolume() throws {
        try #require(ownsVolume)
        try volume.replace()
        try volume.tree.directory(work)
    }

    func mountInside(_ relative: String) throws {
        nested.append(
            try MountedImage(
                in: tree, image: UUID().uuidString + ".dmg", mountPoint: work + "/" + relative))
    }

    func remove() {
        for image in nested.reversed() {
            eject(image)
        }
        if ownsVolume {
            volume.remove()
        }
    }

    func session(
        _ relative: String = "", environment: TrashEnvironment? = nil
    ) throws -> Session {
        try Session(
            tree, relative.isEmpty ? work : work + "/" + relative,
            environment: environment ?? self.environment)
    }
}

/// Taramanın, birimi başka bildirilen hâli / A scan that reports another volume
struct RelabelledTree: TreeReading {
    let base: ScanTree
    let volumeID: UUID?

    var rootPath: String { base.rootPath }
    var root: NodeID { base.root }
    func parent(of node: NodeID) -> NodeID? { base.parent(of: node) }
    func children(of node: NodeID) -> [NodeID] { base.children(of: node) }
    func name(of node: NodeID) -> String { base.name(of: node) }
    func sizes(of node: NodeID) -> NodeSizes { base.sizes(of: node) }
    func flags(of node: NodeID) -> NodeFlags { base.flags(of: node) }
    func identity(of node: NodeID) -> NodeIdentity { base.identity(of: node) }
    func volumeID(of node: NodeID) -> UUID? { volumeID }
}

/// Bir tarama ve üzerindeki servis / A scan and the service on it
struct Session {
    let scanned: ScanTree
    let lease: AccessLease
    let service: SystemTrashService

    init(_ tree: FixtureTree, _ relative: String, environment: TrashEnvironment) throws {
        lease = .forTesting(
            directory: URL(filePath: tree.path(relative), directoryHint: .isDirectory))
        scanned = try TreeScanner().scan(lease)
        service = SystemTrashService(environment: environment)
    }

    func node(_ path: String) throws -> NodeID {
        try path.split(separator: "/").reduce(scanned.root) { folder, name in
            try #require(
                scanned.children(of: folder).first { scanned.name(of: $0) == name },
                "\(path) is not in the scan")
        }
    }

    func review(_ path: String) throws -> TrashReview {
        try #require(service.review([try node(path)], in: scanned, lease: lease).first)
    }

    func verdict(_ path: String) throws -> TrashVerdict {
        try review(path).verdict
    }

    func confirm(_ paths: String...) throws -> [ConfirmedItem] {
        try paths.map { path in
            let review = try review(path)
            return try #require(review.confirmed(), "\(path) is \(review.verdict)")
        }
    }

    func move(_ items: [ConfirmedItem]) -> [TrashOutcome] {
        service.move(items, lease: lease).entries.map(\.outcome)
    }
}

/// `lstat` ile var mı, bağ izlenmeden / Whether it exists by `lstat`, without following links
func exists(_ path: String) -> Bool {
    var status = stat()
    return lstat(path, &status) == 0
}

func inode(_ path: String) throws -> UInt64 {
    var status = stat()
    try #require(lstat(path, &status) == 0, "\(path) does not exist")
    return status.st_ino
}

extension TrashVerdict {
    var concernKinds: [Concern.Kind] {
        if case .needsConfirmation(let concerns) = self {
            return concerns.map(\.kind)
        }
        return []
    }
}

extension TrashOutcome {
    var destination: URL? {
        if case .moved(let url) = self {
            return url
        }
        return nil
    }
}
