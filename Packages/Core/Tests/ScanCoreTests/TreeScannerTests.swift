import Darwin
import Foundation
import LeasedAccess
import Synchronization
import TestSupport
import Testing

@testable import ScanCore

private typealias Name = FixtureTree.Name

/// Ağacı, aynı klasörün `fts` görünümüyle öğe öğe ve toplamda karşılaştırır. Sabit bağlar
/// `fts` tarafında ayrıca tekilleştirilir: yolu ad ad, bayt olarak ilk gelen bağ tam boyutuyla,
/// ötekiler 0 beklenir.
/// Compares the tree with the `fts` view of the same folder, item by item and in total. Hard
/// links are reduced on the `fts` side on its own: the link whose path sorts first, name by name
/// as bytes, is expected at full size and the others at 0.
func expectSameAsFts(
    _ tree: some TreeReading, _ root: String, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let found = nodes(of: tree)
    let expected = try ftsEntries(of: root)
    #expect(found.count == expected.count, sourceLocation: sourceLocation)

    let counted = countedLinks(expected)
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
        let kind: NodeKind =
            switch entry.type {
            case S_IFDIR: .folder
            case S_IFREG: .file
            case S_IFLNK: .symbolicLink
            default: .other
            }
        #expect(identity.kind == kind, "\(path)", sourceLocation: sourceLocation)
        #expect(
            identity.dataLength == (entry.isDirectory ? 0 : entry.logical), "\(path)",
            sourceLocation: sourceLocation)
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
        if entry.isDirectory {
            allocated += entry.allocated
        } else {
            let isCounted = counted.contains(entry.relativePath)
            allocated += isCounted ? entry.allocated : 0
            logical += isCounted ? entry.logical : 0
            #expect(
                tree.sizes(of: node)
                    == NodeSizes(
                        allocated: isCounted ? entry.allocated : 0,
                        logical: isCounted ? entry.logical : 0),
                "\(path)", sourceLocation: sourceLocation)
        }
    }
    #expect(
        tree.sizes(of: tree.root) == NodeSizes(allocated: allocated, logical: logical),
        sourceLocation: sourceLocation)
}

/// Her dosyanın sayılması beklenen bağının yolu. `fts` kopyaları tanımaz: ortak ağaçtaki tek
/// kopya `nested/clone`'dur ve `big`'den sonra gelir.
/// The path of the link of each file to count. `fts` knows no copies: the only one of the shared
/// tree is `nested/clone`, which comes after `big`.
private func countedLinks(_ entries: [FtsEntry]) -> Set<[UInt8]> {
    struct File: Hashable {
        let device: Int32
        let inode: UInt64
    }
    var first: [File: [UInt8]] = [:]
    for entry in entries where !entry.isDirectory {
        let file = File(device: entry.device, inode: entry.inode)
        let names = entry.relativePath.split(separator: UInt8(ascii: "/"))
        if let other = first[file],
            !names.lexicographicallyPrecedes(
                other.split(separator: UInt8(ascii: "/")),
                by: { $0.lexicographicallyPrecedes($1) })
        {
            continue
        }
        first[file] = entry.relativePath
    }
    return Set(first.values).subtracting([Array("nested/clone".utf8)])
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
        #expect(tree.flags(of: folder) == [.directory, .permissionDenied, .sizeIsLowerBound])
        #expect(tree.children(of: folder).isEmpty)
    }
    #expect(tree.flags(of: tree.root) == [.directory, .sizeIsLowerBound])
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

/// Sahte denetim olmadan: bu iş parçacığında indirme açıkken tarama başlamaz.
/// Without a stand-in check: with downloads on for this thread, no scan starts.
@Test func theRealPolicyIsEnforced() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let scanner = scanner()
    let lease = lease(fixture)
    #expect(
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_ON) == 0)
    defer {
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT)
    }

    #expect(!DatalessPolicy.downloadsAreDisabled)
    #expect(throws: ScanError.downloadPolicyNotInEffect) {
        try scanner.scan(lease)
    }
}

@Test func aFullNameStoreStopsTheScanAndClosesEverything() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }
    var scanner = scanner()
    scanner.openDirectoryLimit = 2
    // Derin ağacın ortasında dolar / Fills up in the middle of the deep tree
    scanner.nameStoreLimit = 1_500

    #expect(throws: ScanError.treeTooLarge) {
        try scanner.scan(lease(fixture))
    }
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func aLeasedLinkIsResolvedOnce() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("target")
    try fixture.file("target/file", size: 10)
    try fixture.symbolicLink("link", to: "target")

    let tree = try scanner().scan(lease(fixture, "link"))

    #expect(tree.rootPath == fixture.path("target"))
    #expect(tree.name(of: tree.root) == "target")
    try expectSameAsFts(tree, fixture.path("target"))
}

@Test func aRootNameStartingWithACombiningMarkIsKept() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let name = "\u{0301}accent"
    try fixture.directory(name)

    let tree = try scanner().scan(lease(fixture, name))

    #expect(Array(tree.name(of: tree.root).utf8) == Array(name.utf8))
}

