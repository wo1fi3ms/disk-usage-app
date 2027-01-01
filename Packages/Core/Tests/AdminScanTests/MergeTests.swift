import AdminScan
import BrowseCore
import Foundation
import Synchronization
import TestSupport
import Testing
import VolumeInfo

@testable import AdminScanHelper
@testable import ScanCore

/// Birkaç yerde kapanabilen klasörleri olan ağaç. Sabit bağlar ve kopyalar klasörler arasında, iki
/// yönde de sıralanır: sayılan ad bazen okunabilen, bazen kapalı taraftadır.
/// A tree with folders to close in several places. Hard links and copies run between the folders
/// and sort both ways: the counted name is at times on the readable side, at times on the closed.
private func mixedTree() throws -> FixtureTree {
    let fixture = try FixtureTree()
    for folder in [
        "a", "a/closed", "a/closed/sub", "a/closed/sub/inner", "a/closed/Tool.app",
        "a/closed/Tool.app/Contents", "a/closed/empty", "m", "m/open", "z", "z/closed",
        "z/closed/inner", "z/closed2",
    ] {
        try fixture.directory(folder)
    }
    try fixture.file("m/open/big", size: 100_000)
    try fixture.hardLink("a/closed/link-of-big", to: "m/open/big")
    try fixture.hardLink("z/closed/link-of-big", to: "m/open/big")
    try fixture.clone("a/closed/sub/copy-of-big", of: "m/open/big")
    try fixture.clone("z/closed2/copy-of-big", of: "m/open/big")
    try fixture.file("z/closed/inner/own", size: 50_000)
    try fixture.clone("a/closed/sub/inner/copy-of-own", of: "z/closed/inner/own")
    try fixture.hardLink("z/closed2/link-of-own", to: "z/closed/inner/own")
    try fixture.file("a/closed/Tool.app/Contents/tool", size: 9_000)
    try fixture.compressedFile("a/closed/compressed", length: 60_000)
    try fixture.sparseFile("a/closed/sparse", length: 10_000_000)
    try fixture.fifo("a/closed/pipe")
    try fixture.symbolicLink("a/closed/link", to: "/")
    try fixture.file("a/closed/" + FixtureTree.Name.decomposed, size: 1)
    try fixture.file("a/closed/" + FixtureTree.Name.longest, size: 1)
    try fixture.file("m/small", size: 10)
    sync()
    return fixture
}

/// Uygulamanın gördüğü, yardımcının gördüğü ve her şeyi yardımcı gibi görebilen tek tarama
/// What the app sees, what the helper sees, and one scan that sees all that the helper does
private func scans(
    _ fixture: FixtureTree, closed: [String], closedToAll: [String] = [], workers: Int = 8
) throws -> (own: ScanTree, merged: ScanTree, full: ScanTree) {
    for folder in closedToAll + closed {
        try fixture.restrict(folder, mode: 0o000)
    }
    let own = try scanner(workers: workers).scan(lease(fixture))
    for folder in closed.reversed() {
        chmod(fixture.path(folder), 0o755)
    }
    let before = Snapshot(own, keepsMark: true)
    let result = try merged(own, system: system(workers: workers))
    // Eski ağaç olduğu gibi kalır / The old tree stays as it was
    #expect(Snapshot(own, keepsMark: true) == before)
    return (own, result, try scanner(workers: workers).scan(lease(fixture)))
}

private func unread(_ tree: ScanTree) -> [UnreadReason: [String]] {
    let folders = UnreadFolders(in: tree)
    return Dictionary(
        uniqueKeysWithValues: folders.reasons.map {
            ($0, folders.entries(of: $0).map(\.path).sorted())
        })
}

@Test(
    arguments: [
        (["a/closed"], []),
        (["z/closed"], []),
        (["a/closed", "z/closed", "z/closed2"], []),
        // İç içe kapalı: uygulama yalnızca dıştakini görür
        // One closed folder in another: the app sees the outer one only
        (["a/closed/sub/inner", "a/closed/sub", "a/closed"], []),
        (["z/closed2", "z", "a"], []),
        // Yardımcıya da kapalı kalanlar / What stays closed to the helper too
        (["z/closed"], ["a/closed"]),
        (["a/closed", "z/closed"], ["a/closed/sub/inner", "z/closed2"]),
        ([""], []),
    ] as [([String], [String])], [1, 8])
