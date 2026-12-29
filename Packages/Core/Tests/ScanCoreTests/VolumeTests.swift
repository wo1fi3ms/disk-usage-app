import Darwin
import FileAccess
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import ScanCore
@testable import VolumeInfo

private let dataVolume = "/System/Volumes/Data"
private let hasDataVolume = Volumes.volume(mountedAt: dataVolume) != nil

// MARK: İki geçiş / The two passes

private let dataPath = ["System", "Volumes", "Data"]

/// `Applications` birinci geçişte firmlink gibi görünür ve geçiş bitince Data altına taşınır:
/// gerçek bir firmlink'teki gibi aynı klasör iki yoldan ulaşılır olur.
/// `Applications` looks like a firmlink in the first pass and is moved under Data when that pass
/// ends: as with a real firmlink, the same folder can then be reached by two paths.
private func startupFixture(_ fixture: FixtureTree, below root: String) throws {
    let prefix = root.isEmpty ? "" : root + "/"
    for folder in ["Applications", "Applications/Some.app", "System", "System/Volumes"] {
        try fixture.directory(prefix + folder)
    }
    try fixture.directory(prefix + dataPath.joined(separator: "/"))
    try fixture.file(prefix + "Applications/Some.app/tool", size: 100_000)
    try fixture.file(prefix + "system-file", size: 1_000)
    try fixture.file(prefix + "System/Volumes/Data/only-on-data", size: 30_000)
}

private func startupScanner(
    _ fixture: FixtureTree, root: String, marksFirmlink: Bool = true,
    record: @escaping @Sendable (String) -> Void = { _ in }
) -> TreeScanner {
    let rootPath = fixture.path(root)
    // Gerçek hedefte firmlink işareti yoktur / A real target carries no firmlink mark
    let isFirstPassOver = Mutex(false)
    var scanner = scanner()
    scanner.startupDisk = StartupDiskLayout(root: rootPath, data: dataPath)
    scanner.adjustEntry = { name, entry in
        if name == "Applications", marksFirmlink, !isFirstPassOver.withLock({ $0 }) {
            entry.bsdFlags = (entry.bsdFlags ?? 0) | UInt32(SF_FIRMLINK)
        }
        if name == "Data" {
            entry.mountStatus = UInt32(DIR_MNTSTATUS_MNTPOINT)
        }
    }
    scanner.didList = record
    scanner.didFinishPass = { pass in
        record("pass \(pass) ended")
        if pass == 1 {
            isFirstPassOver.withLock { $0 = true }
            rename(
                rootPath + "/Applications", rootPath + "/System/Volumes/Data/Applications")
        }
    }
    return scanner
}

