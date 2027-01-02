import Darwin
import Foundation
import LeasedAccess
import TestSupport
import Testing

@testable import ScanCore

private let copy: NodeFlags = [.mayShareBlocks, .countedElsewhere, .countedAsCopy]

private struct Seen {
    let tree: ScanTree

    func item(_ path: String) throws -> NodeID {
        try #require(node(path, in: tree), "\(path)")
    }
    func allocated(_ path: String) throws -> UInt64 { tree.sizes(of: try item(path)).allocated }
    func flags(_ path: String) throws -> NodeFlags { tree.flags(of: try item(path)) }
    var total: NodeSizes { tree.sizes(of: tree.root) }
}

private func scan(_ fixture: FixtureTree, _ relative: String = "") throws -> Seen {
    sync()
    return Seen(tree: try scanner().scan(lease(fixture, relative)))
}

private func fixture(_ folders: [String]) throws -> FixtureTree {
    let fixture = try FixtureTree()
    for folder in folders {
        try fixture.directory(folder)
    }
    return fixture
}

@Test func copiesCountOnceAtTheFirstPath() throws {
    let files = try fixture(["b", "a", "a/deeper", "c"])
    defer { files.remove() }
    try files.file("c/original", size: 1_000_000)
    for path in ["b/copy", "a/deeper/copy", "z-copy"] {
        try files.clone(path, of: "c/original")
    }

    let seen = try scan(files)

    let one = try seen.allocated("a/deeper/copy")
    #expect(one >= 1_000_000)
    #expect(try seen.flags("a/deeper/copy") == .mayShareBlocks)
    for path in ["b/copy", "c/original", "z-copy"] {
        #expect(try seen.tree.sizes(of: seen.item(path)) == NodeSizes(allocated: 0, logical: 0))
        #expect(try seen.flags(path) == copy, "\(path)")
        // Gerçek uzunluk ve boyut düğümde kalır / The real length and size stay on the node
        #expect(try seen.tree.identity(of: seen.item(path)).dataLength == 1_000_000)
        #expect(try seen.tree.storedSizes(of: seen.item(path)).allocated == one)
    }
    #expect(try seen.allocated("a") == one)
    #expect(try seen.allocated("b") == 0)
    #expect(seen.total == NodeSizes(allocated: one, logical: 1_000_000))
}

/// Yüz kopya yaklaşık bir kopya kadar sayılır, yüz katı değil
/// A hundred copies count about as one, not a hundred times
@Test func manyCopiesOfAFolderCountAsOne() throws {
    let files = try fixture(["app", "app/code", "app/data", "copies"])
    defer { files.remove() }
    try files.file("app/code/binary", size: 600_000)
    try files.file("app/data/table", size: 300_000)
    try files.file("app/data/note", size: 5_000)
    let one = try scan(files, "app").total
    for number in 0..<100 {
        try files.clone("copies/\(number)", of: "app")
    }

    let seen = try scan(files)

    #expect(seen.total == one)
    // İlk yol `app`'tir / `app` is the first path
    #expect(try seen.allocated("app") == one.allocated)
    #expect(try seen.allocated("copies") == 0)
    #expect(try seen.flags("copies/42/code/binary") == copy)
    #expect(try seen.tree.namesCountedOnce(with: seen.item("app/code/binary"))?.count == 101)
}

/// Kopya taramanın dışındaysa önemi yoktur / A copy outside the scan does not matter
@Test func onlyWhatTheScanSawCounts() throws {
    let files = try fixture(["inside", "outside"])
    defer { files.remove() }
    try files.file("outside/original", size: 500_000)
    try files.clone("inside/copy", of: "outside/original")

    let seen = try scan(files, "inside")

    #expect(try seen.allocated("copy") >= 500_000)
    #expect(try seen.flags("copy") == .mayShareBlocks)
    #expect(try seen.tree.namesCountedOnce(with: seen.item("copy")) == nil)
}

@Test func aPartlyChangedCopyCountsInFull() throws {
    let files = try fixture([])
    defer { files.remove() }
    try files.file("a", size: 1_000_000)
    try files.clone("b", of: "a")
    try files.clone("c", of: "a")
    try files.overwrite("b", count: 10_000)

    let seen = try scan(files)

    let one = try seen.allocated("a")
    #expect(try seen.allocated("b") == one)
    #expect(try seen.flags("b") == .mayShareBlocks)
    #expect(try seen.allocated("c") == 0)
    #expect(try seen.flags("c") == copy)
    #expect(seen.total.allocated == 2 * one)
}

/// Her dosya bir kez: sabit bağ ne iki kez sayılır ne de düşer
/// Each file once: a hard link is neither counted twice nor dropped twice
@Test func aCopyWithHardLinksCountsOnce() throws {
    let files = try fixture(["first", "second", "third"])
    defer { files.remove() }
    // Sayılan dosyanın bağı ve kopyanın bağı / A link of the counted file and one of a copy
    try files.file("first/original", size: 700_000)
    try files.hardLink("third/original-link", to: "first/original")
    try files.clone("second/copy", of: "first/original")
    try files.hardLink("third/copy-link", to: "second/copy")

    let seen = try scan(files)

    let one = try seen.allocated("first/original")
    #expect(seen.total.allocated == one)
    #expect(try seen.flags("first/original") == [.mayShareBlocks, .hardLink])
    #expect(try seen.flags("second/copy") == copy.union(.hardLink))
    for path in ["third/copy-link", "third/original-link"] {
        #expect(
            try seen.flags(path) == [.mayShareBlocks, .hardLink, .countedElsewhere], "\(path)")
    }
    #expect(
        try seen.tree.namesCountedOnce(with: seen.item("third/copy-link"))?.map {
            seen.tree.path(of: $0)
        }
            == ["first/original", "second/copy", "third/copy-link", "third/original-link"].map {
                files.path($0)
            })
}

