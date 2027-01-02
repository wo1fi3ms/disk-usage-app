import Darwin
import Foundation
import LeasedAccess
import Synchronization
import TestSupport
import Testing

@testable import ScanCore

private func sizes(_ path: String, in tree: ScanTree) throws -> NodeSizes {
    tree.sizes(of: try #require(node(path, in: tree), "\(path)"))
}

private func flags(_ path: String, in tree: ScanTree) throws -> NodeFlags {
    tree.flags(of: try #require(node(path, in: tree), "\(path)"))
}

/// Ağacın karşılaştırılabilir görünümü: yol başına boyutlar ve bayraklar
/// A comparable view of a tree: sizes and flags per path
private func summary(of tree: ScanTree) -> [[UInt8]: String] {
    nodes(of: tree).mapValues { node in
        let sizes = tree.sizes(of: node)
        return "\(sizes.allocated) \(sizes.logical) \(tree.flags(of: node).rawValue)"
    }
}

// MARK: Sabit bağlar / Hard links

private func linkedFixture() throws -> FixtureTree {
    let fixture = try FixtureTree()
    for folder in ["scanned", "scanned/b", "scanned/a", "scanned/a/deeper", "outside"] {
        try fixture.directory(folder)
    }
    try fixture.file("scanned/b/original", size: 100_000)
    try fixture.hardLink("scanned/z-link", to: "scanned/b/original")
    try fixture.hardLink("scanned/a/deeper/link", to: "scanned/b/original")
    try fixture.file("outside/file", size: 40_000)
    try fixture.hardLink("scanned/from-outside", to: "outside/file")
    return fixture
}

@Test func aHardLinkedFileIsCountedOnceAtTheFirstPath() throws {
    let fixture = try linkedFixture()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture, "scanned"))

    let counted = try sizes("a/deeper/link", in: tree)
    #expect(counted.logical == 100_000)
    #expect(counted.allocated >= 100_000)
    #expect(try flags("a/deeper/link", in: tree) == .hardLink)
    for path in ["b/original", "z-link"] {
        #expect(try sizes(path, in: tree) == NodeSizes(allocated: 0, logical: 0), "\(path)")
        #expect(try flags(path, in: tree) == [.hardLink, .countedElsewhere], "\(path)")
        // Kimlik gerçek uzunluğu korur / The identity keeps the real length
        let other = try #require(node(path, in: tree))
        #expect(tree.identity(of: other).dataLength == 100_000, "\(path)")
    }
    #expect(try sizes("a", in: tree) == counted)
    #expect(try sizes("b", in: tree) == NodeSizes(allocated: 0, logical: 0))
    #expect(tree.sizes(of: tree.root).logical == 140_000)
}

@Test func theHardLinkGroupGivesWhatPassesOnToTheNextLink() throws {
    let fixture = try linkedFixture()
    defer { fixture.remove() }

    let tree = try scanner().scan(lease(fixture, "scanned"))

    let last = try #require(node("z-link", in: tree))
    let group = try #require(tree.namesCountedOnce(with: last))
    #expect(
        group.map { tree.path(of: $0) }
            == ["a/deeper/link", "b/original", "z-link"].map { fixture.path("scanned/" + $0) })
    #expect(tree.storedSizes(of: last) == (try sizes("a/deeper/link", in: tree)))

    // Öteki bağı taramanın dışında olan dosya: burada sayılır, grubu tek üyelidir
    // A file whose other link is outside the scan: counted here, a group of one
    let outside = try #require(node("from-outside", in: tree))
    #expect(tree.flags(of: outside) == .hardLink)
    #expect(tree.sizes(of: outside).logical == 40_000)
    #expect(tree.namesCountedOnce(with: outside) == [outside])
    #expect(tree.namesCountedOnce(with: tree.root) == nil)
}