/// Sistemin salt okunur bir firmlink'i; ev klasörüne dokunmaz.
/// A read-only system firmlink; the home folder is not touched.
@Test func aFirmlinkTakesTheIdentityOfItsTarget() throws {
    let tree = try scanner().scan(
        .forTesting(directory: URL(filePath: "/usr/libexec", directoryHint: .isDirectory)))

    let cups = try #require(tree.children(of: tree.root).first { tree.name(of: $0) == "cups" })
    var status = stat()
    #expect(lstat("/usr/libexec/cups", &status) == 0)
    #expect(tree.flags(of: cups).isSuperset(of: [.directory, .firmlink]))
    #expect(tree.flags(of: cups).isDisjoint(with: [.mountPoint, .readFailed]))
    #expect(tree.identity(of: cups).inode == status.st_ino)
    #expect(tree.identity(of: cups).device == status.st_dev)
    #expect(!tree.children(of: cups).isEmpty)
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

    #expect(tree.flags(of: tree.root) == [.directory, .permissionDenied, .sizeIsLowerBound])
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
    #expect(tree.flags(of: victim) == [.directory, .readFailed, .sizeIsLowerBound])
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
    #expect(tree.flags(of: victim) == [.directory, .readFailed, .sizeIsLowerBound])
    #expect(tree.children(of: victim).isEmpty)
}

/// `scanned/outer` altında üç `middle-x/inner-x/file` dalı ve taramanın dışında `elsewhere`.
/// Three `middle-x/inner-x/file` branches under `scanned/outer`, and `elsewhere` outside.
private func branchingFixture() throws -> FixtureTree {
    let fixture = try FixtureTree()
    try fixture.directory("elsewhere")
    try fixture.directory("scanned")
    try fixture.directory("scanned/outer")
    for branch in ["a", "b", "c"] {
        try fixture.directory("scanned/outer/middle-\(branch)")
        try fixture.directory("scanned/outer/middle-\(branch)/inner-\(branch)")
        try fixture.file("scanned/outer/middle-\(branch)/inner-\(branch)/file", size: 10)
    }
    return fixture
}

/// İlk `inner-x` listelendiğinde, hangisiyse onun `middle-x` klasörüyle çağrılır.
/// Called once, when the first `inner-x` is listed, with the name of its `middle-x`.
private func atFirstInner(_ action: @escaping @Sendable (String) -> Void) -> TreeScanner {
    let done = Mutex(false)
    var scanner = scanner()
    // `..` yolu tek işçinin kendi yürüyüşüdür / The `..` path is one worker's own walk
    scanner.workers = 1
    scanner.openDirectoryLimit = 1
    scanner.didList = { name in
        let isFirst = done.withLock { done in
            guard !done, name.hasPrefix("inner-") else {
                return false
            }
            done = true
            return true
        }
        if isFirst {
            action("middle-" + name.suffix(1))
        }
    }
    return scanner
}

@Test func closedParentsAreReopenedForTheirOtherFolders() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    var level = [""]
    for depth in 0..<3 {
        level = level.flatMap { parent in
            (0..<3).map { parent + "f\(depth)\($0)/" }
        }
        for folder in level {
            try fixture.directory(String(folder.dropLast()))
            try fixture.file(folder + "file", size: 100 * (depth + 1))
        }
    }

    for (limit, workers) in [(1, 1), (2, 1), (1, 8), (64, 8)] {
        var scanner = scanner()
        scanner.openDirectoryLimit = limit
        scanner.workers = workers
        let tree = try scanner.scan(lease(fixture))

        try expectSameAsFts(tree, fixture.root)
        #expect(tree.flags(of: tree.root) == .directory)
        #expect(try fixture.openDescriptorCount() == 0)
    }
}