func mergingEqualsOneScanThatCouldReadEverything(
    folders: ([String], [String]), workers: Int
) throws {
    let fixture = try mixedTree()
    defer { fixture.remove() }

    let (own, merged, full) = try scans(
        fixture, closed: folders.0, closedToAll: folders.1, workers: workers)

    if folders.0 == [""] {
        // Taranan konumun kendisi kapalıysa biriminin kimliği okunmamıştır; yalnızca taşımada
        // gerekir ve burada her öğe zaten taşınamaz
        // If the scanned location itself is closed, the id of its volume was not read; only a move
        // needs it, and here no item can be moved anyway
        #expect(merged.volumeID(of: merged.root) == nil)
        #expect(
            Snapshot(merged).differences(from: Snapshot(full).without(\.volumeID)) == [])
    } else {
        #expect(Snapshot(merged).differences(from: Snapshot(full)) == [])
    }
    #expect(own.nodeCount < merged.nodeCount)
    #expect(unread(merged) == unread(full))
    // Yeni olan her şey ve okunan klasörler işaretlidir, başka hiçbir şey değil
    // All that is new and the folders that were read carry the mark, and nothing else
    let known = Set(Snapshot(own).entries.keys)
    let added = Set(Snapshot(merged).entries.keys).subtracting(known)
    let marked = Set(marked(merged).map { $0.isEmpty ? fixture.root : fixture.path($0) })
    #expect(marked.isSuperset(of: added))
    let others = marked.subtracting(added)
    #expect(
        others.allSatisfy { Snapshot(own).entries[$0]?.flags.contains(.permissionDenied) == true })
    #expect(!others.isEmpty)
    #expect(try fixture.openDescriptorCount() == 0)
}

/// Açılamayan klasör, nedeni değişebilse de okunmamış kalır
/// A folder that could not be opened stays unread, if for another reason
@Test func whatTheHelperCouldNotOpenStaysUnread() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in ["denied", "gone", "link", "other", "private", "read", "target"] {
        try fixture.directory(folder)
        try fixture.file(folder + "/file", size: 1_000)
    }
    let closed = ["denied", "gone", "link", "other", "private", "read"]
    for folder in closed {
        try fixture.restrict(folder, mode: 0o000)
    }
    let own = try scanner().scan(lease(fixture))
    for folder in closed.dropFirst() {
        chmod(fixture.path(folder), 0o755)
    }
    // Tarama ile okuma arasında olabilecekler / What can happen between the scan and the reading
    try fixture.move("gone", to: "target/gone")
    try fixture.move("other", to: "target/other")
    try fixture.directory("other")
    try fixture.file("other/new", size: 5_000)
    try fixture.move("link", to: "target/link")
    try fixture.symbolicLink("link", to: "target/link")
    let privatePath = Array(fixture.path("private").utf8)
    let helper = system {
        $0.openFolder = { path in
            path == privatePath ? -EPERM : HelperSystem.openFolder(path)
        }
    }

    let result = try merged(own, system: helper)

    func flags(_ path: String) throws -> NodeFlags {
        result.flags(of: try node(path, in: result))
    }
    #expect(try flags("denied") == [.directory, .permissionDenied, .sizeIsLowerBound])
    #expect(try flags("private") == [.directory, .privacyDenied, .sizeIsLowerBound])
    for folder in ["gone", "other", "link"] {
        #expect(try flags(folder) == [.directory, .readFailed, .sizeIsLowerBound], "\(folder)")
        #expect(result.children(of: try node(folder, in: result)).isEmpty)
    }
    #expect(marked(result) == ["read", "read/file"])
    #expect(result.flags(of: result.root).contains(.sizeIsLowerBound))
    #expect(
        result.sizes(of: result.root).logical == own.sizes(of: own.root).logical + 1_000)
    #expect(try fixture.openDescriptorCount() == 0)
}

/// Yolun ortasına sonradan konan bir bağ da izlenmez, aynı klasöre götürse bile
/// A link put in the middle of the path later is not followed either, even to the same folder
@Test func aLinkInThePathIsNotFollowed() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("holder")
    try fixture.directory("holder/closed")
    try fixture.file("holder/closed/file", size: 1_000)
    try fixture.restrict("holder/closed", mode: 0o000)
    let own = try scanner().scan(lease(fixture))
    chmod(fixture.path("holder/closed"), 0o755)
    try fixture.move("holder", to: "moved")
    try fixture.symbolicLink("holder", to: "moved")
    defer { chmod(fixture.path("moved/closed"), 0o755) }

    let result = try merged(own, system: system())

    let closed = try node("holder/closed", in: result)
    #expect(result.flags(of: closed) == [.directory, .readFailed, .sizeIsLowerBound])
    #expect(marked(result).isEmpty)
}