/// Aynı ağaç, girdiler hangi sırayla listelenirse listelensin aynı bağı sayar. `a.b` adı `a`
/// klasörünün içindekilerden sonra gelir: yollar ad ad karşılaştırılır.
/// The same link is counted whatever order the entries are listed in. `a.b` sorts after what is
/// in the folder `a`: paths compare name by name.
@Test func theCountedLinkDoesNotDependOnTheListingOrder() throws {
    var file = NewNode(sizes: NodeSizes(allocated: 8, logical: 5), device: 1)
    file.inode = 9
    file.linkCount = 2
    for isReversed in [false, true] {
        var builder = try ScanTreeBuilder(
            rootPath: "/", rootName: Array("/".utf8),
            root: NewNode(flags: .directory, device: 1))
        // Bir klasörün çocukları art arda eklenir / The children of a folder go in back to back
        var folder: UInt32 = 0
        for name in isReversed ? ["a.b", "a"] : ["a", "a.b"] {
            if name == "a" {
                folder = try builder.append(
                    NewNode(flags: .directory, device: 1), name: Array(name.utf8), to: 0)
            } else {
                try builder.append(file, name: Array(name.utf8), to: 0)
            }
        }
        try builder.append(file, name: Array("x".utf8), to: folder)
        let tree = builder.finish()

        #expect(try sizes("a/x", in: tree) == NodeSizes(allocated: 8, logical: 5))
        #expect(try sizes("a.b", in: tree) == NodeSizes(allocated: 0, logical: 0))
        #expect(tree.sizes(of: tree.root) == NodeSizes(allocated: 8, logical: 5))
    }
}

@Test func repeatedScansGiveTheSameResult() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }

    let first = try scanner().scan(lease(fixture))
    for _ in 0..<3 {
        #expect(summary(of: try scanner().scan(lease(fixture))) == summary(of: first))
    }
    // Kaynağı `big` ilk sırada; öteki iki bağ 0 / `big` sorts first; its two links show 0
    #expect(try sizes("big", in: first).logical == 100_000)
    #expect(try sizes("hard-link", in: first).logical == 0)
    #expect(try sizes("nested/hard-link", in: first).logical == 0)
}

/// Klasör sabit bağını yalnızca HFS+ tutar ve sıradan bir süreç oluşturamaz; klasörler aynı
/// kimlik ve birden çok bağ sayısıyla testte verilir. Yolu ilk sırada olan `a/inner`'dır ve
/// ötekilerden bir düzey derindedir.
/// Only HFS+ holds hard links to folders and an ordinary process cannot make one; the test gives
/// folders one identity and a link count above one. `a/inner` sorts first and is one level
/// deeper than the others.
private func linkedFolders() throws -> (FixtureTree, TreeScanner) {
    let fixture = try FixtureTree()
    let others = ["b", "c", "d", "e"]
    for folder in ["holder", "holder/a", "holder/a/inner"] + others.map({ "holder/" + $0 }) {
        try fixture.directory(folder)
    }
    for folder in ["a/inner"] + others {
        try fixture.file("holder/" + folder + "/inside", size: 100_000)
    }
    try fixture.file("holder/plain", size: 20_000)
    sync()
    var status = stat()
    #expect(lstat(fixture.path("holder/a/inner"), &status) == 0)
    let firstInode = status.st_ino
    var scanner = scanner()
    scanner.adjustEntry = { name, entry in
        if name == "inner" || others.contains(name) {
            entry.folderLinkCount = 5
        }
        if others.contains(name) {
            entry.inode = firstInode
        }
    }
    return (fixture, scanner)
}

