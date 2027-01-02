import Darwin
import Foundation
import LeasedAccess
import Synchronization
import TestSupport
import Testing

@testable import ScanCore

/// Bir düğümün `TreeReading` ile görülen her şeyi / All a `TreeReading` shows of a node
private struct Entry: Equatable {
    let sizes: NodeSizes
    let flags: NodeFlags
    let identity: NodeIdentity
    let volumeID: UUID?
}

/// Yol başına içerik, bir kez sayılan gruplar ve bağlama noktaları
/// The content by path, the groups counted once and the mount points
private struct Content: Equatable {
    var entries: [[UInt8]: Entry] = [:]
    var linkGroups: Set<[String]> = []
    var mountPoints: [String] = []

    init(_ tree: ScanTree) {
        for (path, node) in nodes(of: tree) {
            entries[path] = Entry(
                sizes: tree.sizes(of: node), flags: tree.flags(of: node),
                identity: tree.identity(of: node), volumeID: tree.volumeID(of: node))
            if let group = tree.namesCountedOnce(with: node) {
                linkGroups.insert(group.map(tree.path(of:)))
            }
        }
        mountPoints = tree.mountPoints.map(tree.path(of:)).sorted()
    }
}

/// Her klasörde kısa süre bekler, böylece öteki işçiler de iş alır
/// Waits a little at every folder, so that the other workers get work too
private func slowScanner(
    workers: Int, threads: (@Sendable (String) -> Void)? = nil
) -> TreeScanner {
    var scanner = scanner()
    scanner.workers = workers
    scanner.didList = { _ in
        threads?(Thread.current.name ?? "")
        usleep(200)
    }
    return scanner
}

/// Geniş ve derin bir ağaç; klasörler arasında sabit bağlar ve okunamayan klasörler de var
/// A wide and deep tree, with hard links across folders and unreadable folders
private func wideFixture() throws -> FixtureTree {
    let fixture = try FixtureTree.standard()
    try fixture.directory("wide")
    for first in 0..<8 {
        try fixture.directory("wide/a\(first)")
        for second in 0..<8 {
            try fixture.directory("wide/a\(first)/b\(second)")
            try fixture.file("wide/a\(first)/b\(second)/file", size: 100 * (first + second))
            // Aynı dosyanın bağları farklı işlere düşer / Links of a file land in other jobs
            try fixture.hardLink("wide/a\(first)/b\(second)/link", to: "big")
            // Kopyalar da farklı işlere düşer / Copies land in other jobs too
            try fixture.clone("wide/a\(first)/b\(second)/copy", of: "big")
        }
    }
    try fixture.directory("wide/a3/locked")
    try fixture.restrict("wide/a3/locked", mode: 0o000)
    return fixture
}

@Test func eightWorkersGiveTheTreeOfOne() throws {
    let fixture = try wideFixture()
    defer { fixture.remove() }
    let one = Content(try slowScanner(workers: 1).scan(lease(fixture)))
    #expect(!one.linkGroups.isEmpty)
    let names = Mutex<Set<String>>([])

    for _ in 0..<10 {
        let scanner = slowScanner(workers: 8) { name in
            names.withLock { _ = $0.insert(name) }
        }
        #expect(Content(try scanner.scan(lease(fixture))) == one)
    }

    // İş gerçekten paylaşıldı / The work was really shared
    #expect(names.withLock { $0.count } > 4)
    #expect(try fixture.openDescriptorCount() == 0)
}

/// İş devredilirken `PATH_MAX`'tan derin ağaç da okunur ve sınır küçükken de sonuç aynıdır
/// Trees deeper than `PATH_MAX` are read with work handed over too, and with a small limit
@Test func aSmallDescriptorLimitGivesTheSameTree() throws {
    let fixture = try wideFixture()
    defer { fixture.remove() }
    let one = Content(try slowScanner(workers: 1).scan(lease(fixture)))

    for limit in [1, 8, 16] {
        var scanner = slowScanner(workers: 8)
        scanner.openDirectoryLimit = limit
        #expect(Content(try scanner.scan(lease(fixture))) == one, "limit \(limit)")
    }
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func theWorkersAgreeOnAMountedVolume() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("volume")
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.directory("volume/data")
    try fixture.file("volume/data/shared", size: 50_000)
    for index in 0..<30 {
        try fixture.directory("volume/data/f\(index)")
        try fixture.directory("volume/data/f\(index)/inner")
        try fixture.file("volume/data/f\(index)/inner/file", size: 1_000 * index)
        try fixture.hardLink("volume/data/f\(index)/link", to: "volume/data/shared")
        try fixture.clone("volume/data/f\(index)/clone", of: "volume/data/shared")
    }
    try fixture.directory("volume/data/mounted")
    let inner = try MountedImage(
        in: fixture, image: "inner.dmg", mountPoint: "volume/data/mounted")
    defer { #expect(throws: Never.self) { try inner.eject() } }
    sync()
    let one = Content(try slowScanner(workers: 1).scan(lease(fixture, "volume/data")))
    #expect(one.mountPoints.count == 1)
    // İç birime girilmedi / The inner volume was not entered
    #expect(one.entries[Array("mounted".utf8)]?.volumeID == nil)
    #expect(one.entries[Array("shared".utf8)]?.volumeID != nil)

    for _ in 0..<5 {
        let tree = try slowScanner(workers: 8).scan(lease(fixture, "volume/data"))
        #expect(Content(tree) == one)
    }
}

/// Bağlı klasörlerin vekilleri işçiler arasında da aynı sonucu verir
/// Stand-ins for linked folders give the same result across workers too
@Test func theWorkersAgreeOnLinkedFolders() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("linked")
    try fixture.directory("linked/inner")
    try fixture.file("linked/inner/file", size: 100_000)
    for index in 0..<40 {
        try fixture.directory("other\(index)")
        try fixture.file("other\(index)/file", size: 10)
    }
    var status = stat()
    #expect(lstat(fixture.path("linked"), &status) == 0)
    let inode = status.st_ino
    var results: [Content] = []

    for workers in [1, 8, 8, 8] {
        var scanner = slowScanner(workers: workers)
        scanner.adjustEntry = { name, entry in
            if name == "linked" || name.hasPrefix("other") {
                entry.folderLinkCount = 3
            }
            // Vekil yollar açılınca kimlik tutmaz / The stand-in paths miss the identity
            if name.hasPrefix("other") {
                entry.inode = inode
            }
        }
        results.append(Content(try scanner.scan(lease(fixture))))
    }

    #expect(results.allSatisfy { $0 == results[0] })
}

