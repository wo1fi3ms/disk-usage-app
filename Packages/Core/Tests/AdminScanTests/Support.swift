import AdminScan
import Foundation
import LeasedAccess
import Synchronization
import TestSupport
import Testing

@testable import AdminScanHelper
@testable import ScanCore

func scanner(workers: Int = 8) -> TreeScanner {
    DatalessPolicy.disableDownloads()
    var scanner = TreeScanner()
    scanner.stuckWorkers = StuckWorkers()
    scanner.workers = workers
    return scanner
}

func lease(_ fixture: FixtureTree, _ relative: String = "") -> AccessLease {
    .forTesting(directory: URL(filePath: fixture.path(relative), directoryHint: .isDirectory))
}

func node(_ path: String, in tree: some TreeReading) throws -> NodeID {
    try path.split(separator: "/").reduce(tree.root) { folder, name in
        try #require(
            tree.children(of: folder).first { tree.name(of: $0) == name },
            "\(path) is not in the tree")
    }
}

/// Yönetici onayının yerine geçer ve kaç kez sorulduğunu sayar
/// Stands in for the administrator's confirmation and counts how often it was asked for
final class FakeCheck: AdministratorCheck {
    private let asked = Mutex<[Data]>([])
    private let requests = Mutex<[Data]>([])
    private let answer: @Sendable () -> Bool

    init(_ answer: @escaping @Sendable () -> Bool = { true }) {
        self.answer = answer
    }

    var proofs: [Data] { asked.withLock { $0 } }
    var confirmedRequests: [Data] { requests.withLock { $0 } }

    func isConfirmed(
        _ proof: Data, for request: Data, isWithdrawn: @escaping @Sendable () -> Bool
    ) -> Bool {
        asked.withLock { $0.append(proof) }
        requests.withLock { $0.append(request) }
        return answer()
    }
}

/// Uygulamanın ucu: gelen dilimleri tutar / The app's end: keeps the chunks that arrive
final class Inbox: AnswerReceiver {
    typealias Receive = @Sendable (_ number: Int, _ done: @escaping @Sendable () -> Void) -> Void

    private let received = Mutex<[Data]>([])
    private let didReceive: Receive
    private let givenUp = Atomic<Int>(0)
    var timesGivenUp: Int { givenUp.load(ordering: .relaxed) }

    /// Bir şey verilmezse her dilim hemen karşılanır
    /// Every chunk is acknowledged at once unless told otherwise
    init(didReceive: @escaping Receive = { _, done in done() }) {
        self.didReceive = didReceive
    }

    var chunks: [Data] { received.withLock { $0 } }

    func didGiveUp() {
        givenUp.wrappingAdd(1, ordering: .relaxed)
    }

    func receive(_ chunk: Data, done: @escaping @Sendable () -> Void) {
        let number = received.withLock { received in
            received.append(chunk)
            return received.count
        }
        didReceive(number, done)
    }
}

/// Testlerin yardımcısı; gerçeği gibi açar, ama hiçbir hakkı yoktur
/// The helper of the tests; it opens as the real one does, but without any rights
func system(
    workers: Int = 8, _ change: (inout HelperSystem) -> Void = { _ in }
) -> HelperSystem {
    #expect(HelperService.prepareProcess())
    var system = HelperSystem()
    system.scanner = scanner(workers: workers)
    change(&system)
    return system
}

/// Klasörleri okur ve bütün dilimleri verir / Reads the folders and gives all chunks
func answerChunks(
    to request: AdminScanRequest, system: HelperSystem, check: FakeCheck = FakeCheck()
) -> [Data] {
    let service = HelperService(check: check, system: system)
    let inbox = Inbox()
    let connection = service.connection(to: inbox)
    #expect(connection.start(request.message, proof: Data()) == .started)
    #expect(connection.waitUntilIdle())
    return inbox.chunks
}

func merged(
    _ request: AdminScanRequest, _ chunks: [Data]
) throws(AdminScanError) -> ScanTree {
    var answer = AdminScanAnswer(to: request)
    for chunk in chunks {
        try answer.add(chunk)
    }
    return try answer.merged()
}

func merged(_ tree: ScanTree, system: HelperSystem) throws -> ScanTree {
    let request = try #require(AdminScanRequest(for: tree))
    return try merged(request, answerChunks(to: request, system: system))
}

/// Bir ağacın düğüm numaralarından bağımsız bütün içeriği
/// All that a tree holds, apart from the numbers of its nodes
struct Snapshot: Equatable {
    struct Entry: Equatable {
        var sizes: NodeSizes
        var flags: NodeFlags
        var device: Int32
        var inode: UInt64
        var kind: NodeKind
        var dataLength: UInt64
        var modificationTime: FileTime?
        var volumeID: UUID?
        /// Boyutu bir kez sayılan adlar / The names counted once together
        var countedOnce: Set<String>
    }

    var entries: [String: Entry] = [:]
    var mountPoints: [String] = []
    var nodeCount = 0

    init(_ tree: ScanTree, keepsMark: Bool = false) {
        nodeCount = tree.nodeCount
        var pending = [tree.root]
        while let node = pending.popLast() {
            let path = tree.path(of: node)
            var flags = tree.flags(of: node)
            if !keepsMark {
                flags.remove(.readByHelper)
            }
            #expect(entries[path] == nil, "\(path) is there twice")
            let identity = tree.identity(of: node)
            entries[path] = Entry(
                sizes: tree.sizes(of: node), flags: flags, device: identity.device,
                inode: identity.inode, kind: identity.kind, dataLength: identity.dataLength,
                modificationTime: identity.modificationTime,
                volumeID: tree.volumeID(of: node),
                countedOnce: Set((tree.namesCountedOnce(with: node) ?? []).map(tree.path(of:))))
            for child in tree.children(of: node) {
                #expect(tree.parent(of: child) == node)
                pending.append(child)
            }
        }
        // Ulaşılamayan düğüm yok / No node is out of reach
        #expect(entries.count == nodeCount)
        mountPoints = tree.mountPoints.map(tree.path(of:)).sorted()
    }

    func without(_ field: WritableKeyPath<Entry, UUID?>) -> Snapshot {
        var result = self
        for path in entries.keys {
            result.entries[path]?[keyPath: field] = nil
        }
        return result
    }

    func withoutTime(_ paths: [String]) -> Snapshot {
        var result = self
        for path in paths {
            result.entries[path]?.modificationTime = nil
        }
        return result
    }

    /// Farkların ilk birkaçı; eşitse boş / The first few differences; empty if equal
    func differences(from other: Snapshot) -> [String] {
        var result: [String] = []
        for path in Set(entries.keys).union(other.entries.keys).sorted()
        where entries[path] != other.entries[path] {
            result.append(
                "\(path): \(String(describing: entries[path])) / \(String(describing: other.entries[path]))"
            )
        }
        if mountPoints != other.mountPoints {
            result.append("mount points: \(mountPoints) / \(other.mountPoints)")
        }
        return Array(result.prefix(5))
    }
}

/// İşaretli düğümlerin köke göre yolları / The paths of the marked nodes below the root
func marked(_ tree: ScanTree) -> Set<String> {
    Set(
        (0..<UInt32(tree.nodeCount)).map(NodeID.init(index:))
            .filter { tree.flags(of: $0).contains(.readByHelper) }
            .map { String(tree.path(of: $0).dropFirst(tree.rootPath.count + 1)) })
}