@Test func aFolderWithHardLinksIsEnteredByItsFirstPathOnly() throws {
    let (fixture, scanner) = try linkedFolders()
    defer { fixture.remove() }

    let tree = try scanner.scan(lease(fixture))

    #expect(try flags("holder/a/inner", in: tree) == [.directory, .hardLink])
    for other in ["b", "c", "d", "e"] {
        let path = "holder/" + other
        #expect(
            try flags(path, in: tree) == [.directory, .hardLink, .countedElsewhere], "\(path)")
        #expect(node(path + "/inside", in: tree) == nil, "\(path)")
        #expect(tree.namesCountedOnce(with: try #require(node(path, in: tree))) == nil)
    }
    #expect(tree.sizes(of: tree.root).logical == 120_000)

    func freed(_ path: String) throws -> UInt64 {
        let item = try #require(node(path, in: tree), "\(path)")
        return try scanner.freedSpaceLowerBound(of: item, in: tree, lease: lease(fixture))
    }
    #expect(try freed("holder/a/inner") == 0)
    #expect(try freed("holder/b") == 0)
    // Öteki yol içeriği tutar: yalnızca düz dosya / The other path keeps it: the plain file only
    #expect(try freed("holder") == (try sizes("holder/plain", in: tree).allocated))
    #expect(try fixture.openDescriptorCount() == 0)
}

/// Açılamayan ilk yol klasörü tutmaz: sıradaki yol denenir
/// A first path that cannot be opened does not hold the folder: the next one is tried
@Test func aLinkedFolderThatCannotBeOpenedIsNotCountedElsewhere() throws {
    let (fixture, scanner) = try linkedFolders()
    defer { fixture.remove() }
    try fixture.restrict("holder/a/inner", mode: 0o000)

    let tree = try scanner.scan(lease(fixture))

    #expect(try flags("holder/a/inner", in: tree).contains(.permissionDenied))
    // Vekilin numarası gerçek klasörünki değil; açılır ve "okunamadı" olur
    // The stand-in number is not that of the real folder: it is tried and fails as unread
    let next = try flags("holder/b", in: tree)
    #expect(next.contains(.readFailed))
    #expect(next.isDisjoint(with: .countedElsewhere))
    #expect(try fixture.openDescriptorCount() == 0)
}

// MARK: Klonlar ve boşalacak alan / Clones and freed space

private func cloneFixture() throws -> FixtureTree {
    let fixture = try FixtureTree()
    for folder in ["both", "one", "changed", "plain", "links", "half", "other-half"] {
        try fixture.directory(folder)
    }
    try fixture.file("both/original", size: 1_000_000)
    try fixture.clone("both/copy", of: "both/original")
    try fixture.clone("one/copy", of: "both/original")
    try fixture.file("changed/original", size: 1_000_000)
    try fixture.clone("changed/copy", of: "changed/original")
    try fixture.overwrite("changed/copy", count: 10_000)
    try fixture.file("plain/file", size: 200_000)
    try fixture.symbolicLink("plain/link", to: "file")
    try fixture.file("links/file", size: 300_000)
    try fixture.hardLink("links/second", to: "links/file")
    try fixture.file("half/file", size: 300_000)
    try fixture.hardLink("other-half/file", to: "half/file")
    sync()
    return fixture
}

