import Darwin
import FileAccess
import Foundation
import TestSupport
import Testing

@testable import ScanCore

private typealias Name = FixtureTree.Name

private func scanner() -> TreeScanner {
    DatalessPolicy.disableDownloads()
    return TreeScanner()
}

private func lease(_ fixture: FixtureTree, _ relative: String = "") -> AccessLease {
    .forTesting(directory: URL(filePath: fixture.path(relative), directoryHint: .isDirectory))
}

/// Köke göre yolun baytlarıyla düğümler. Yalnızca `TreeReading` kullanır.
/// Nodes by the bytes of their path below the root. Uses `TreeReading` only.
private func nodes(of tree: some TreeReading) -> [[UInt8]: NodeID] {
    var result: [[UInt8]: NodeID] = [[]: tree.root]
    var pending: [(NodeID, [UInt8])] = [(tree.root, [])]
    while let (node, path) = pending.popLast() {
        for child in tree.children(of: node) {
            let childPath =
                path + (path.isEmpty ? [] : [UInt8(ascii: "/")]) + Array(tree.name(of: child).utf8)
            result[childPath] = child
            pending.append((child, childPath))
        }
    }
    return result
}

private func node(_ path: String, in tree: some TreeReading) -> NodeID? {
    nodes(of: tree)[Array(path.utf8)]
}

/// Ağacı, aynı klasörün `fts` görünümüyle öğe öğe ve toplamda karşılaştırır.
/// Compares the tree with the `fts` view of the same folder, item by item and in total.
private func expectSameAsFts(
    _ tree: some TreeReading, _ root: String, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let found = nodes(of: tree)
    let expected = try ftsEntries(of: root)
    #expect(found.count == expected.count, sourceLocation: sourceLocation)

    var allocated: UInt64 = 0
    var logical: UInt64 = 0
    for entry in expected {
        let path = String(decoding: entry.relativePath, as: UTF8.self)
        guard let node = found[entry.relativePath] else {
            Issue.record("missing: \(path)", sourceLocation: sourceLocation)
            continue
        }
        let identity = tree.identity(of: node)
        #expect(identity.inode == entry.inode, "\(path)", sourceLocation: sourceLocation)
        #expect(identity.device == entry.device, "\(path)", sourceLocation: sourceLocation)
        #expect(
            identity.modificationTime
                == FileTime(
                    seconds: entry.modificationSeconds,
                    nanoseconds: entry.modificationNanoseconds),
            "\(path)", sourceLocation: sourceLocation)
        #expect(
            tree.flags(of: node).contains(.directory) == entry.isDirectory, "\(path)",
            sourceLocation: sourceLocation)

        // Klasörlerin ayrılmış bloğu toplama girer (APFS'te sıfır), uzunluğu girmez
        // Folder blocks count towards the total (none on APFS), folder lengths do not
        allocated += entry.allocated
        if !entry.isDirectory {
            logical += entry.logical
            #expect(
                tree.sizes(of: node)
                    == NodeSizes(allocated: entry.allocated, logical: entry.logical),
                "\(path)", sourceLocation: sourceLocation)
        }
    }
    #expect(
        tree.sizes(of: tree.root) == NodeSizes(allocated: allocated, logical: logical),
        sourceLocation: sourceLocation)
}

@Test func matchesFtsByteForByte() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture))

    #expect(tree.rootPath == fixture.root)
    #expect(tree.name(of: tree.root) == (fixture.root as NSString).lastPathComponent)
    try expectSameAsFts(tree, fixture.root)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func everyHardLinkAndCloneIsCounted() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture))

    let big = try #require(node("big", in: tree))
    for path in ["hard-link", "nested/hard-link", "nested/clone"] {
        let other = try #require(node(path, in: tree))
        #expect(tree.sizes(of: other) == tree.sizes(of: big))
    }
    #expect(tree.sizes(of: big).logical == 100_000)
    let clone = try #require(node("nested/clone", in: tree))
    #expect(tree.flags(of: clone).contains(.mayShareBlocks))
}

@Test func sparseAndCompressedFilesUseLessThanTheirLength() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture))

    for (path, length) in [("sparse", 100_000_000), ("compressed", 60_000)] {
        let sizes = tree.sizes(of: try #require(node(path, in: tree)))
        #expect(sizes.logical == UInt64(length))
        #expect(sizes.allocated < sizes.logical)
    }
    // Kaynak çatalı ayrılmış boyuta girer, veri uzunluğuna girmez
    // The resource fork counts as allocated, not as data length
    let forked = tree.sizes(of: try #require(node("forked", in: tree)))
    #expect(forked.logical == 1)
    #expect(forked.allocated >= 50_000)
}

@Test func symbolicLinksAreNotFollowed() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture))

    for path in ["link-to-file", "link-to-folder", "loop", "first", "second", "dangling"] {
        let link = try #require(node(path, in: tree), "\(path)")
        #expect(tree.flags(of: link) == .symbolicLink)
        #expect(tree.children(of: link).isEmpty)
    }
}