@Test func theSecondPassDoesNotCountAFirmlinkTargetAgain() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("disk")
    try startupFixture(fixture, below: "disk")
    let events = Mutex<[String]>([])

    let scanner = startupScanner(fixture, root: "disk") { event in
        events.withLock { $0.append(event) }
    }

    let tree = try scanner.scan(lease(fixture, "disk"))

    let data = try #require(node("System/Volumes/Data", in: tree))
    #expect(tree.flags(of: data) == [.directory, .mountPoint, .otherSystemData])
    #expect(tree.path(of: data) == fixture.path("disk/System/Volumes/Data"))
    let again = try #require(node("System/Volumes/Data/Applications", in: tree))
    #expect(tree.flags(of: again) == [.directory, .countedElsewhere])
    #expect(tree.children(of: again).isEmpty)
    #expect(tree.sizes(of: again) == NodeSizes(allocated: 0, logical: 0))
    #expect(tree.sizes(of: data).logical == 30_000)
    #expect(tree.sizes(of: tree.root).logical == 131_000)
    // Girilen Data ayrı birim olarak listelenmez / The entered Data volume is not listed apart
    #expect(tree.mountPoints.isEmpty)
    #expect(
        try scanner.freedSpaceLowerBound(of: again, in: tree, lease: lease(fixture, "disk")) == 0)

    // İkinci geçiş birincisi bütünüyle bittikten sonra başlar
    // The second pass starts after the first has ended altogether
    let order = events.withLock { $0 }
    let end = try #require(order.firstIndex(of: "pass 1 ended"))
    #expect(order[..<end].contains("Some.app"))
    #expect(!order[..<end].contains("Data"))
    #expect(order[(end + 1)...] == ["Data", "pass 2 ended"])
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func theSecondPassReadsTheMountedDataVolume() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in ["disk", "disk/System", "disk/System/Volumes", "disk/System/Volumes/Data"] {
        try fixture.directory(folder)
    }
    try fixture.file("disk/system-file", size: 1_000)
    let image = try MountedImage(
        in: fixture, image: "image.dmg", mountPoint: "disk/System/Volumes/Data")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.directory("disk/System/Volumes/Data/homes")
    try fixture.file("disk/System/Volumes/Data/homes/file", size: 50_000)
    var startup = scanner()
    startup.startupDisk = StartupDiskLayout(root: fixture.path("disk"), data: dataPath)

    let tree = try startup.scan(lease(fixture, "disk"))

    let data = try #require(node("System/Volumes/Data", in: tree))
    #expect(tree.flags(of: data) == [.directory, .mountPoint, .otherSystemData])
    var status = stat()
    #expect(lstat(fixture.path("disk/System/Volumes/Data"), &status) == 0)
    #expect(tree.identity(of: data).device == status.st_dev)
    #expect(tree.identity(of: data).inode == status.st_ino)
    #expect(tree.identity(of: data).device != tree.identity(of: tree.root).device)
    let file = try #require(node("System/Volumes/Data/homes/file", in: tree))
    #expect(tree.identity(of: file).device == status.st_dev)
    #expect(tree.sizes(of: tree.root).logical == 51_000)
    #expect(tree.mountPoints.isEmpty)
    // Data altındaki öğe de ağaçtaki kimlikleriyle bulunur
    // An item below Data is found by the identities in the tree too
    sync()
    #expect(
        try startup.freedSpaceLowerBound(of: file, in: tree, lease: lease(fixture, "disk"))
            == tree.sizes(of: file).allocated)

    // Başlangıç diski olmayan konumda birim geçilmez
    // Anywhere else the volume is not crossed
    let plain = try scanner().scan(lease(fixture, "disk"))
    #expect(node("System/Volumes/Data/homes", in: plain) == nil)
}

/// `/usr/local` gibi derin bir firmlink: `local` sistem tarafında işaretlidir ve birinci geçiş
/// bitince Data'daki `wrap` altına taşınır.
/// A deep firmlink such as `/usr/local`: `local` is marked on the system side and is moved under
/// `wrap` on Data when the first pass ends.
@Test func freedSpaceBelowDataLeavesOutWhatAFirmlinkCounted() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let folders = [
        "disk", "disk/local", "disk/System", "disk/System/Volumes", "disk/System/Volumes/Data",
        "disk/System/Volumes/Data/wrap",
    ]
    for folder in folders {
        try fixture.directory(folder)
    }
    try fixture.file("disk/local/file", size: 100_000)
    try fixture.file("disk/System/Volumes/Data/wrap/own", size: 20_000)
    sync()
    let rootPath = fixture.path("disk")
    let isFirstPassOver = Mutex(false)
    var scanner = scanner()
    scanner.startupDisk = StartupDiskLayout(root: rootPath, data: dataPath)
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
            rename(rootPath + "/local", rootPath + "/System/Volumes/Data/wrap/local")
        }
    }
    let lease = lease(fixture, "disk")

    let tree = try scanner.scan(lease)

    let wrap = try #require(node("System/Volumes/Data/wrap", in: tree))
    let own = try #require(node("System/Volumes/Data/wrap/own", in: tree))
    #expect(tree.sizes(of: wrap).logical == 20_000)
    #expect(
        try scanner.freedSpaceLowerBound(of: wrap, in: tree, lease: lease)
            == tree.sizes(of: own).allocated)
    #expect(try fixture.openDescriptorCount() == 0)
}

// MARK: Sistem firmlink'leri / Firmlinks of the system

private struct ListedEntry {
    let flags: UInt32
    let device: Int32
    let inode: UInt64
}