@Test func freedSpaceIsALowerBound() throws {
    let fixture = try cloneFixture()
    defer { fixture.remove() }
    let scanner = scanner()
    let lease = lease(fixture)
    let tree = try scanner.scan(lease)

    func freed(_ path: String) throws -> UInt64 {
        let item = try #require(node(path, in: tree), "\(path)")
        return try scanner.freedSpaceLowerBound(of: item, in: tree, lease: lease)
    }

    // Bütün blokları paylaşan kopya hiçbir şey boşaltmaz
    // A copy sharing all of its blocks frees nothing
    #expect(try freed("one/copy") == 0)
    #expect(try freed("one") == 0)
    #expect(try sizes("one", in: tree).allocated == 0)
    #expect(try sizes("both", in: tree).allocated >= 1_000_000)
    // Üç kopyadan ikisi birlikte de bir şey garanti etmez
    // Two of three copies together guarantee nothing either
    #expect(try freed("both") == 0)
    // Değiştirilen kopyada yalnızca ayrılan bloklar
    // In a changed copy only the blocks of its own
    let changed = try freed("changed/copy")
    #expect(changed >= 10_000 && changed < 1_000_000)

    let plain = try sizes("plain/file", in: tree).allocated
    #expect(try freed("plain/file") == plain)
    #expect(try freed("plain") == plain)
    #expect(try freed("plain/link") == 0)
    // Sabit bağlar: hepsi birlikte giderse bir kez, biri kalırsa hiç
    // Hard links: once when all go together, nothing when one stays
    #expect(try freed("links") == (try sizes("links", in: tree).allocated))
    #expect(try freed("links") > 0)
    #expect(try freed("links/file") == 0)
    #expect(try freed("half") == 0)
    #expect(try freed("other-half") == 0)

    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func nothingIsPromisedForAFolderThatCannotBeRead() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("locked")
    try fixture.directory("locked/inner")
    try fixture.file("locked/inner/file", size: 100_000)
    try fixture.restrict("locked", mode: 0o000)
    let scanner = scanner()
    let lease = lease(fixture)

    let tree = try scanner.scan(lease)

    let folder = try #require(node("locked", in: tree))
    #expect(try scanner.freedSpaceLowerBound(of: folder, in: tree, lease: lease) == 0)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func freedSpaceRefusesAnItemThatChanged() throws {
    let fixture = try cloneFixture()
    defer { fixture.remove() }
    let scanner = scanner()
    let lease = lease(fixture)
    let tree = try scanner.scan(lease)
    let file = try #require(node("plain/file", in: tree))
    let folder = try #require(node("links", in: tree))

    try fixture.move("plain/file", to: "plain/old")
    try fixture.file("plain/file", size: 10)
    try fixture.move("links", to: "moved")
    try fixture.symbolicLink("links", to: "moved")

    for item in [file, folder] {
        #expect(throws: ScanError.itemChanged) {
            try scanner.freedSpaceLowerBound(of: item, in: tree, lease: lease)
        }
    }
    #expect(throws: ScanError.itemChanged) {
        try scanner.freedSpaceLowerBound(of: file, in: tree, lease: leaseOfFolder(fixture, "one"))
    }
    lease.release()
    #expect(throws: ScanError.accessReleased) {
        try scanner.freedSpaceLowerBound(of: folder, in: tree, lease: lease)
    }
    #expect(try fixture.openDescriptorCount() == 0)
}

private func leaseOfFolder(_ fixture: FixtureTree, _ relative: String) -> AccessLease {
    lease(fixture, relative)
}

// MARK: Yerelde olmayanlar ve paketler / Not local, and packages

/// Gerçek bir dataless öğe iCloud ister; bayrak listeleme girdisine testte verilir.
/// A real dataless item takes iCloud; the test puts the flag on the listed entry.
@Test func whatIsNotLocalIsCountedWithItsLocalSizeAndNotOpened() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("cloud-folder")
    try fixture.file("cloud-folder/inside", size: 10_000)
    try fixture.file("cloud-file", size: 20_000)
    let listed = Mutex<[String]>([])
    var scanner = scanner()
    scanner.adjustEntry = { name, entry in
        if name.hasPrefix("cloud-") {
            entry.bsdFlags = (entry.bsdFlags ?? 0) | UInt32(SF_DATALESS)
        }
    }
    scanner.didList = { name in listed.withLock { $0.append(name) } }

    let tree = try scanner.scan(lease(fixture))

    #expect(try flags("cloud-folder", in: tree) == [.directory, .notLocal, .sizeIsLowerBound])
    #expect(try flags("cloud-folder", in: tree).isDisjoint(with: .unreadable))
    #expect(node("cloud-folder/inside", in: tree) == nil)
    #expect(listed.withLock { $0 } == [tree.name(of: tree.root)])
    #expect(try flags("cloud-file", in: tree) == .notLocal)
    let local = try sizes("cloud-file", in: tree)
    #expect(local.logical == 20_000)
    #expect(tree.sizes(of: tree.root) == local)
    // Boşalacak alan sorulunca da açılmaz / Not opened when asked for freed space either
    let folder = try #require(node("cloud-folder", in: tree))
    #expect(try scanner.freedSpaceLowerBound(of: folder, in: tree, lease: lease(fixture)) == 0)
}