@Test func aParentThatDotDotMissesIsFoundByName() throws {
    let fixture = try branchingFixture()
    defer { fixture.remove() }
    let scanner = atFirstInner { [root = fixture.root] middle in
        // `middle-x/..` artık `outer` değildir / `middle-x/..` is no longer `outer`
        rename(root + "/scanned/outer/" + middle, root + "/elsewhere/" + middle)
    }

    let tree = try scanner.scan(lease(fixture, "scanned"))

    let found = nodes(of: tree)
    #expect(found.count == 11)
    #expect(found.values.allSatisfy { !tree.flags(of: $0).contains(.sizeIsLowerBound) })
    #expect(tree.sizes(of: tree.root).logical == 30)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func foldersSkippedUnderALostParentAreMarked() throws {
    let fixture = try branchingFixture()
    defer { fixture.remove() }
    let scanner = atFirstInner { [root = fixture.root] middle in
        rename(root + "/scanned/outer/" + middle, root + "/elsewhere/" + middle)
        rename(root + "/scanned/outer", root + "/elsewhere/outer")
    }

    let tree = try scanner.scan(lease(fixture, "scanned"))

    let outer = try #require(node("outer", in: tree))
    #expect(tree.flags(of: outer) == [.directory, .readFailed, .sizeIsLowerBound])
    let skipped = tree.children(of: outer).filter { tree.children(of: $0).isEmpty }
    #expect(skipped.count == 2)
    for folder in skipped {
        #expect(tree.flags(of: folder) == [.directory, .readFailed, .sizeIsLowerBound])
    }
    #expect(tree.sizes(of: tree.root).logical == 10)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func aLostParentWithNothingLeftIsNotMarked() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in ["elsewhere", "scanned", "scanned/outer", "scanned/outer/middle"] {
        try fixture.directory(folder)
    }
    try fixture.directory("scanned/outer/middle/inner")
    try fixture.file("scanned/outer/middle/inner/file", size: 10)
    var scanner = scanner()
    scanner.workers = 1
    scanner.openDirectoryLimit = 1
    scanner.didList = { [root = fixture.root] name in
        if name == "inner" {
            rename(root + "/scanned/outer/middle", root + "/elsewhere/middle")
            rename(root + "/scanned/outer", root + "/elsewhere/outer")
        }
    }

    let tree = try scanner.scan(lease(fixture, "scanned"))

    let found = nodes(of: tree)
    #expect(found.count == 5)
    #expect(found.values.allSatisfy { !tree.flags(of: $0).contains(.sizeIsLowerBound) })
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
    // Kimlik örtülen klasöründür, bağlı birimin değil
    // The identity is that of the covered folder, not of the mounted volume
    #expect(tree.identity(of: volume).device == tree.identity(of: tree.root).device)
    #expect(tree.children(of: volume).isEmpty)
    #expect(tree.sizes(of: tree.root).logical == 10)

    // Bağlı birimin kendisi taranabilir ve kimlikleri onun aygıtındadır
    // The mounted volume itself can be scanned, with identities on its own device
    let inside = try scanner().scan(lease(fixture, "scanned/volume"))
    let file = try #require(node("inside", in: inside))
    #expect(inside.sizes(of: file).logical == 100_000)
    #expect(inside.identity(of: file).device != tree.identity(of: tree.root).device)
}

/// Atlanan ExFAT durumları sınama çıktısında görünsün
/// Makes the ExFAT cases that are left out show in the test output
@Test(
    .enabled(
        if: MountedImage.canMount("ExFAT"),
        "ExFAT cannot be mounted here without rights: its cases are left out"))
func exFATCasesAreRun() {}

/// FAT ayrılmış boyutu toplu çağrıda vermez; exFAT ve FAT klasörlerinin kendi blokları vardır.
/// HFS+ klasörlerin bağ sayısını da verir.
/// FAT leaves the allocated size out of the bulk call; exFAT and FAT folders have own blocks.
/// HFS+ also gives a link count for folders.
@Test(arguments: ["ExFAT", "MS-DOS", "HFS+"].filter(MountedImage.canMount))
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
        // HFS+'ta sıradan klasörün bağ sayısı 1'dir / An ordinary folder on HFS+ has one link
        #expect(tree.flags(of: node).isDisjoint(with: [.unreadable, .hardLink]))
        allocated += entry.allocated
        if !entry.isDirectory {
            logical += entry.logical
            #expect(tree.sizes(of: node).allocated == entry.allocated)
        }
    }
    #expect(tree.sizes(of: tree.root) == NodeSizes(allocated: allocated, logical: logical))
    // Boş dosyanın burada kalıcı numarası yoktur; yine de "değişti" sayılmaz
    // An empty file has no persistent number here; it must still not count as changed
    let empty = try #require(node("folder/empty-file", in: tree))
    let freed = try scanner().freedSpaceLowerBound(
        of: empty, in: tree, lease: lease(fixture, "volume/data"))
    #expect(freed == 0)
    // Klon ve anlık görüntü tutamayan dosya sisteminde dosyaların tamamı boşalır; klasörlerin
    // kendi blokları alt sınıra katılmaz. macOS burada `._` yan dosyaları da yazar.
    // On a file system without clones and snapshots files are freed in full; the own blocks of
    // folders are left out of the lower bound. macOS also writes `._` sidecar files here.
    sync()
    func freedSpace(_ path: String) throws -> UInt64 {
        let item = try #require(node(path, in: tree), "\(path)")
        return try scanner().freedSpaceLowerBound(
            of: item, in: tree, lease: lease(fixture, "volume/data"))
    }
    let folder = try #require(node("folder", in: tree))
    let files = tree.children(of: folder).reduce(0) { $0 + tree.sizes(of: $1).allocated }
    #expect(files >= 100_000)
    #expect(try freedSpace("folder") == files)
    let big = try #require(node("folder/big", in: tree))
    #expect(try freedSpace("folder/big") == tree.sizes(of: big).allocated)
}

@Test func fixtureRemovesItsOwnFolder() throws {
    let fixture = try FixtureTree.standard()

    fixture.remove()

    #expect(!FileManager.default.fileExists(atPath: fixture.root))
}
