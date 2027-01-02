import FileAccess
import Foundation
import LeasedAccess
import ScanCore
import Synchronization
import VolumeInfo

@testable import BrowseCore

/// Bellekte uydurma ağaç / A made-up tree in memory
struct MadeUpTree: TreeReading {
    struct Item {
        var name: String
        var size: UInt64
        var flags: NodeFlags
        var children: [Item]

        static func file(_ name: String, _ size: UInt64, _ flags: NodeFlags = []) -> Item {
            Item(name: name, size: size, flags: flags, children: [])
        }

        /// Boyutu çocuklarından gelir / Its size comes from its children
        static func folder(
            _ name: String, _ flags: NodeFlags = [], _ children: [Item] = []
        ) -> Item {
            Item(name: name, size: 0, flags: flags.union(.directory), children: children)
        }
    }

    private struct Entry: Sendable {
        var name: String
        var size: UInt64
        var flags: NodeFlags
        var parent: Int?
        var children: [Int] = []
    }

    private var entries: [Entry] = []
    let rootPath: String
    var root: NodeID { NodeID(index: 0) }

    init(_ children: [Item] = [], flags: NodeFlags = [], rootPath: String = "/made-up") {
        self.rootPath = rootPath
        add(.folder("made-up", flags, children), parent: nil)
    }

    @discardableResult
    private mutating func add(_ item: Item, parent: Int?) -> Int {
        let index = entries.count
        entries.append(Entry(name: item.name, size: item.size, flags: item.flags, parent: parent))
        for child in item.children {
            let added = add(child, parent: index)
            entries[index].children.append(added)
            if !entries[added].flags.contains(.countedElsewhere) {
                entries[index].size += entries[added].size
            }
        }
        return index
    }

    /// Kökten aşağı adlarla düğüm / The node at these names below the root
    func node(_ names: String...) -> NodeID {
        var current = 0
        for name in names {
            current = entries[current].children.first { entries[$0].name == name }!
        }
        return NodeID(index: UInt32(current))
    }

    private func entry(_ node: NodeID) -> Entry { entries[Int(node.index)] }

    func parent(of node: NodeID) -> NodeID? {
        entry(node).parent.map { NodeID(index: UInt32($0)) }
    }

    func children(of node: NodeID) -> [NodeID] {
        entry(node).children.map { NodeID(index: UInt32($0)) }
    }

    func name(of node: NodeID) -> String { entry(node).name }

    func sizes(of node: NodeID) -> NodeSizes {
        // Başka yerde sayılan 0 görünür / What is counted elsewhere shows 0
        let size = entry(node).flags.contains(.countedElsewhere) ? 0 : entry(node).size
        return NodeSizes(allocated: size, logical: size)
    }

    func flags(of node: NodeID) -> NodeFlags { entry(node).flags }

    func volumeID(of node: NodeID) -> UUID? { nil }

    func identity(of node: NodeID) -> NodeIdentity {
        NodeIdentity(
            device: 1, inode: UInt64(node.index),
            modificationTime: FileTime(seconds: 0, nanoseconds: 0),
            kind: entry(node).flags.contains(.directory) ? .folder : .file,
            dataLength: entry(node).flags.contains(.directory) ? 0 : entry(node).size)
    }
}

/// `count` küçük dosya: hiçbiri 1 MB'a ulaşmaz / `count` small files, none reaching 1 MB
func smallFiles(_ count: Int, size: UInt64 = 1_000, prefix: String = "small") -> [MadeUpTree.Item] {
    (0..<count).map { .file("\(prefix) \(String(format: "%05d", $0))", size) }
}

/// Testin yönettiği tarama / A scan the test drives
final class FakeScan: RunningScan {
    let number: Int
    let progress: AsyncStream<ScanProgress>
    private let values: AsyncStream<ScanProgress>.Continuation
    private let results: AsyncStream<Result<MadeUpTree, ScanError>>
    private let finisher: AsyncStream<Result<MadeUpTree, ScanError>>.Continuation
    private let cancels = Mutex(0)

    init(number: Int) {
        self.number = number
        (progress, values) = AsyncStream.makeStream(of: ScanProgress.self)
        (results, finisher) = AsyncStream.makeStream(of: Result<MadeUpTree, ScanError>.self)
    }

    var cancelCount: Int { cancels.withLock { $0 } }