/// İndirme kapalıyken yerelde olmayan klasörün listelenmesi `EDEADLK` verir
/// With downloads off, listing a folder that is not local fails with `EDEADLK`
@Test func aFolderThatWouldHaveToBeDownloadedIsNotLocal() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("remote")
    try fixture.file("remote/inside", size: 10_000)
    var status = stat()
    #expect(lstat(fixture.path("remote"), &status) == 0)
    let remoteInode = status.st_ino
    var scanner = scanner()
    let list = scanner.bulkList
    scanner.bulkList = { descriptor, request, buffer in
        var status = stat()
        if fstat(descriptor, &status) == 0, status.st_ino == remoteInode {
            errno = EDEADLK
            return -1
        }
        return list(descriptor, &request, buffer)
    }

    let tree = try scanner.scan(lease(fixture))

    #expect(try flags("remote", in: tree) == [.directory, .notLocal, .sizeIsLowerBound])
    #expect(node("remote/inside", in: tree) == nil)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func packagesAreMarkedAndStillListed() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let packages = ["Sample.app", "Upper.APP", "Pictures.photoslibrary"]
    let folders = ["plain", "name.unknown-extension", ".app", "trailing."]
    for name in packages + folders {
        try fixture.directory(name)
        try fixture.file(name + "/inside", size: 10)
    }
    try fixture.file("file.app", size: 10)

    let tree = try scanner().scan(lease(fixture))

    for name in packages {
        #expect(try flags(name, in: tree) == [.directory, .package], "\(name)")
        #expect(node(name + "/inside", in: tree) != nil, "\(name)")
    }
    for name in folders {
        #expect(try flags(name, in: tree) == .directory, "\(name)")
    }
    #expect(try flags("file.app", in: tree) == [])

    let inside = try scanner().scan(lease(fixture, "Sample.app"))
    #expect(inside.flags(of: inside.root) == [.directory, .package])
}

// MARK: readdir yedeği / The readdir fallback

/// Aygıt karşılaştırması bağlama noktasını ele vermese de durum `getattrlistat` ile bulunur
/// The status of a mount point is found with `getattrlistat` even where the device gives no hint
@Test func theFallbackAsksForTheMountStatusOfAFolder() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("plain")
    try fixture.directory("volume")
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    var status = stat()
    #expect(lstat(fixture.path("volume"), &status) == 0)
    let descriptor = open(fixture.root, O_RDONLY | O_DIRECTORY)
    try #require(descriptor >= 0)
    defer { close(descriptor) }
    var stream = try DirectoryStream(descriptor)
    defer { stream.close() }
    var found: [String: BulkEntry] = [:]

    // Üst aygıt diye bağlı birimin aygıtı verilir / The mounted device is passed as the parent's
    while let entry = try stream.next(parentDevice: status.st_dev) {
        let name = String(decoding: try #require(entry.name), as: UTF8.self)
        var copy = entry
        copy.name = nil
        found[name] = copy
    }

    let volume = try #require(found["volume"])
    #expect((volume.mountStatus ?? 0) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0)
    #expect(try #require(found["plain"]).folderLinkCount == 1)
}

private func withoutBulk() -> TreeScanner {
    var scanner = scanner()
    scanner.bulkList = { _, _, _ in
        errno = ENOTSUP
        return -1
    }
    return scanner
}