/// Tek klasörü, altına inmeden listeler / Lists one folder without going below it
private func entries(of folder: String) throws -> [String: ListedEntry] {
    let descriptor = open(folder, O_RDONLY | O_DIRECTORY)
    try #require(descriptor >= 0, "\(folder)")
    defer { close(descriptor) }
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 128 * 1024, alignment: 8)
    defer { buffer.deallocate() }
    var request = BulkAttributes.request()
    var result: [String: ListedEntry] = [:]
    while true {
        let count = getattrlistbulk(
            descriptor, &request, buffer.baseAddress!, buffer.count, BulkAttributes.options)
        try #require(count >= 0, "\(folder)")
        guard count > 0 else {
            return result
        }
        var reader = AttributeBufferReader(UnsafeRawBufferPointer(buffer), entryCount: Int(count))
        while let entry = try reader.next() {
            if let name = entry.name, let device = entry.device, let inode = entry.inode {
                result[String(decoding: name, as: UTF8.self)] = ListedEntry(
                    flags: entry.bsdFlags ?? 0, device: device, inode: inode)
            }
        }
    }
}

/// Yalnızca kimlikler: firmlink'ten açılan klasör, Data biriminde listelenen girdiyle aynıdır.
/// İkinci geçişin atlaması buna dayanır.
/// Identities only: the folder opened through the firmlink is the entry listed on the Data
/// volume. The skipping of the second pass rests on this.
@Test(
    .enabled(if: hasDataVolume, "needs the Data volume of a start-up disk"),
    arguments: ["/usr/local", "/System/Library/AssetsV2", "/System/Library/Caches"])
func aDeepFirmlinkLeadsToTheFolderListedOnData(path: String) throws {
    let url = URL(filePath: path)
    let parent = url.deletingLastPathComponent().path(percentEncoded: false)
    let name = url.lastPathComponent

    var status = stat()
    let descriptor = open(path, O_RDONLY | O_DIRECTORY)
    try #require(descriptor >= 0)
    defer { close(descriptor) }
    #expect(fstat(descriptor, &status) == 0)

    let onSystem = try #require(try entries(of: parent)[name])
    #expect(onSystem.flags & UInt32(SF_FIRMLINK) != 0)
    let onData = try #require(try entries(of: dataVolume + parent)[name])
    #expect(onData.device == status.st_dev)
    #expect(onData.inode == status.st_ino)
}

// MARK: Birimin UUID'si / The UUID of the volume

private func volumeID(of path: String) throws -> UUID? {
    let descriptor = open(path, O_RDONLY | O_DIRECTORY)
    try #require(descriptor >= 0, "\(path)")
    defer { close(descriptor) }
    return Volumes.id(ofOpenFolder: descriptor)
}

/// System ve Data aynı aygıt numarasını taşır; firmlink'in altındakiler Data'nındır.
/// System and Data share a device number; what is below a firmlink belongs to Data.
@Test(.enabled(if: hasDataVolume, "needs the Data volume of a start-up disk"), arguments: [1, 8])
func whatAFirmlinkLeadsToIsOnTheOtherVolume(workers: Int) throws {
    var scanner = scanner()
    scanner.workers = workers
    let tree = try scanner.scan(
        .forTesting(directory: URL(filePath: "/usr/libexec", directoryHint: .isDirectory)))
    let system = try #require(try volumeID(of: "/usr/libexec"))
    let data = try #require(try volumeID(of: "/usr/libexec/cups"))
    try #require(system != data)

    let cups = try #require(node("cups", in: tree))
    let below = try #require(tree.children(of: cups).first)
    #expect(tree.identity(of: cups).device == tree.identity(of: tree.root).device)
    #expect(tree.volumeID(of: tree.root) == system)
    #expect(tree.volumeID(of: cups) == data)
    #expect(tree.volumeID(of: below) == data)
    let others = tree.children(of: tree.root).filter { !tree.flags(of: $0).contains(.firmlink) }
    #expect(!others.isEmpty)
    #expect(others.allSatisfy { tree.volumeID(of: $0) == system })
}

