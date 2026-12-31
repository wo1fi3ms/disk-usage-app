import Darwin
import Foundation
import ScanCore
import TestSupport
import Testing

@testable import TrashCore

private struct Shown: Equatable {
    var sizes: NodeSizes
    var flags: NodeFlags
}

/// Yola göre görünen her şey / Everything that is shown, by path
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

private func scan(_ tree: FixtureTree, _ relative: String) throws -> Session {
    try Session(tree, relative, environment: environment(home: tree.path("home")))
}

extension TrashServiceTests {
    @Test func theOverlayEqualsANewScanAfterRealMoves() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for folder in ["a", "a/deep", "b", "c", "c/holder", "c/holder/closed"] {
            try fixture.directory(folder)
        }
        func link(_ new: String, to old: String) throws {
            try fixture.tree.hardLink(fixture.work + "/" + new, to: fixture.work + "/" + old)
        }
        // Sayılan bağ taşınanda, ötekiler dışarıda / The counted link moves, others stay
        try fixture.file("a/deep/one", size: 100_000)
        try link("a/z", to: "a/deep/one")
        try link("b/two", to: "a/deep/one")
        try link("c/three", to: "a/deep/one")
        // Bütün bağları taşınanda / All links move
        try fixture.file("a/inside", size: 50_000)
        try link("a/deep/inside", to: "a/inside")
        // Sayılan bağ dışarıda kalan / The counted link stays
        try fixture.file("b/first", size: 30_000)
        try link("c/second", to: "b/first")
        try fixture.file("c/plain", size: 20_000)
        try #require(chmod(fixture.path("c/holder/closed"), 0) == 0)

        let session = try fixture.session()
        var overlay = TreeOverlay(session.scanned)
        #expect(shown(overlay) == shown(session.scanned))
        for paths in [["a"], ["b/first", "c/holder"], ["b/two"]] {
            let items = try paths.map { try #require(try session.review($0).confirmed()) }
            let report = session.service.move(items, lease: session.lease)
            // Başarısız olursa nedeni yazılsın / A failure is to say why
            #expect(
                report.movedNodes.count == paths.count,
                "\(report.entries.map { "\($0.path): \($0.outcome)" })")
            overlay.remove(report.movedNodes)
            let again = try fixture.session().scanned
            #expect(shown(overlay) == shown(again), "after \(paths)")
        }
        #expect(overlay.sizes(of: overlay.root).allocated >= 150_000)
        #expect(!overlay.flags(of: overlay.root).contains(.sizeIsLowerBound))
    }
}

/// Öğeler taranan yerin dışına `rename` ile alınır: Çöp Sepeti'ni kapsamayan taramanın aynısı
/// Items leave the scanned folder by `rename`, which is the same as a Trash outside the scan
@Test(arguments: 0..<12)
func theOverlayEqualsANewScanOfARandomTree(seed: Int) throws {
    var state = UInt64(seed + 1) &* 0x9E37_79B9_7F4A_7C15
    func random(_ limit: Int) -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state % UInt64(limit))
    }
    let tree = try FixtureTree()
    defer { tree.remove() }
    try tree.directory("scanned")
    try tree.directory("away")
    var folders = ["scanned"]
    var files: [String] = []
    for number in 0..<60 {
        let path = folders[random(folders.count)] + "/n\(random(1_000))-\(number)"
        switch random(12) {
        // Kopyalar bağlarla karışır / Copies mix with links
        case 10..<12 where !files.isEmpty:
            try tree.clone(path, of: files[random(files.count)])
            files.append(path)
        case 0..<3:
            try tree.directory(path)
            folders.append(path)
        case 3..<7 where !files.isEmpty:
            try tree.hardLink(path, to: files[random(files.count)])
            files.append(path)
        default:
            try tree.file(path, size: random(40_000))
            files.append(path)
        }
    }
    var closed: [String] = []
    for folder in folders.dropFirst() where random(6) == 0 {
        closed.append(folder)
    }
    for folder in closed.reversed() {
        try tree.restrict(folder, mode: 0)
    }
    let session = try scan(tree, "scanned")
    var overlay = TreeOverlay(session.scanned)
    var moved = 0
    for step in 0..<4 {
        var batch: [NodeID] = []
        for _ in 0..<2 {
            let all = shown(overlay).keys.filter { $0 != overlay.rootPath }.sorted()
            guard !all.isEmpty else {
                break
            }
            let path = all[random(all.count)]
            let node = try session.node(String(path.dropFirst(overlay.rootPath.count)))
            // İkincisi birincinin içinde olabilir; kapalı klasörün içi ve kendisi taşınamaz
            // The second may be inside the first; a closed folder cannot be moved, nor what is
            // in it
            if rename(overlay.path(of: node), tree.path("away/\(step)-\(batch.count)")) == 0 {
                batch.append(node)
                moved += 1
            }
        }
        overlay.remove(batch)
        #expect(shown(overlay) == shown(try scan(tree, "scanned").scanned), "step \(step)")
    }
    #expect(moved > 0)
    // Kapalı klasörler taşınmış olabilir; temizlik için açılır
    // Closed folders may have moved; they are opened for the clean-up
    for entry in FileManager.default.enumerator(atPath: tree.root)?.compactMap({ $0 as? String })
        ?? []
    {
        chmod(tree.path(entry), 0o700)
    }
}

@Test func theRootAndRemovedNodesAreSkipped() throws {
    let tree = try FixtureTree()
    defer { tree.remove() }
    try tree.directory("scanned")
    try tree.directory("scanned/folder")
    try tree.file("scanned/folder/file", size: 10_000)
    let session = try scan(tree, "scanned")
    let folder = try session.node("folder")
    let file = try session.node("folder/file")
    var overlay = TreeOverlay(session.scanned)
    overlay.remove([overlay.root])
    #expect(shown(overlay) == shown(session.scanned))
    overlay.remove([folder, file, folder])
    #expect(!overlay.contains(folder))
    #expect(!overlay.contains(file))
    #expect(overlay.children(of: overlay.root).isEmpty)
    #expect(overlay.sizes(of: overlay.root) == NodeSizes(allocated: 0, logical: 0))
    #expect(overlay.identity(of: file) == session.scanned.identity(of: file))
    #expect(overlay.volumeID(of: file) != nil)
    #expect(overlay.volumeID(of: file) == session.scanned.volumeID(of: file))
}