/// Kimlikler ve boyutlar toplu okumayla aynıdır; yalnızca paylaşım bilgisi okunamaz, bu yüzden
/// kopyasız bir ağaçta.
/// Identities and sizes are those of the bulk read; only the sharing information cannot be read,
/// hence a tree without copies.
@Test func theFallbackGivesTheSameTree() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }
    try #require(unlink(fixture.path("nested/clone")) == 0)

    let bulk = try scanner().scan(lease(fixture))
    var scanner = withoutBulk()
    scanner.openDirectoryLimit = 2
    let other = try scanner.scan(lease(fixture))

    let expected = nodes(of: bulk)
    let found = nodes(of: other)
    #expect(Set(found.keys) == Set(expected.keys))
    for (path, node) in expected {
        let name = String(decoding: path, as: UTF8.self)
        let same = try #require(found[path], "\(name)")
        #expect(other.identity(of: same) == bulk.identity(of: node), "\(name)")
        #expect(other.sizes(of: same) == bulk.sizes(of: node), "\(name)")
        #expect(
            other.flags(of: same) == bulk.flags(of: node).subtracting([.mayShareBlocks, .sparse]),
            "\(name)")
    }
    #expect(try fixture.openDescriptorCount() == 0)
}

/// Özel boyut okunamayınca APFS'te hiçbir şeyin boşalacağı söylenemez
/// Without a private size nothing can be promised as freed on APFS
@Test func theFallbackPromisesNoFreedSpaceOnAPFS() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("plain")
    try fixture.directory("plain/inner")
    try fixture.file("plain/file", size: 200_000)
    sync()
    var scanner = withoutBulk()
    let listed = Mutex<[String]>([])
    scanner.didList = { name in listed.withLock { $0.append(name) } }

    let tree = try scanner.scan(lease(fixture))

    let folder = try #require(node("plain", in: tree))
    #expect(tree.sizes(of: folder).allocated >= 200_000)
    listed.withLock { $0 = [] }
    #expect(try scanner.freedSpaceLowerBound(of: folder, in: tree, lease: lease(fixture)) == 0)
    // Sıfır, klasör okunamadığından değil: alt klasöre ancak üstü listelenince varılır
    // Zero, but not because the folder was not read: the subfolder is reached only if it was
    #expect(listed.withLock { $0 } == ["plain", "inner"])
}

@Test func theFallbackDoesNotCrossMountPoints() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("scanned")
    try fixture.directory("scanned/volume")
    try fixture.file("scanned/beside", size: 10)
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "scanned/volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.file("scanned/volume/inside", size: 100_000)

    let tree = try withoutBulk().scan(lease(fixture, "scanned"))

    #expect(try flags("volume", in: tree) == [.directory, .mountPoint])
    #expect(node("volume/inside", in: tree) == nil)
    #expect(tree.mountPoints == [try #require(node("volume", in: tree))])
    #expect(tree.sizes(of: tree.root).logical == 10)
}

@Test func theFallbackStopsWithTheLease() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }
    let lease = lease(fixture)
    var scanner = withoutBulk()
    scanner.didList = { name in
        if name == FixtureTree.Name.deepLevel {
            lease.release()
        }
    }

    #expect(throws: ScanError.accessReleased) {
        try scanner.scan(lease)
    }
    #expect(try fixture.openDescriptorCount() == 0)
}

/// Uzunluğun neden büyük olduğunu panel bu işaretlerden söyler
/// The panel tells from these marks why a length is larger
@Test func compressedAndSparseFilesAreMarked() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.compressedFile("compressed", length: 50_000)
    try fixture.sparseFile("sparse", length: 100_000_000)
    try fixture.file("plain", size: 100_000)

    let tree = try scanner().scan(lease(fixture))

    #expect(try flags("compressed", in: tree).contains(.compressed))
    #expect(try flags("sparse", in: tree).contains(.sparse))
    #expect(try flags("plain", in: tree).isDisjoint(with: [.compressed, .sparse]))
}