/// Bağlı birim kapalı klasörün içindeyse listelenir ama içine girilmez
/// A volume mounted inside a closed folder is listed but not entered
@Test func aMountPointInAClosedFolderIsNotCrossed() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in ["closed", "closed/sub", "closed/sub/volume"] {
        try fixture.directory(folder)
    }
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "closed/sub/volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    defer { chmod(fixture.path("closed"), 0o755) }
    try fixture.file("closed/sub/volume/on-the-volume", size: 50_000)

    let (own, merged, full) = try scans(fixture, closed: ["closed"])

    #expect(own.mountPoints.isEmpty)
    // Bağlı birim imaj dosyasına taramalar arasında da yazar, bu yüzden zamanı karşılaştırılmaz
    // The mounted volume writes to its image file between the scans too, so its time is not compared
    let written = [fixture.path("image.dmg")]
    #expect(
        Snapshot(merged).withoutTime(written)
            .differences(from: Snapshot(full).withoutTime(written)) == [])
    let volume = try node("closed/sub/volume", in: merged)
    #expect(merged.mountPoints == [volume])
    #expect(merged.children(of: volume).isEmpty)
}

/// Bütün bir birimde görülmeyen yer, birleşen ağaçla yeniden hesaplanır
/// The unseen space of a whole volume is worked out again with the merged tree
@Test func theVolumeFiguresFollowTheMergedTree() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("volume")
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.directory("volume/closed")
    try fixture.file("volume/closed/file", size: 4_000_000)
    sync()
    let lease = lease(fixture, "volume")
    let measurement = try #require(VolumeMeasurement(lease, scanner: scanner()))
    try fixture.restrict("volume/closed", mode: 0o000)
    defer { chmod(fixture.path("volume/closed"), 0o755) }
    let own = try scanner().scan(lease)
    chmod(fixture.path("volume/closed"), 0o755)

    let result = try merged(own, system: system())

    let before = try measurement.finish(own)
    let after = try measurement.finish(result)
    #expect(
        after.counted == before.counted + result.sizes(of: try node("closed", in: result)).allocated
    )
    #expect(after.counted >= before.counted + 4_000_000)
}

/// Başlangıç diskinde Data biriminin altına eklenen: firmlink'le sayılmış klasör ikinci kez
/// sayılmaz
/// What is added below the Data volume of the start-up disk: a folder counted through its
/// firmlink is not counted again
@Test func whatAFirmlinkCountedIsNotAddedAgain() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let data = "disk/System/Volumes/Data"
    for folder in [
        "disk", "disk/local", "disk/System", "disk/System/Volumes", data, data + "/wrap",
    ] {
        try fixture.directory(folder)
    }
    try fixture.file("disk/local/file", size: 100_000)
    try fixture.file(data + "/wrap/own", size: 20_000)
    sync()
    let root = fixture.path("disk")
    // `local` birinci geçişten sonra Data'ya taşınır: gerçek firmlink'te de iki yol vardır
    // `local` is moved to Data after the first pass: a real firmlink has two paths as well
    func startupScanner(closes: Bool) -> TreeScanner {
        let isFirstPassOver = Mutex(false)
        var scanner = scanner()
        scanner.startupDisk = StartupDiskLayout(root: root, data: ["System", "Volumes", "Data"])
        scanner.adjustEntry = { name, entry in
            if name == "local", !isFirstPassOver.withLock({ $0 }) {
                entry.bsdFlags = (entry.bsdFlags ?? 0) | UInt32(SF_FIRMLINK)
            }
            if name == "Data" {
                entry.mountStatus = UInt32(DIR_MNTSTATUS_MNTPOINT)
            }
        }
        scanner.didFinishPass = { pass in
            if pass == 1 {
                isFirstPassOver.withLock { $0 = true }
                rename(root + "/local", root + "/System/Volumes/Data/wrap/local")
                if closes {
                    chmod(root + "/System/Volumes/Data/wrap", 0o000)
                }
            }
        }
        return scanner
    }
    defer { chmod(root + "/System/Volumes/Data/wrap", 0o755) }
    let own = try startupScanner(closes: true).scan(lease(fixture, "disk"))
    chmod(root + "/System/Volumes/Data/wrap", 0o755)

    let result = try merged(own, system: system())

    try fixture.move(data + "/wrap/local", to: "disk/local")
    let full = try startupScanner(closes: false).scan(lease(fixture, "disk"))
    // Testin taşımaları bu klasörlerin zamanını değiştirir
    // The moves of the test change the times of these folders
    let touched = [root, root + "/System/Volumes/Data/wrap"]
    #expect(
        Snapshot(result).withoutTime(touched)
            .differences(from: Snapshot(full).withoutTime(touched)) == [])
    let again = try node("System/Volumes/Data/wrap/local", in: result)
    #expect(result.flags(of: again) == [.directory, .countedElsewhere, .readByHelper])
    #expect(result.sizes(of: result.root).logical == 120_000)
}