@Test func unreadableFoldersAreMarked() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture))

    for path in ["locked", "no-search"] {
        let folder = try #require(node(path, in: tree))
        #expect(tree.flags(of: folder) == [.directory, .permissionDenied])
        #expect(tree.children(of: folder).isEmpty)
    }
    let empty = try #require(node("empty-folder", in: tree))
    #expect(tree.flags(of: empty) == .directory)
    #expect(tree.sizes(of: empty) == NodeSizes(allocated: 0, logical: 0))
}

@Test func keepsNamesByteForByte() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture))

    let folder = try #require(node("names", in: tree))
    let found = Set(tree.children(of: folder).map { Array(tree.name(of: $0).utf8) })
    #expect(found == Set([Name.emoji, Name.decomposed, Name.longest].map { Array($0.utf8) }))
}

@Test func readsTreesDeeperThanPathMax() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    for limit in [1, 2, 32] {
        var scanner = scanner()
        scanner.openDirectoryLimit = limit
        let tree = try scanner.scan(lease(fixture))

        let levels = Array(repeating: Name.deepLevel, count: Name.deepLevels)
        let file = try #require(
            node((["deep"] + levels + ["file"]).joined(separator: "/"), in: tree))
        #expect(tree.path(of: file).utf8.count > Int(PATH_MAX))
        #expect(tree.sizes(of: file).logical == 10)
        try expectSameAsFts(tree, fixture.root)
        #expect(try fixture.openDescriptorCount() == 0)
    }
}

@Test func aSmallBufferGivesTheSameTree() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    var scanner = scanner()
    // En uzun adlı tek girdi sığacak kadar / Just enough for one entry with the longest name
    scanner.bufferSize = 512
    try expectSameAsFts(scanner.scan(lease(fixture)), fixture.root)
}

@Test func releasedLeaseIsRefused() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let released = lease(fixture)
    released.release()

    #expect(throws: ScanError.accessReleased) {
        try scanner().scan(released)
    }
}

@Test func releasingTheLeaseStopsARunningScan() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }
    let lease = lease(fixture)
    var scanner = scanner()
    scanner.openDirectoryLimit = 2
    scanner.didList = { name in
        if name == Name.deepLevel {
            lease.release()
        }
    }

    #expect(throws: ScanError.accessReleased) {
        try scanner.scan(lease)
    }
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func doesNotStartWhileDownloadsAreAllowed() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    var scanner = scanner()
    scanner.downloadsAreDisabled = { false }

    #expect(throws: ScanError.downloadPolicyNotInEffect) {
        try scanner.scan(lease(fixture))
    }
}

@Test func turningDownloadsOffTakesEffect() {
    #expect(DatalessPolicy.disableDownloads())
    #expect(DatalessPolicy.downloadsAreDisabled)
}

@Test func aMissingOrNonFolderLocationIsAnError() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.file("file")

    #expect(throws: ScanError.locationUnavailable(code: ENOENT)) {
        try scanner().scan(lease(fixture, "missing"))
    }
    #expect(throws: ScanError.locationUnavailable(code: ENOTDIR)) {
        try scanner().scan(lease(fixture, "file"))
    }
}

@Test func anUnreadableLocationGivesAMarkedRoot() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("locked")
    try fixture.restrict("locked", mode: 0o000)

    let tree = try scanner().scan(lease(fixture, "locked"))

    #expect(tree.flags(of: tree.root) == [.directory, .permissionDenied])
    #expect(tree.children(of: tree.root).isEmpty)
    #expect(tree.name(of: tree.root) == "locked")
}

@Test func aFolderSwappedForALinkIsNotFollowed() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("scanned")
    try fixture.directory("scanned/victim")
    try fixture.directory("outside")
    try fixture.file("outside/secret", size: 10)
    var scanner = scanner()
    scanner.didList = { [root = fixture.root] name in
        if name == "scanned" {
            rmdir(root + "/scanned/victim")
            symlink(root + "/outside", root + "/scanned/victim")
        }
    }

    let tree = try scanner.scan(lease(fixture, "scanned"))

    let victim = try #require(node("victim", in: tree))
    #expect(tree.flags(of: victim) == [.directory, .readFailed])
    #expect(tree.children(of: victim).isEmpty)
}

@Test func aFolderReplacedByAnotherIsNotRead() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("scanned")
    try fixture.directory("scanned/victim")
    try fixture.directory("other")
    try fixture.file("other/new", size: 10)
    var scanner = scanner()
    scanner.didList = { [root = fixture.root] name in
        if name == "scanned" {
            rename(root + "/scanned/victim", root + "/old")
            rename(root + "/other", root + "/scanned/victim")
        }
    }

    let tree = try scanner.scan(lease(fixture, "scanned"))

    let victim = try #require(node("victim", in: tree))
    #expect(tree.flags(of: victim) == [.directory, .readFailed])
    #expect(tree.children(of: victim).isEmpty)
}