/// Data yerine bağlı bir imaj; firmlink ise bu düzende başka bir birimde kalır
/// A mounted image stands in for Data; a firmlink stays on another volume in this layout
@Test(arguments: [false, true])
func theSecondPassRecordsItsVolume(hasFirmlinkElsewhere: Bool) throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in [
        "disk", "disk/linked", "disk/System", "disk/System/Volumes", "disk/System/Volumes/Data",
    ] {
        try fixture.directory(folder)
    }
    let image = try MountedImage(
        in: fixture, image: "image.dmg", mountPoint: "disk/System/Volumes/Data")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.directory("disk/System/Volumes/Data/homes")
    var scanner = scanner()
    scanner.startupDisk = StartupDiskLayout(root: fixture.path("disk"), data: dataPath)
    scanner.adjustEntry = { name, entry in
        if name == "linked", hasFirmlinkElsewhere {
            entry.bsdFlags = (entry.bsdFlags ?? 0) | UInt32(SF_FIRMLINK)
        }
    }

    let tree = try scanner.scan(lease(fixture, "disk"))

    let root = try #require(try volumeID(of: fixture.path("disk")))
    let data = try #require(try volumeID(of: fixture.path("disk/System/Volumes/Data")))
    try #require(root != data)
    let homes = try #require(node("System/Volumes/Data/homes", in: tree))
    let linked = try #require(node("linked", in: tree))
    #expect(tree.volumeID(of: tree.root) == root)
    // Tek bir sapkın firmlink Data'dakileri taşınamaz kılmaz; kendi altındakiler diskteki birimle
    // uyuşmaz ve reddedilir
    // One stray firmlink does not make what is on Data unmovable; what is below it does not match
    // the volume on disk and is refused
    #expect(tree.volumeID(of: homes) == data)
    #expect(tree.volumeID(of: linked) == (hasFirmlinkElsewhere ? data : root))
}

// MARK: Birim rakamları / Volume figures

@Test func theThreeOutcomesOfTheUnseenSpace() {
    #expect(
        UnseenSpace(used: 100, counted: 60, mayShareBlocks: 0)
            == .unseen(bytes: 40, isAtLeast: false))
    #expect(
        UnseenSpace(used: 100, counted: 60, mayShareBlocks: 1)
            == .unseen(bytes: 40, isAtLeast: true))
    #expect(
        UnseenSpace(used: 100, counted: 100, mayShareBlocks: 0)
            == .unseen(bytes: 0, isAtLeast: false))
    #expect(
        UnseenSpace(used: 60, counted: 100, mayShareBlocks: 40) == .sharedBlocks(excess: 40))
    #expect(
        UnseenSpace(used: 60, counted: 100, mayShareBlocks: 39)
            == .mismatch(used: 60, counted: 100))
    #expect(
        UnseenSpace(used: 0, counted: .max, mayShareBlocks: .max) == .sharedBlocks(excess: .max))
}

/// Fixture'ın içine bağlanan bir birimi ölçer / Measures a volume mounted inside a fixture
private func measure(
    _ base: TreeScanner? = nil, prepare: (FixtureTree) throws -> Void
) throws -> (space: VolumeSpace, tree: ScanTree) {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("volume")
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try prepare(fixture)
    sync()

    let lease = lease(fixture, "volume")
    var scanner = base ?? scanner()
    if scanner.startupDisk.root != "/" {
        scanner.startupDisk.root = fixture.path("volume")
        let moveTarget = fixture.path("volume")
        let pass = scanner.didFinishPass
        scanner.didFinishPass = { number in
            pass(number)
            if number == 1 {
                rename(
                    moveTarget + "/Applications",
                    moveTarget + "/System/Volumes/Data/Applications")
            }
        }
    }
    let measurement = try #require(VolumeMeasurement(lease, scanner: scanner))
    let tree = try scanner.scan(lease)
    return (try measurement.finish(tree), tree)
}

@Test func unseenSpaceOfAWholeVolume() throws {
    let (space, tree) = try measure { fixture in
        try fixture.file("volume/file", size: 2_000_000)
    }

    #expect(space.counted == tree.sizes(of: tree.root).allocated)
    #expect(space.used > space.counted)
    #expect(space.unseen == .unseen(bytes: space.used - space.counted, isAtLeast: false))
    #expect(space.otherVolumes.isEmpty)
}