/// Birden çok yolu olan klasör (HFS+): içeriği iki okumada da bulunsa bir kez sayılır
/// A folder with more than one path (HFS+): its contents count once even if both readings find them
@Test(arguments: ["a", "m", "z"])
func aFolderWithSeveralPathsIsCountedOnce(closed: String) throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let folders = ["a", "m", "z"]
    for folder in folders {
        try fixture.directory(folder)
        try fixture.directory(folder + "/linked")
        try fixture.file(folder + "/linked/inside", size: 100_000)
        try fixture.file(folder + "/own", size: 10)
    }
    sync()
    var status = stat()
    #expect(lstat(fixture.path("a/linked"), &status) == 0)
    let inode = status.st_ino
    var linked = scanner()
    linked.adjustEntry = { name, entry in
        if name == "linked" {
            entry.folderLinkCount = 3
            entry.inode = inode
        }
        // Üçü tek bir dosyadır / The three are one file
        if name == "inside" {
            entry.inode = 42
        }
    }
    try fixture.restrict(closed, mode: 0o000)
    let own = try linked.scan(lease(fixture))
    chmod(fixture.path(closed), 0o755)

    let result = try merged(own, system: system { $0.scanner = linked })

    let full = try linked.scan(lease(fixture))
    #expect(Snapshot(result).differences(from: Snapshot(full)) == [])
    #expect(result.sizes(of: result.root).logical == 100_030)
}

/// Aynı klasörün iki yolu da kapalıysa yalnızca ilki istenir, öteki ona göre sayılır
/// If both paths of one folder are closed, only the first is asked for and the other follows it
@Test func aClosedFolderWithSeveralPathsIsReadOnce() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in ["a", "a/linked", "m", "m/linked"] {
        try fixture.directory(folder)
    }
    try fixture.file("a/linked/inside", size: 100_000)
    sync()
    var status = stat()
    #expect(lstat(fixture.path("a/linked"), &status) == 0)
    let inode = status.st_ino
    var linked = scanner()
    linked.adjustEntry = { name, entry in
        if name == "linked" {
            entry.folderLinkCount = 2
            entry.inode = inode
        }
    }
    for folder in ["a/linked", "m/linked"] {
        try fixture.restrict(folder, mode: 0o000)
    }
    let own = try linked.scan(lease(fixture))
    for folder in ["a/linked", "m/linked"] {
        chmod(fixture.path(folder), 0o755)
    }
    #expect(try #require(AdminScanRequest(for: own)).folderCount == 1)

    let result = try merged(own, system: system { $0.scanner = linked })

    let full = try linked.scan(lease(fixture))
    #expect(Snapshot(result).differences(from: Snapshot(full)) == [])
    #expect(result.sizes(of: result.root).logical == 100_000)
}

@Test func aTreeWithoutClosedFoldersNeedsNoHelper() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.file("file", size: 10)
    #expect(AdminScanRequest(for: try scanner().scan(lease(fixture))) == nil)
}

/// Yalnızca `EACCES` ve yalnızca her dalın en üstteki klasörü istenir
/// Only `EACCES`, and only the topmost folder of each branch, is asked for
@Test func onlyTheTopmostClosedFoldersAreAskedFor() throws {
    let fixture = try mixedTree()
    defer { fixture.remove() }
    for folder in ["a/closed/sub", "z/closed", "a/closed/empty", "a/closed/Tool.app/Contents"] {
        try fixture.restrict(folder, mode: 0o000)
    }
    let tree = try scanner().scan(lease(fixture))
    let request = try #require(AdminScanRequest(for: tree, scan: 7))

    let parsed = try ParsedRequest(request.message)

    #expect(parsed.scan == 7)
    #expect(
        parsed.folders.map { String(decoding: $0.path, as: UTF8.self) }
            == ["a/closed/Tool.app/Contents", "a/closed/empty", "a/closed/sub", "z/closed"]
            .map(fixture.path))
    for folder in parsed.folders {
        var status = stat()
        #expect(lstat(String(decoding: folder.path, as: UTF8.self), &status) == 0)
        #expect(folder.device == status.st_dev && folder.inode == status.st_ino)
    }
}

@Test func aCancelledMergeGivesNoTree() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("closed")
    for number in 0..<1_100 {
        try fixture.directory("closed/\(number)")
        try fixture.file("closed/\(number)/file")
    }
    try fixture.restrict("closed", mode: 0o000)
    let own = try scanner().scan(lease(fixture))
    chmod(fixture.path("closed"), 0o755)
    let request = try #require(AdminScanRequest(for: own))
    var answer = AdminScanAnswer(to: request)
    for chunk in answerChunks(to: request, system: system()) {
        try answer.add(chunk)
    }

    #expect(throws: AdminScanError.cancelled) { try answer.merged { true } }
    #expect(answer.itemCount == 2_200)
    #expect(try answer.merged().nodeCount == own.nodeCount + 2_200)
}