/// `scanned/outer/middle/inner` ve taramanın dışında bir `elsewhere` klasörü.
/// `scanned/outer/middle/inner` and a folder `elsewhere` outside the scan.
private func movableFixture() throws -> FixtureTree {
    let fixture = try FixtureTree()
    try fixture.directory("elsewhere")
    try fixture.directory("scanned")
    try fixture.directory("scanned/outer")
    try fixture.directory("scanned/outer/middle")
    try fixture.directory("scanned/outer/middle/inner")
    try fixture.file("scanned/outer/middle/inner/file", size: 10)
    return fixture
}

@Test func aParentThatDotDotMissesIsFoundByName() throws {
    let fixture = try movableFixture()
    defer { fixture.remove() }
    var scanner = scanner()
    scanner.openDirectoryLimit = 1
    scanner.didList = { [root = fixture.root] name in
        // `middle/..` artık `outer` değildir / `middle/..` is no longer `outer`
        if name == "inner" {
            rename(root + "/scanned/outer/middle", root + "/elsewhere/middle")
        }
    }

    let tree = try scanner.scan(lease(fixture, "scanned"))

    let found = nodes(of: tree)
    #expect(found.count == 5)
    #expect(found.values.allSatisfy { tree.flags(of: $0).isDisjoint(with: .unreadable) })
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func aParentThatCannotBeReopenedIsMarked() throws {
    let fixture = try movableFixture()
    defer { fixture.remove() }
    var scanner = scanner()
    scanner.openDirectoryLimit = 1
    scanner.didList = { [root = fixture.root] name in
        if name == "inner" {
            rename(root + "/scanned/outer/middle", root + "/elsewhere/middle")
            rename(root + "/scanned/outer", root + "/elsewhere/outer")
        }
    }

    let tree = try scanner.scan(lease(fixture, "scanned"))

    let outer = try #require(node("outer", in: tree))
    #expect(tree.flags(of: outer) == [.directory, .readFailed])
    #expect(tree.sizes(of: tree.root).logical == 10)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func mountPointsAreNotCrossed() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("scanned")
    try fixture.directory("scanned/volume")
    try fixture.file("scanned/beside", size: 10)
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "scanned/volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.file("scanned/volume/inside", size: 100_000)

    let tree = try scanner().scan(lease(fixture, "scanned"))

    let volume = try #require(node("volume", in: tree))
    #expect(tree.flags(of: volume) == [.directory, .mountPoint])
    #expect(tree.children(of: volume).isEmpty)
    #expect(tree.sizes(of: tree.root).logical == 10)

    // Bağlı birimin kendisi taranabilir ve kimlikleri onun aygıtındadır
    // The mounted volume itself can be scanned, with identities on its own device
    let inside = try scanner().scan(lease(fixture, "scanned/volume"))
    let file = try #require(node("inside", in: inside))
    #expect(inside.sizes(of: file).logical == 100_000)
    #expect(inside.identity(of: file).device != tree.identity(of: tree.root).device)
}

/// FAT ayrılmış boyutu toplu çağrıda vermez; exFAT ve FAT klasörlerinin kendi blokları vardır.
/// FAT leaves the allocated size out of the bulk call; exFAT and FAT folders have own blocks.
@Test(arguments: ["ExFAT", "MS-DOS"])
func matchesFtsSizesOnOtherFileSystems(fileSystem: String) throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("volume")
    let image = try MountedImage(
        in: fixture, image: "image.dmg", mountPoint: "volume", fileSystem: fileSystem)
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.directory("volume/data")
    try fixture.directory("volume/data/folder")
    try fixture.directory("volume/data/empty-folder")
    try fixture.file("volume/data/folder/big", size: 100_000)
    try fixture.file("volume/data/folder/empty-file")

    let tree = try scanner().scan(lease(fixture, "volume/data"))

    let found = nodes(of: tree)
    let expected = try ftsEntries(of: fixture.path("volume/data"))
    #expect(found.count == expected.count)
    var allocated: UInt64 = 0
    var logical: UInt64 = 0
    for entry in expected {
        let node = try #require(found[entry.relativePath])
        #expect(tree.flags(of: node).isDisjoint(with: .unreadable))
        allocated += entry.allocated
        if !entry.isDirectory {
            logical += entry.logical
            #expect(tree.sizes(of: node).allocated == entry.allocated)
        }
    }
    #expect(tree.sizes(of: tree.root) == NodeSizes(allocated: allocated, logical: logical))
}

@Test func fixtureRemovesItsOwnFolder() throws {
    let fixture = try FixtureTree.standard()

    fixture.remove()

    #expect(!FileManager.default.fileExists(atPath: fixture.root))
}