@Test func unseenSpaceWithClonesIsAtLeast() throws {
    let (space, _) = try measure { fixture in
        try fixture.directory("volume/locked")
        try fixture.file("volume/locked/hidden", size: 4_000_000)
        try fixture.file("volume/file", size: 200_000)
        try fixture.clone("volume/copy", of: "volume/file")
        try fixture.restrict("volume/locked", mode: 0o000)
    }

    #expect(space.unseen == .unseen(bytes: space.used - space.counted, isAtLeast: true))
    #expect(space.used >= space.counted + 3_000_000)
}

@Test func anExcessFromClonesIsSharedBlocks() throws {
    let (space, _) = try measure { fixture in
        try fixture.file("volume/file", size: 4_000_000)
        for copy in ["a", "b", "c"] {
            try fixture.clone("volume/" + copy, of: "volume/file")
        }
    }

    #expect(space.unseen == .sharedBlocks(excess: space.counted - space.used))
}

/// `Applications` 16 MB sayılır ve 4 MB tutar. Firmlink işareti olmadan ikinci geçiş onu bir
/// daha sayar; fazlalık yine klon etiketli toplamı aşmaz, yalnızca klon kimlikleri ayırır.
/// `Applications` counts 16 MB and takes 4 MB. Without the firmlink mark the second pass counts
/// it again; the excess still stays within what is flagged as clones, only the clone ids tell.
private func measureAsStartupDisk(
    marksFirmlink: Bool, hasClones: Bool = true,
    record: @escaping @Sendable (UInt64) -> Void = { _ in }
) throws -> VolumeSpace {
    var scanner = scanner()
    scanner.didFindDoubleCount = record
    scanner.startupDisk = StartupDiskLayout(root: "set by measure", data: dataPath)
    scanner.adjustEntry = { name, entry in
        if name == "Applications", marksFirmlink {
            entry.bsdFlags = (entry.bsdFlags ?? 0) | UInt32(SF_FIRMLINK)
        }
        if name == "Data" {
            entry.mountStatus = UInt32(DIR_MNTSTATUS_MNTPOINT)
        }
    }
    return try measure(scanner) { fixture in
        for folder in ["Applications", "System", "System/Volumes", "System/Volumes/Data"] {
            try fixture.directory("volume/" + folder)
        }
        if hasClones {
            try fixture.file("volume/Applications/file", size: 4_000_000)
            for copy in ["a", "b", "c"] {
                try fixture.clone("volume/Applications/" + copy, of: "volume/Applications/file")
            }
        }
        try fixture.file("volume/Applications/plain", size: hasClones ? 2_000_000 : 10_000_000)
    }.space
}

@Test func theStrictBoundDoesNotExplainADoubleCountAsClones() throws {
    let correct = try measureAsStartupDisk(marksFirmlink: true)
    #expect(correct.unseen == .sharedBlocks(excess: correct.counted - correct.used))

    let doubled = try measureAsStartupDisk(marksFirmlink: false)
    #expect(doubled.counted > 2 * correct.counted - 1_000_000)
    // Kaba sınır bunu klon sayardı / The loose bound would have taken it for clones
    #expect(
        UnseenSpace(used: doubled.used, counted: doubled.counted, mayShareBlocks: 32_000_000)
            == .sharedBlocks(excess: doubled.counted - doubled.used))
    #expect(doubled.unseen == .mismatch(used: doubled.used, counted: doubled.counted))
}

/// Paylaşan dosya yokken kaba sınır zaten tutmaz; çift sayım yine de aranır ve yazılır
/// With no sharing file the loose bound fails anyway; the double count is still looked for
@Test func aDoubleCountIsLoggedWhereTheLooseBoundAlreadyFails() throws {
    let found = Mutex<[UInt64]>([])

    let doubled = try measureAsStartupDisk(marksFirmlink: false, hasClones: false) { excess in
        found.withLock { $0.append(excess) }
    }

    #expect(doubled.unseen == .mismatch(used: doubled.used, counted: doubled.counted))
    #expect(found.withLock { $0 } == [doubled.counted - doubled.used])
}