/// Her geçişte birden çok işçi varken de ikinci geçiş birincisinden sonradır
/// With several workers in each pass the second still comes after the first
@Test func theSecondPassFollowsEveryFirmlinkOfTheFirst() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let dataPath = ["System", "Volumes", "Data"]
    for folder in ["disk", "disk/System", "disk/System/Volumes", "disk/System/Volumes/Data"] {
        try fixture.directory(folder)
    }
    let linked = (0..<20).map { "Linked\($0)" }
    for name in linked {
        try fixture.directory("disk/" + name)
        try fixture.file("disk/" + name + "/file", size: 1_000)
    }
    let root = fixture.path("disk")
    let data = root + "/System/Volumes/Data/"
    let isFirstPassOver = Mutex(false)
    var scanner = slowScanner(workers: 8)
    scanner.startupDisk = StartupDiskLayout(root: root, data: dataPath)
    scanner.adjustEntry = { name, entry in
        if name.hasPrefix("Linked"), !isFirstPassOver.withLock({ $0 }) {
            entry.bsdFlags = (entry.bsdFlags ?? 0) | UInt32(SF_FIRMLINK)
        }
        if name == "Data" {
            entry.mountStatus = UInt32(DIR_MNTSTATUS_MNTPOINT)
        }
    }
    scanner.didFinishPass = { pass in
        guard pass == 1 else {
            return
        }
        isFirstPassOver.withLock { $0 = true }
        for name in linked {
            rename(root + "/" + name, data + name)
        }
    }

    let tree = try scanner.scan(lease(fixture, "disk"))

    for name in linked {
        let again = try #require(node("System/Volumes/Data/" + name, in: tree))
        #expect(tree.flags(of: again) == [.directory, .countedElsewhere], "\(name)")
    }
    #expect(tree.sizes(of: tree.root).logical == 20_000)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func everyWorkerChecksThePolicy() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    var scanner = scanner()
    scanner.downloadsAreDisabled = { Thread.current.name?.hasPrefix("scan-worker") != true }

    #expect(throws: ScanError.downloadPolicyNotInEffect) {
        try scanner.scan(lease(fixture))
    }
}

/// `fts` ve `getattrlist` ile bağımsız ayrılmış toplam: her dosya ve her saf kopya kümesi bir kez
/// The allocated total worked out apart, with `fts` and `getattrlist`: each file and each set of
/// pure copies once
private func totalCountingOnce(below root: String) throws -> UInt64 {
    var files: Set<[UInt64]> = []
    var copies: Set<[UInt64]> = []
    var total: UInt64 = 0
    var request = attrlist()
    request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    request.forkattr = attrgroup_t(ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS)
    for entry in try ftsEntries(of: root) {
        if !entry.isDirectory {
            guard files.insert([UInt64(entry.device), entry.inode]).inserted else {
                continue
            }
            var reply = [UInt8](repeating: 0, count: 64)
            let path = root + "/" + String(decoding: entry.relativePath, as: UTF8.self)
            let read = getattrlist(
                path, &request, &reply, reply.count,
                UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
            if read == 0, entry.allocated > 0 {
                let (id, flags) = reply.withUnsafeBytes {
                    (
                        $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self),
                        $0.loadUnaligned(fromByteOffset: 12, as: UInt64.self)
                    )
                }
                if flags & UInt64(EF_MAY_SHARE_BLOCKS) != 0, id != 0,
                    !copies.insert([id, entry.allocated]).inserted
                {
                    continue
                }
            }
        }
        total += entry.allocated
    }
    return total
}

/// Yalnızca yerelde, istenirse: verilen klasörde 1 ve 8 işçi aynı ağacı ve bağımsız hesapla aynı
/// toplamı verir. `SCAN_COMPARE_PATH=/Applications swift test --filter theWorkersAgreeOnAFolder`
/// Local and on request only: in the given folder 1 and 8 workers give the same tree, with the
/// total worked out apart.
@Test(
    .enabled(
        if: ProcessInfo.processInfo.environment["SCAN_COMPARE_PATH"] != nil,
        "set SCAN_COMPARE_PATH to run"))
func theWorkersAgreeOnAFolder() throws {
    let path = try #require(ProcessInfo.processInfo.environment["SCAN_COMPARE_PATH"])
    let lease = AccessLease.forTesting(directory: URL(filePath: path, directoryHint: .isDirectory))
    var one = scanner()
    one.workers = 1
    let expected = Content(try one.scan(lease))

    for _ in 0..<3 {
        let tree = try scanner().scan(lease)
        #expect(Content(tree) == expected)
        #expect(
            tree.sizes(of: tree.root).allocated == (try totalCountingOnce(below: tree.rootPath)))
    }
    print("compared \(expected.entries.count) items below \(path)")
}