/// Klon kimliği yalnızca kendi biriminde bir şey söyler / A clone id means nothing elsewhere
@Test func theSameCloneIDOnTwoDevicesIsNoCopy() throws {
    func file(_ device: Int32, _ inode: UInt64, cloneID: UInt64) -> NewNode {
        NewNode(
            sizes: NodeSizes(allocated: 4096, logical: 100), flags: .mayShareBlocks,
            device: device, inode: inode, cloneID: cloneID)
    }
    var builder = try ScanTreeBuilder(
        rootPath: "/made-up", rootName: Array("made-up".utf8),
        root: NewNode(flags: .directory, device: 1, inode: 1))
    let one = try builder.append(file(1, 10, cloneID: 7), name: Array("one".utf8), to: 0)
    let other = try builder.append(file(2, 10, cloneID: 7), name: Array("other".utf8), to: 0)
    try builder.append(file(1, 11, cloneID: 7), name: Array("pair".utf8), to: 0)
    // Aynı dosyanın iki kez görülmesi kopya değildir / The same file seen twice is no copy
    let twice = try builder.append(file(1, 12, cloneID: 8), name: Array("twice".utf8), to: 0)
    try builder.append(file(1, 12, cloneID: 8), name: Array("twice too".utf8), to: 0)

    let tree = builder.finish()

    #expect(tree.sizes(of: tree.root).allocated == 4 * 4096)
    #expect(tree.namesCountedOnce(with: NodeID(index: one))?.count == 2)
    #expect(tree.namesCountedOnce(with: NodeID(index: other)) == nil)
    #expect(tree.namesCountedOnce(with: NodeID(index: twice)) == nil)
}

/// Kaynak çatalı sonradan yazılan kopya kimliğini korur ama büyür: tam sayılır
/// A copy whose resource fork was written later keeps the id but grows: it counts in full
@Test func aCopyThatGrewByAForkCountsInFull() throws {
    let files = try fixture([])
    defer { files.remove() }
    try files.file("a", size: 1_000_000)
    try files.clone("b", of: "a")
    try files.clone("c", of: "a")
    try files.resourceFork("b", size: 3_000_000)

    let seen = try scan(files)

    let one = try seen.allocated("a")
    #expect(try seen.allocated("b") >= one + 3_000_000)
    #expect(try seen.flags("b") == .mayShareBlocks)
    #expect(try seen.flags("c") == copy)
    #expect(try seen.total.allocated == one + seen.allocated("b"))
}

/// Taramanın ortasındaki değişiklikler, kurulmuş düğümlerle: bir dosya iki kez görülür ya da
/// sayılan bağı klonlanmadan önce listelenir
/// Changes in the middle of a scan, with made nodes: a file is seen twice, or its counted link
/// is listed before the file was cloned
@Test func changesDuringAScanDoNotCountACopyTwice() throws {
    func file(_ inode: UInt64, cloneID: UInt64, links: UInt32 = 1) -> NewNode {
        NewNode(
            sizes: NodeSizes(allocated: 4096, logical: 100),
            flags: cloneID == 0 ? [] : .mayShareBlocks, device: 1, inode: inode,
            linkCount: links, cloneID: cloneID)
    }
    func tree(_ files: [(String, NewNode)]) throws -> ScanTree {
        var builder = try ScanTreeBuilder(
            rootPath: "/made-up", rootName: Array("made-up".utf8),
            root: NewNode(flags: .directory, device: 1, inode: 1))
        for (name, node) in files {
            try builder.append(node, name: Array(name.utf8), to: 0)
        }
        return builder.finish()
    }

    // `a` taşınıp `z` adıyla yeniden görüldü / `a` moved and was seen again as `z`
    let seenTwice = try tree([
        ("a", file(12, cloneID: 7)), ("m", file(11, cloneID: 7)), ("z", file(12, cloneID: 7)),
    ])
    #expect(seenTwice.sizes(of: seenTwice.root).allocated == 4096)

    let linkedFirst = try tree([
        ("a", file(20, cloneID: 0, links: 2)), ("b", file(20, cloneID: 9, links: 2)),
        ("c", file(21, cloneID: 9)),
    ])
    #expect(linkedFirst.sizes(of: linkedFirst.root).allocated == 4096)
}

/// Yol sırası ad addır: `a/z`, `a-b`'den öncedir / Path order is name by name
@Test func pathsCompareNameByName() throws {
    let files = try fixture(["a", "a-b"])
    defer { files.remove() }
    try files.file("a-b/original", size: 100_000)
    try files.clone("a/z", of: "a-b/original")

    let seen = try scan(files)

    #expect(try seen.flags("a/z") == .mayShareBlocks)
    #expect(try seen.flags("a-b/original") == copy)
}