@Test func theUsedSpaceIsReadAgainAfterTheScan() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("volume")
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    sync()
    let scanner = scanner()
    let lease = lease(fixture, "volume")

    // İndirme kapalı değilken yol çözülmez bile / Without the policy not even the path is read
    var unprotected = scanner
    unprotected.downloadsAreDisabled = { false }
    #expect(VolumeMeasurement(lease, scanner: unprotected) == nil)

    let measurement = try #require(VolumeMeasurement(lease, scanner: scanner))
    try fixture.file("volume/written-meanwhile", size: 3_000_000)
    sync()
    let space = try measurement.finish(try scanner.scan(lease))

    #expect(space.usedChange >= 3_000_000)
    #expect(Int64(space.used) == Int64(measurement.usedBefore) + space.usedChange)
}

@Test func purgeableSpaceIsWhatImportantUsageAddsToTheFreeSpace() {
    #expect(Volumes.purgeable(important: 100, free: 40) == 60)
    #expect(Volumes.purgeable(important: 40, free: 100) == 0)
    #expect(Volumes.purgeable(important: 0, free: 40) == nil)
    #expect(Volumes.purgeable(important: nil, free: 40) == nil)
    #expect(Volumes.purgeable(important: 100, free: nil) == nil)
}

@Test func theOtherVolumesAreTheUnmeasuredOnesOfTheContainer() {
    func volume(_ mountPoint: String, _ source: String) -> MountedVolume {
        MountedVolume(mountPoint: mountPoint, source: source, fileSystem: "apfs", isLocal: true)
    }
    let system = volume("/", "/dev/disk3s1s1")
    let data = volume("/System/Volumes/Data", "/dev/disk3s5")
    let preboot = volume("/System/Volumes/Preboot", "/dev/disk3s2")
    let elsewhere = volume("/Volumes/Other", "/dev/disk5s1")
    let mounted = [system, preboot, data, elsewhere]

    #expect(
        VolumeMeasurement.volumes(of: "disk3", in: mounted, leftOutOf: [system, data])
            == [preboot])
    #expect(VolumeMeasurement.volumes(of: nil, in: mounted, leftOutOf: [system]).isEmpty)
}

@Test func clonesCountOnceInTheStrictBoundAndAFileCountsOnce() {
    func detail(_ inode: UInt64, _ size: UInt64, clone: UInt64) -> FileDetail {
        FileDetail(
            file: FileID(device: 1, inode: inode), allocated: size, privateSize: 0, cloneID: clone)
    }
    let files = [detail(1, 10, clone: 7), detail(2, 10, clone: 7), detail(3, 10, clone: 8)]

    #expect(CloneAudit.extraCopies(files) == 10)
    // Aynı dosyanın iki kez görülmesi klon değildir / The same file seen twice is not a clone
    #expect(CloneAudit.extraCopies(files + files) == 10)
}

@Test func onlyAWholeVolumeIsMeasured() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }

    #expect(VolumeMeasurement(lease(fixture)) == nil)
}

/// Yalnızca birim rakamlarını okur; hiçbir şey taranmaz.
/// Reads volume figures only; nothing is scanned.
@Test(.enabled(if: hasDataVolume, "needs the Data volume of a start-up disk"))
func theStartupDiskAddsSystemAndData() throws {
    // Bu test öteki testlerden önce de koşabilir / This test may run before any other
    DatalessPolicy.disableDownloads()
    let measurement = try #require(
        VolumeMeasurement(.forTesting(directory: URL(filePath: "/", directoryHint: .isDirectory))))
    let system = try #require(Volumes.usedSpace(at: "/"))
    let data = try #require(Volumes.usedSpace(at: dataVolume))

    // Arada yazılanlar için pay / Room for what is written in between
    #expect(measurement.usedBefore > max(system, data))
    #expect(measurement.usedBefore.distance(to: system + data).magnitude < 1_000_000_000)
}

@Test func theMountTableListsTheRootVolume() throws {
    let root = try #require(Volumes.volume(mountedAt: "/"))
    #expect(root.isLocal)
    #expect(Volumes.mounted().contains(root))
    #expect(Volumes.volume(mountedAt: "/usr") == nil)

    let apfs = MountedVolume(
        mountPoint: "/", source: "/dev/disk3s1s1", fileSystem: "apfs", isLocal: true)
    #expect(apfs.apfsContainer == "disk3")
    let other = MountedVolume(
        mountPoint: "/x", source: "map auto", fileSystem: "autofs", isLocal: true)
    #expect(other.apfsContainer == nil)
}
