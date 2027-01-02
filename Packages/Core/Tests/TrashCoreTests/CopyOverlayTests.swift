import Darwin
import Foundation
import LeasedAccess
import ScanCore
import TestSupport
import Testing

@testable import ScanCore
@testable import TrashCore

private struct Shown: Equatable {
    var sizes: NodeSizes
    var flags: NodeFlags
}

private func shown(_ tree: any TreeReading) -> [String: Shown] {
    var result: [String: Shown] = [:]
    var pending = [tree.root]
    while let node = pending.popLast() {
        result[tree.path(of: node)] = Shown(
            sizes: tree.sizes(of: node), flags: tree.flags(of: node))
        pending += tree.children(of: node)
    }
    return result
}

private func scan(_ fixture: FixtureTree) throws -> ScanTree {
    DatalessPolicy.disableDownloads()
    sync()
    return try TreeScanner().scan(
        .forTesting(
            directory: URL(filePath: fixture.path("scanned"), directoryHint: .isDirectory)))
}

private func node(_ path: String, in tree: some TreeReading) throws -> NodeID {
    var current = tree.root
    for name in path.split(separator: "/") {
        current = try #require(
            tree.children(of: current).first { tree.name(of: $0) == name }, "\(path)")
    }
    return current
}

/// Dört klasörde aynı blokları paylaşan kopyalar, birinin de sabit bağı
/// Copies that share their blocks in four folders, one of them with a hard link
private func copies() throws -> FixtureTree {
    let fixture = try FixtureTree()
    for folder in ["scanned", "scanned/a", "scanned/b", "scanned/c", "scanned/d", "moved"] {
        try fixture.directory(folder)
    }
    try fixture.file("scanned/a/file", size: 1_000_000)
    try fixture.clone("scanned/b/file", of: "scanned/a/file")
    try fixture.clone("scanned/c/file", of: "scanned/a/file")
    try fixture.clone("scanned/d/file", of: "scanned/a/file")
    try fixture.hardLink("scanned/c/link", to: "scanned/b/file")
    return fixture
}

/// Öğeleri taramanın dışına taşır ve katmanı yeni taramayla karşılaştırır. Sayılan kopya her
/// adımda taşınanlar arasındadır ya da değildir.
/// Moves the items out of the scan and compares the overlay with a new scan.
private func expectLikeANewScan(_ steps: [[String]]) throws {
    let fixture = try copies()
    defer { fixture.remove() }
    let tree = try scan(fixture)
    let one = tree.sizes(of: try node("a/file", in: tree)).allocated
    var overlay = TreeOverlay(tree)
    var moved = 0
    for paths in steps {
        overlay.remove(try paths.map { try node($0, in: overlay) })
        for path in paths {
            moved += 1
            try #require(
                rename(fixture.path("scanned/" + path), fixture.path("moved/\(moved)")) == 0)
        }
        let again = try scan(fixture)
        #expect(shown(overlay) == shown(again), "\(steps) at \(paths)")
        let total = overlay.sizes(of: overlay.root).allocated
        #expect(total == 0 || total == one, "\(steps) at \(paths)")
    }
}

@Test func theSizePassesToTheNextCopy() throws {
    // Her seferinde sayılan gider / The counted one leaves each time
    try expectLikeANewScan([["a/file"], ["b/file"], ["c/file"], ["c/link"], ["d/file"]])
    // Klasörüyle birlikte / With its folder
    try expectLikeANewScan([["a"], ["b"], ["c"], ["d"]])
}

@Test func aCopyThatWasNotCountedCanLeave() throws {
    // Bağın öteki adı artık kopyayı temsil eder / The other name of the link now stands for it
    try expectLikeANewScan([["b/file"], ["d"], ["a/file"]])
    try expectLikeANewScan([["c", "d"], ["a", "b"]])
}

@Test func aFolderWithAllCopiesLeavesNothingBehind() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in ["scanned", "scanned/all", "scanned/all/a", "scanned/rest"] {
        try fixture.directory(folder)
    }
    try fixture.file("scanned/all/a/file", size: 1_000_000)
    try fixture.clone("scanned/all/copy", of: "scanned/all/a/file")
    try fixture.clone("scanned/all/another", of: "scanned/all/a/file")
    try fixture.file("scanned/rest/plain", size: 100_000)
    let tree = try scan(fixture)
    let scanner = TreeScanner()
    let lease = AccessLease.forTesting(
        directory: URL(filePath: fixture.path("scanned"), directoryHint: .isDirectory))
    let all = try node("all", in: tree)

    // Hepsi gitse de alt sınır 0'dır: paylaşılan kopyaların özel boyutu yoktur
    // Even with all of them the lower bound is 0: shared copies have no private size
    #expect(try scanner.freedSpaceLowerBound(of: all, in: tree, lease: lease) == 0)
    #expect(tree.sizes(of: all).allocated < 2_000_000)

    var overlay = TreeOverlay(tree)
    overlay.remove([all])

    #expect(overlay.sizes(of: overlay.root) == tree.sizes(of: try node("rest", in: tree)))
}

/// Taramanın ortasında iki adla görülen dosya, kurulmuş düğümlerle: bir kez sayılır ve sayılan
/// gidince de iki adı kopya kalır
/// A file seen under two names in the middle of a scan, with made nodes: it counts once, and
/// both names stay copies when the counted one leaves
@Test func aFileSeenTwiceStaysACopyInTheOverlay() throws {
    var builder = try ScanTreeBuilder(
        rootPath: "/made-up", rootName: Array("made-up".utf8),
        root: NewNode(flags: .directory, device: 1, inode: 1))
    var added: [NodeID] = []
    for (name, inode) in [("a", 11), ("b", 13), ("m", 12), ("z", 12)] {
        let file = NewNode(
            sizes: NodeSizes(allocated: 4096, logical: 100), flags: .mayShareBlocks, device: 1,
            inode: UInt64(inode), cloneID: 7)
        added.append(NodeID(index: try builder.append(file, name: Array(name.utf8), to: 0)))
    }
    var overlay = TreeOverlay(builder.finish())

    overlay.remove([added[0]])

    #expect(overlay.sizes(of: overlay.root).allocated == 4096)
    for node in [added[2], added[3]] {
        #expect(overlay.flags(of: node).contains(.countedAsCopy))
    }
    overlay.remove([added[2]])
    #expect(overlay.flags(of: added[3]).contains(.countedAsCopy))
    #expect(overlay.sizes(of: overlay.root).allocated == 4096)
}