    func send(
        scan: Int? = nil, items: Int, bytes: UInt64, folder: String, used: UInt64? = nil,
        isMerging: Bool = false
    ) {
        values.yield(
            ScanProgress(
                scan: scan ?? number, items: items, allocatedBytes: bytes, folder: folder,
                volumeUsedBytes: used, isMerging: isMerging))
    }

    func finish(_ result: Result<MadeUpTree, ScanError>) {
        finisher.yield(result)
        finisher.finish()
        values.finish()
    }

    func tree() async throws(ScanError) -> any TreeReading {
        for await result in results {
            return try result.get()
        }
        throw .cancelled
    }

    func cancel() {
        cancels.withLock { $0 += 1 }
        finisher.finish()
        values.finish()
    }
}

final class FakeStarter: ScanStarting {
    private struct State {
        var scans: [FakeScan] = []
        var leases: [AccessLease] = []
        var refusal: ScanError?
    }

    private let state = Mutex(State())

    var scans: [FakeScan] { state.withLock { $0.scans } }
    var leases: [AccessLease] { state.withLock { $0.leases } }

    /// Sonraki başlatmalar bu hatayla reddedilsin / Refuse later starts with this error
    func refuse(_ error: ScanError?) {
        state.withLock { $0.refusal = error }
    }

    func start(_ lease: AccessLease) throws(ScanError) -> any RunningScan {
        let (scan, refusal): (FakeScan?, ScanError?) = state.withLock { state in
            if let refusal = state.refusal {
                return (nil, refusal)
            }
            let scan = FakeScan(number: state.scans.count + 1)
            state.scans.append(scan)
            state.leases.append(lease)
            return (scan, nil)
        }
        guard let scan else {
            throw refusal ?? .cancelled
        }
        return scan
    }
}

struct FakePicker: LocationAccess {
    let path: String?

    @MainActor
    func selectLocation() async -> AccessLease? {
        path.map { lease($0) }
    }
}

func lease(_ path: String) -> AccessLease {
    .forTesting(directory: URL(filePath: path, directoryHint: .isDirectory))
}

/// Testin değiştirebildiği bağlama tablosu / A mount table the test can change
final class MountTable: Sendable {
    private let points = Mutex<Set<String>>(["/", "/Volumes/Made Up"])

    var all: Set<String> { points.withLock { $0 } }

    func remove(_ point: String) {
        _ = points.withLock { $0.remove(point) }
    }
}

/// Yolun adından birim ve tür uyduran ortam: `/Volumes/Server` ağdır, `.txt` dosyadır,
/// `/gone` yoktur.
/// An environment that makes up the volume and kind from the path: `/Volumes/Server` is a
/// network volume, `.txt` is a file, `/gone` is not there.
func fakeEnvironment(
    _ starter: FakeStarter, picker: String? = nil, mounts: MountTable = MountTable()
) -> SessionEnvironment {
    var environment = SessionEnvironment()
    environment.starter = starter
    environment.picker = FakePicker(path: picker)
    environment.inspect = { given in
        var path = given
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        let mountPoint =
            ["/Volumes/Server", "/Volumes/Made Up"].first { path.hasPrefix($0) } ?? "/"
        let volume = VolumeLocation(
            mountPoint: mountPoint, isLocal: mountPoint != "/Volumes/Server")
        return ScanTarget(
            path: path, volume: volume, failure: path.hasPrefix("/gone") ? ENOENT : nil,
            isFolder: !path.hasSuffix(".txt"))
    }
    environment.listDisks = {
        [
            Disk(
                mountPoint: "/", name: "Made-up HD", total: 1_000_000, free: 250_000,
                purgeable: 10_000, viewOnly: nil, isStartupDisk: true)
        ]
    }
    environment.mountPoints = { mounts.all }
    // Gerçek disk ölçülmez / No real disk is measured
    environment.measure = { _ in nil }
    // Açıklama görülmüş sayılır; testin ayarlarına dokunulmaz
    // The explanation counts as seen; no settings of the test runner are touched
    environment.introMemory = IntroMemory(wasShown: { _ in true }, markShown: { _ in })
    return environment
}

/// Koşul tutana kadar bekler / Waits until the condition holds
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(30)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(1))
    }
    return true
}

extension SessionModel {
    var status: ScanStatus? {
        if case .scanning(let status) = screen { status } else { nil }
    }

    var browser: BrowserModel? {
        if case .browsing(let browser) = screen { browser } else { nil }
    }

    var problem: Problem? {
        if case .problem(let problem) = screen { problem } else { nil }
    }

    var isAtStart: Bool {
        if case .start = screen { true } else { false }
    }
}
