import Darwin
import Foundation
import LeasedAccess
import ScanCore
import Synchronization
import TestSupport
import Testing
import VolumeInfo

@testable import TrashCore

private let systemVolume = MountedVolume(
    mountPoint: "/", source: "/dev/disk0", fileSystem: "apfs", isLocal: true)

/// Gerçek servis yalnızca `ImageFixture` içinde, testin kendi bağladığı imajda çalışır.
/// The real service runs only inside an `ImageFixture`, on an image the test itself mounted.
@Suite(.sharedVolumes) struct TrashServiceTests {
    // MARK: Olağan taşıma / Ordinary moves

    @Test(arguments: ["APFS", "HFS+"])
    func movesItemsAndKeepsTheirIdentity(fileSystem: String) throws {
        let fixture = try ImageFixture(fileSystem)
        defer { fixture.remove() }
        try fixture.file("full", size: 5_000)
        try fixture.file("empty")
        try fixture.directory("folder")
        try fixture.file("folder/inside", size: 10)
        try fixture.file("target", size: 10)
        try fixture.tree.symbolicLink(fixture.work + "/link", to: "target")
        try fixture.file("de\u{301}composed", size: 10)
        try fixture.directory("Some.app")
        try fixture.directory("Some.app/Contents")
        try fixture.file("Some.app/Contents/tool", size: 10)
        let paths = ["full", "empty", "folder", "link", "de\u{301}composed", "Some.app"]
        let inodes = try paths.map { try inode(fixture.path($0)) }

        let session = try fixture.session()
        for path in paths {
            #expect(try session.verdict(path) == .allowed, "\(path)")
        }
        let nodes = try paths.map(session.node)
        let items = session.service.review(nodes, in: session.scanned, lease: session.lease)
            .compactMap { $0.confirmed() }
        let report = session.service.move(items, lease: session.lease)

        #expect(report.movedNodes == nodes)
        for (index, entry) in report.entries.enumerated() {
            let destination = try #require(entry.outcome.destination).path(percentEncoded: false)
            #expect(destination.contains("/volume/.Trashes/"))
            #expect(try inode(destination) == inodes[index])
            #expect(!exists(fixture.path(paths[index])))
        }
        #expect(exists(fixture.path("target")))
    }

    @Test(arguments: ["ExFAT", "MS-DOS"].filter(MountedImage.canMount))
    func nothingIsMovedWithoutPersistentIDs(fileSystem: String) throws {
        let tree = try FixtureTree()
        try tree.directory("home")
        try tree.directory("volume")
        let image = try MountedImage(
            in: tree, image: "image.dmg", mountPoint: "volume", fileSystem: fileSystem)
        defer {
            try? image.eject()
            tree.remove()
        }
        try tree.file("volume/file", size: 10)
        // Taşıma çağrılsaydı hata verirdi / The move would fail if it were called
        let session = try Session(
            tree, "volume", environment: environment(home: tree.path("home")))
        #expect(try session.verdict("file") == .blocked(.unsupportedVolume))

        // Karar zorla izin olsa da taşıma yeniden denetler
        // Even with a forced verdict the move checks again
        let forced = TrashReview(
            node: try session.node("file"), in: session.scanned, verdict: .allowed)
        let outcomes = session.move([try #require(forced.confirmed())])
        #expect(outcomes == [.notMoved(.blocked(.unsupportedVolume))])
        #expect(exists(tree.path("volume/file")))
    }

    @Test func oneFailureDoesNotStopTheRest() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("read-only")
        try fixture.file("read-only/file", size: 10)
        try fixture.file("changes", size: 10)
        try fixture.file("good", size: 10)
        try #require(chmod(fixture.path("read-only"), 0o555) == 0)
        defer { chmod(fixture.path("read-only"), 0o755) }
        let session = try fixture.session()
        let items = try session.confirm("read-only/file", "changes", "good")
        try fixture.tree.overwrite(fixture.work + "/changes", count: 5)

        let outcomes = session.move(items)

        #expect(outcomes[0] == .notMoved(.failed(.permissionDenied)))
        #expect(outcomes[1] == .notMoved(.blocked(.notVerified(.changedSinceScan))))
        #expect(outcomes[2].destination != nil)
        #expect(exists(fixture.path("read-only/file")))
        #expect(exists(fixture.path("changes")))
    }

    @Test func anItemInsideAMovedFolderIsReportedWithIt() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("folder")
        try fixture.file("folder/file", size: 10)
        let session = try fixture.session()
        let outcomes = session.move(try session.confirm("folder", "folder/file"))
        #expect(outcomes[0].destination != nil)
        #expect(outcomes[1] == .movedWithEnclosingItem)
    }

    @Test func aReleasedLeaseStopsTheMove() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("file", size: 10)
        let session = try fixture.session()
        let items = try session.confirm("file")
        session.lease.release()
        #expect(session.move(items) == [.notMoved(.blocked(.notVerified(.accessEnded)))])
        #expect(try session.verdict("file") == .blocked(.notVerified(.accessEnded)))
        #expect(exists(fixture.path("file")))
    }

    /// Taşıma sürerken bırakılan kira: başlayan öğe biter, erişim ondan sonra sona erer, kalanlar
    /// taşınmaz
    /// A lease released during a move: the item under way is finished, the access ends after that
    /// and the rest is not moved
    @Test func aLeaseReleasedDuringAMoveEndsAfterIt() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("one", size: 10)
        try fixture.file("two", size: 10)
        let current = Mutex<AccessLease?>(nil)
        let endedEarly = Mutex<[Bool]>([])
        let trash = fixture.environment.moveToTrash
        fixture.environment.moveToTrash = { url in
            let lease = current.withLock { $0 }
            lease?.release()
            endedEarly.withLock { $0.append(lease?.hasEnded ?? true) }
            return try trash(url)
        }
        let session = try fixture.session()
        let items = try session.confirm("one", "two")
        current.withLock { $0 = session.lease }

        let outcomes = session.move(items)

        #expect(endedEarly.withLock { $0 } == [false])
        #expect(outcomes[0].destination != nil)
        #expect(outcomes[1] == .notMoved(.blocked(.notVerified(.accessEnded))))
        #expect(exists(fixture.path("two")))
        #expect(session.lease.hasEnded)
    }

    /// Sonuç, kira taşıma sırasında bırakılınca da doğru bildirilir
    /// The outcome is reported correctly even if the lease is released during the move
    @Test func aFailureAfterTheLeaseWasReleasedIsStillAFailure() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("file", size: 10)
        let current = Mutex<AccessLease?>(nil)
        fixture.environment.moveToTrash = { _ in
            current.withLock { $0?.release() }
            throw CocoaError(.fileWriteNoPermission)
        }
        let session = try fixture.session()
        let items = try session.confirm("file")
        current.withLock { $0 = session.lease }
        #expect(session.move(items) == [.notMoved(.failed(.permissionDenied))])
        #expect(session.lease.hasEnded)
    }

    @Test func theLeaseHasToBeForTheScannedLocation() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("file", size: 10)
        let session = try fixture.session()
        let items = try session.confirm("file")
        let other = AccessLease.forTesting(directory: URL(filePath: fixture.tree.path("home")))
        let outcomes = session.service.move(items, lease: other).entries.map(\.outcome)
        #expect(outcomes == [.notMoved(.blocked(.notVerified(.accessEnded)))])
    }

    // MARK: Birim ve konum / Volume and location

    @Test(arguments: [true, false])
    func aVolumeInsideTheFolderBlocksTheMove(isInMountTable: Bool) throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("outer")
        try fixture.directory("outer/inner")
        let session = try fixture.session()
        let items = try session.confirm("outer")
        try fixture.mountInside("outer/inner")
        if !isInMountTable {
            // Bağlama tablosu bir şey demese de yürüyüş görür
            // The walk sees it even when the mount table says nothing
            fixture.environment.mountedVolumes = { [systemVolume] }
        }
        let later = try fixture.session()
        let blocked = BlockReason.containsMountPoint("inner")
        #expect(try later.verdict("outer/inner") == .blocked(.mountPoint))
        #expect(try later.verdict("outer") == .blocked(blocked))
        // Taramadan sonra bağlanan birim de durdurur / So does one mounted after the scan
        let service = SystemTrashService(environment: fixture.environment)
        let outcomes = service.move(items, lease: session.lease).entries.map(\.outcome)
        #expect(outcomes == [.notMoved(.blocked(blocked))])
        #expect(exists(fixture.path("outer")))
    }

    @Test(arguments: Moment.allCases.dropFirst())
    func aVolumeThatAppearsDuringTheCheckBlocksTheMove(moment: Moment) throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("folder")
        let inner = fixture.path("folder/inner")
        let isMounted = Mutex(false)
        moment.run(in: &fixture.environment) { isMounted.withLock { $0 = true } }
        fixture.environment.mountedVolumes = {
            isMounted.withLock { $0 }
                ? [
                    systemVolume,
                    MountedVolume(
                        mountPoint: inner, source: "", fileSystem: "apfs", isLocal: true),
                ] : [systemVolume]
        }
        let session = try fixture.session()
        let outcomes = session.move(try session.confirm("folder"))
        #expect(outcomes == [.notMoved(.blocked(.containsMountPoint("inner")))])
        fixture.environment.mountedVolumes = { [] }
        #expect(
            try fixture.session().verdict("folder") == .blocked(.notVerified(.unexpectedLocation)))
    }

    /// Tek imajın kökü adım adım bir macOS kurulumuna benzetilir
    /// The root of one image is made to look like a macOS installation step by step
    @Test func systemFoldersAndMacOSOnAnExternalVolume() throws {
        let fixture = try ImageFixture(ownVolume: "APFS")
        defer { fixture.remove() }
        let tree = fixture.tree
        try tree.directory("volume/Library")
        try tree.file("volume/Library/file", size: 10)
        try fixture.file("file")
        let session = try Session(tree, "volume", environment: fixture.environment)
        #expect(try session.verdict("Library") == .blocked(.externalSystemFolder))
        #expect(try session.verdict("Library/file") == .blocked(.externalSystemFolder))
        #expect(try session.verdict(".Trashes") == .blocked(.alreadyInTrash))
        let root = session.service.review(
            [session.scanned.root], in: session.scanned, lease: session.lease)
        #expect(root.map(\.verdict) == [.blocked(.scannedLocation)])
        #expect(try fixture.session().verdict("file") == .allowed)

        try tree.file("volume/backup_manifest.plist", size: 1)
        #expect(try fixture.session().verdict("file") == .blocked(.backup))
        try tree.move("volume/backup_manifest.plist", to: "volume/other.plist")

        try tree.directory("volume/users")
        #expect(try fixture.session().verdict("file") == .blocked(.macOSInstallation))
        try tree.move("volume/users", to: "volume/System")
        #expect(try fixture.session().verdict("file") == .allowed)
        for folder in ["Library", "Library/CoreServices"] {
            try tree.directory("volume/System/" + folder)
        }
        try tree.file("volume/System/Library/CoreServices/SystemVersion.plist", size: 1)
        let items = try fixture.session().review("file")
        #expect(items.verdict == .blocked(.macOSInstallation))
        #expect(items.confirmed() == nil)
    }

    @Test(arguments: ["APFS", "HFS+"])
    func aVolumeThatIgnoresOwnershipAsksFirst(fileSystem: String) throws {
        let fixture = try ImageFixture(ownVolume: fileSystem, ignoresOwnership: true)
        defer { fixture.remove() }
        try fixture.file("file", size: 10)
        let session = try fixture.session()
        #expect(
            try session.verdict("file")
                == .needsConfirmation([Concern(kind: .unknownOwner, count: 1, examples: ["file"])]))
        #expect(session.move(try session.confirm("file"))[0].destination != nil)
    }

    @Test func aBackupOnAnExternalVolumeIsBlocked() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("folder")
        try fixture.directory("folder/Mac.sparsebundle")
        let session = try fixture.session()
        #expect(try session.verdict("folder") == .blocked(.backup))
        #expect(try session.verdict("folder/Mac.sparsebundle") == .blocked(.backup))
    }

    // MARK: Alt ağaç / Subtree

    @Test func theSubtreeAsksWithCountsAndExamples() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for folder in [
            "folder", "folder/deep", "folder/deep/Old.photoslibrary",
            "folder/deep/Old.photoslibrary/originals", "folder/Tool.app", "folder/closed",
        ] {
            try fixture.directory(folder)
        }
        for name in ["one", "two"] {
            try fixture.file("folder/deep/" + name, size: 10)
            try #require(
                chflags(fixture.path("folder/deep/" + name), UInt32(UF_IMMUTABLE)) == 0)
        }
        let systemFlags: [String: Int32] = [
            "restricted": SF_RESTRICTED, "undeletable": SF_NOUNLINK, "immutable": SF_IMMUTABLE,
            "vault": UF_DATAVAULT,
        ]
        for name in systemFlags.keys {
            try fixture.file("folder/" + name, size: 1)
        }
        try #require(chmod(fixture.path("folder/closed"), 0) == 0)
        defer { chmod(fixture.path("folder/closed"), 0o755) }
        fixture.environment.adjustStatus = { name, status in
            if let flag = systemFlags[name] {
                status.flags |= UInt32(bitPattern: flag)
            }
        }
        let application = fixture.path("folder/Tool.app")
        fixture.environment.runningApplications = {
            [RunningApplication(name: "Tool", path: application)]
        }
        let session = try fixture.session()
        guard case .needsConfirmation(let concerns) = try session.verdict("folder") else {
            Issue.record("no confirmation asked")
            return
        }
        #expect(
            concerns.map(\.kind) == [
                .photoLibrary, .runningApplication, .systemProtected, .locked, .unreadable,
            ])
        #expect(concerns[0].examples == ["deep/Old.photoslibrary"])
        #expect(concerns[1].examples == ["Tool"])
        #expect(Set(concerns[2].examples) == Set(systemFlags.keys))
        #expect(concerns[3].count == 2)
        #expect(Set(concerns[3].examples) == ["deep/one", "deep/two"])
        #expect(concerns[4].examples == ["closed"])
        #expect(try session.verdict("folder/deep/one") == .blocked(.locked))
        #expect(try session.verdict("folder/restricted") == .blocked(.systemProtected))
        #expect(
            try session.verdict("folder/deep/Old.photoslibrary/originals")
                == .blocked(.insidePackage))
        #expect(try session.verdict("folder/Tool.app").concernKinds == [.runningApplication])
    }

    @Test func thisApplicationAndWhatHoldsItAreBlocked() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("folder")
        try fixture.directory("folder/This.app")
        fixture.environment.applicationPath = fixture.path("folder/This.app")
        let session = try fixture.session()
        #expect(try session.verdict("folder/This.app") == .blocked(.thisApplication))
        #expect(try session.verdict("folder") == .blocked(.containsThisApplication))

        // Çalışırken taşınan uygulama açılıştaki kimliğinden tanınır
        // Moved while it runs, the application is known by its identity at launch
        fixture.environment.application = ApplicationIdentity(path: fixture.path("folder/This.app"))
        try fixture.directory("elsewhere")
        try fixture.tree.move(
            fixture.work + "/folder/This.app", to: fixture.work + "/elsewhere/Renamed.app")
        let later = try fixture.session()
        #expect(try later.verdict("elsewhere/Renamed.app") == .blocked(.thisApplication))
        #expect(try later.verdict("elsewhere") == .blocked(.containsThisApplication))
        // Eski yolu da korunmaya devam eder / Its old path stays protected too
        #expect(try later.verdict("folder") == .blocked(.containsThisApplication))
    }

    /// Başka aygıt numaralı bir görünümden çalışan uygulama
    /// An application running from a view with another device number
    @Test func aTranslocatedRunningApplicationIsFound() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("folder")
        try fixture.directory("folder/Tool.app")
        var application = RunningApplication(name: "Tool", path: "/no-such-folder/d/Tool.app")
        application.identity = ApplicationIdentity(
            key: FileKey(device: -1, inode: try inode(fixture.path("folder/Tool.app"))),
            isTranslocated: true)
        fixture.environment.runningApplications = { [application] in [application] }
        let session = try fixture.session()
        #expect(try session.verdict("folder/Tool.app").concernKinds == [.runningApplication])
        #expect(try session.verdict("folder").concernKinds == [.runningApplication])
    }

    @Test func syncedItemsAreFoundInTheItemAboveItAndBelowIt() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for folder in ["outer", "outer/synced", "outer/synced/inside", "plain"] {
            try fixture.directory(folder)
        }
        for file in ["outer/synced/inside/file", "outer/synced/file", "plain/evicted"] {
            try fixture.file(file, size: 1)
        }
        fixture.environment.syncState = { url in
            let isRoot = url.path(percentEncoded: false).hasSuffix("/outer/synced/")
            return SyncState(isSynced: isRoot, isShared: isRoot)
        }
        fixture.environment.adjustStatus = { name, status in
            if name == "evicted" {
                status.flags |= UInt32(SF_DATALESS)
            }
        }
        let session = try fixture.session()
        let both: [Concern.Kind] = [.synced, .sharedWithOthers]
        for path in ["outer", "outer/synced", "outer/synced/inside", "outer/synced/inside/file"] {
            #expect(try session.verdict(path).concernKinds == both, "\(path)")
        }
        #expect(
            try session.verdict("outer")
                == .needsConfirmation(
                    both.map { Concern(kind: $0, count: 1, examples: ["synced"]) }))
        #expect(try session.verdict("plain").concernKinds == [.synced])
        #expect(try session.verdict("plain/evicted").concernKinds == [.synced])

        // Eşzamanlanan klasörde tek başına paylaşılan dosya
        // A file shared on its own in a synced folder
        fixture.environment.syncState = { url in
            let path = url.path(percentEncoded: false)
            return SyncState(
                isSynced: path.hasSuffix("/outer/synced/"), isShared: path.hasSuffix("/synced/file")
            )
        }
        #expect(
            try fixture.session().verdict("outer")
                == .needsConfirmation([
                    Concern(kind: .synced, count: 1, examples: ["synced"]),
                    Concern(kind: .sharedWithOthers, count: 1, examples: ["synced/file"]),
                ]))
    }

    /// Eşzamanlama kökü taşınmaz, onu içeren klasör de; içindekiler ek onay ister
    /// A sync root is not moved, nor is a folder that holds one; what is inside asks first
    @Test func aSyncRootIsBlockedAndSoIsWhatHoldsIt() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for folder in ["outer", "outer/deep", "outer/deep/cloud", "outer/deep/cloud/inside"] {
            try fixture.directory(folder)
        }
        let isRoot = Mutex(true)
        fixture.environment.adjustStatus = { name, status in
            status.isSyncRoot = name == "cloud" && isRoot.withLock { $0 }
        }
        let session = try fixture.session()
        #expect(try session.verdict("outer/deep/cloud") == .blocked(.syncRoot))
        #expect(try session.verdict("outer/deep") == .blocked(.containsSyncRoot("cloud")))
        #expect(try session.verdict("outer") == .blocked(.containsSyncRoot("deep/cloud")))
        #expect(try session.verdict("outer/deep/cloud/inside").concernKinds == [.synced])

        // Onaydan sonra kök olan klasör de taşınmaz
        // A folder that became one after the confirmation is not moved either
        isRoot.withLock { $0 = false }
        let items = try session.confirm("outer")
        isRoot.withLock { $0 = true }
        #expect(
            session.move(items) == [.notMoved(.blocked(.containsSyncRoot("deep/cloud")))])
    }

    @Test func aReasonThatComesUpAfterTheConfirmationIsShownFirst() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("folder")
        let session = try fixture.session()
        let items = try session.confirm("folder")
        try fixture.directory("folder/New.photoslibrary")
        let outcomes = session.move(items)
        let concern = Concern(kind: .photoLibrary, count: 1, examples: ["New.photoslibrary"])
        #expect(outcomes == [.notMoved(.needsConfirmation([concern]))])
        // Yeniden gösterilip onaylanınca taşınır / Once shown and confirmed it is moved
        #expect(session.move(try session.confirm("folder"))[0].destination != nil)
    }

    /// Bir ad onaylanınca aynı adlı başka bir uygulama onaylanmış olmaz
    /// Confirming a name does not confirm another application of the same name
    @Test func anApplicationStartedDuringTheCheckIsFound() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for folder in ["folder", "folder/a", "folder/b", "folder/a/Tool.app", "folder/b/Tool.app"] {
            try fixture.directory(folder)
        }
        let first = RunningApplication(name: "Tool", path: fixture.path("folder/a/Tool.app"))
        // Yolu klasörün içini göstermeyen bir görünümden / From a view whose path is elsewhere
        var second = RunningApplication(name: "Tool", path: "/no-such-folder/d/Tool.app")
        second.identity = ApplicationIdentity(
            key: FileKey(device: -1, inode: try inode(fixture.path("folder/b/Tool.app"))),
            isTranslocated: true)
        let isLate = Mutex(false)
        fixture.environment.didInspect = { isLate.withLock { $0 = true } }
        fixture.environment.runningApplications = { [second] in
            isLate.withLock { $0 } ? [first, second] : [first]
        }
        let session = try fixture.session()
        let items = try session.confirm("folder")
        #expect(
            items[0].concerns == [
                Concern(kind: .runningApplication, count: 1, examples: ["Tool"])
            ])
        let both = Concern(kind: .runningApplication, count: 2, examples: ["Tool", "Tool"])
        #expect(session.move(items) == [.notMoved(.needsConfirmation([both]))])
    }

    /// Onaylanan okunamaz alt klasör, aynı adlı öğenin kendisini kapsamaz
    /// Confirming an unreadable folder inside does not cover the item of the same name
    @Test func anItemThatBecomesUnreadableIsAskedForAgain() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("same")
        try fixture.directory("same/same")
        try #require(chmod(fixture.path("same/same"), 0) == 0)
        defer {
            chmod(fixture.path("same"), 0o755)
            chmod(fixture.path("same/same"), 0o755)
        }
        let session = try fixture.session()
        let items = try session.confirm("same")
        try #require(chmod(fixture.path("same"), 0) == 0)
        let concern = Concern(kind: .unreadable, count: 1, examples: ["same"])
        #expect(session.move(items) == [.notMoved(.needsConfirmation([concern]))])
    }

    /// Düğüm numaraları ağaca özgüdür; iki taramadan gelen öğeler karışmaz
    /// Node numbers belong to a tree; items from two scans are not mixed up
    @Test func itemsOfTwoScansAreToldApart() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("b", size: 10)
        let first = try fixture.session()
        let old = try first.confirm("b")
        try fixture.file("a", size: 10)
        let second = try fixture.session()
        let new = try ["a", "b"].map { try second.confirm($0)[0] }
        let same = try #require(new.first { $0.node == old[0].node })
        let other = try #require(new.first { $0.node != old[0].node })
        // Aynı numaralı öğe başka bir dosyadır / The item of the same number is another file
        try #require(same.path != old[0].path)
        let outcomes = first.move(old + [same])
        #expect(outcomes.allSatisfy { $0.destination != nil })
        #expect(other.path == old[0].path)
    }

    /// Alt ağaç okunurken değişen her şey son denetimde görülür
    /// Whatever changes while the subtree is read is seen by the last check
    @Test func whatChangesDuringTheCheckIsAskedForAgain() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for folder in ["locked", "running", "running/Tool.app", "synced", "evicted"] {
            try fixture.directory(folder)
        }
        let isLate = Mutex(false)
        let locked = fixture.path("locked")
        let tool = fixture.path("running/Tool.app")
        defer { chflags(locked, 0) }
        fixture.environment.didInspect = {
            isLate.withLock { $0 = true }
            chflags(locked, UInt32(UF_IMMUTABLE))
        }
        fixture.environment.runningApplications = {
            isLate.withLock { $0 } ? [RunningApplication(name: "Tool", path: tool)] : []
        }
        fixture.environment.syncState = { url in
            SyncState(
                isSynced: isLate.withLock { $0 } && TrashCore.path(of: url).hasSuffix("/synced"))
        }
        fixture.environment.adjustStatus = { name, status in
            if name == "evicted", isLate.withLock({ $0 }) {
                status.flags |= UInt32(SF_DATALESS)
            }
        }
        func outcome(_ name: String) throws -> TrashOutcome {
            isLate.withLock { $0 = false }
            let session = try fixture.session()
            return session.move(try session.confirm(name))[0]
        }
        #expect(try outcome("locked") == .notMoved(.blocked(.locked)))
        let running = Concern(kind: .runningApplication, count: 1, examples: ["Tool"])
        #expect(try outcome("running") == .notMoved(.needsConfirmation([running])))
        let synced = Concern(kind: .synced, count: 1, examples: ["synced"])
        #expect(try outcome("synced") == .notMoved(.needsConfirmation([synced])))
        #expect(try outcome("evicted") == .notMoved(.blocked(.notVerified(.changedSinceScan))))
    }

    // MARK: Yarış: tarama ile taşıma arasında / Races: between the scan and the move

    /// Aygıt numarası ve inode aynı olsa da birim başka: onaylanan diskin yerine başkası takılmış
    /// Another volume although device number and inode are the same: the disk that was confirmed
    /// has been replaced
    @Test func anotherVolumeAtTheSamePlaceIsRefused() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.directory("folder")
        let session = try fixture.session()
        var target = try session.review("folder").target
        #expect(target.volumeID != nil)
        target.volumeID = UUID()
        let elsewhere = TrashReview(target: target, verdict: .allowed)
        let outcomes = session.move([try #require(elsewhere.confirmed())])
        #expect(outcomes == [.notMoved(.blocked(.notVerified(.changedSinceScan)))])
        #expect(exists(fixture.path("folder")))
    }

    /// Taramadan sonra aynı yere gerçekten başka bir disk takılır. Eski taramanın biriminden
    /// başka her şey yeni disktekiyle aynı olsa da öğe önerilmez.
    /// Another disk is really attached at the same place after the scan. The item is not offered
    /// even when everything but the volume of the old scan is as on the new disk.
    @Test func aDiskReplacedSinceTheScanIsBlockedInTheReview() throws {
        let fixture = try ImageFixture(ownVolume: "APFS")
        defer { fixture.remove() }
        try fixture.directory("folder")
        let old = try fixture.session()
        let node = try old.node("folder")
        #expect(try old.verdict("folder") == .allowed)
        let confirmed = try old.confirm("folder")

        try fixture.replaceVolume()
        try fixture.directory("folder")

        let changed = TrashVerdict.blocked(.notVerified(.changedSinceScan))
        #expect(try old.verdict("folder") == changed)
        #expect(old.move(confirmed) == [.notMoved(.blocked(.notVerified(.changedSinceScan)))])
        let new = try fixture.session()
        #expect(try new.verdict("folder") == .allowed)
        for volumeID in [old.scanned.volumeID(of: node), nil] {
            let tree = RelabelledTree(base: new.scanned, volumeID: volumeID)
            let reviews = new.service.review([try new.node("folder")], in: tree, lease: new.lease)
            #expect(reviews.map(\.verdict) == [changed])
        }
        #expect(exists(fixture.path("folder")))
    }

    enum Swap: CaseIterable {
        case symbolicLink, file, folder, parent, parentLink, contents, removal
    }

    /// Taşımadan önce, alt ağaç okununca ya da yalnızca son denetim kalmışken
    /// Before the move, once the subtree was read, or with only the last check left
    enum Moment: CaseIterable {
        case early, afterReading, last

        func run(in environment: inout TrashEnvironment, _ change: @escaping @Sendable () -> Void) {
            switch self {
            case .early: break
            case .afterReading: environment.didInspect = change
            case .last: environment.didRecheck = change
            }
        }
    }

    /// Bağlamak yavaştır, bu yüzden bütün durumlar tek imajda, ayrı klasörlerdedir
    /// Mounting is slow, so all cases share one image, in folders of their own
    @Test func aReplacedItemIsNotMoved() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for swap in Swap.allCases {
            for moment in Moment.allCases {
                try check(swap, moment, on: fixture)
            }
        }
    }

    private func check(_ swap: Swap, _ moment: Moment, on fixture: ImageFixture) throws {
        let folder = "\(swap)-\(moment)"
        for path in [folder, folder + "/aside", folder + "/parent"] {
            try fixture.directory(path)
        }
        try fixture.file(folder + "/parent/item", size: 10)
        let parent = fixture.path(folder + "/parent")
        let item = parent + "/item"
        let aside = fixture.path(folder + "/aside")
        let replace: @Sendable () -> Void = {
            switch swap {
            case .symbolicLink:
                rename(item, aside + "/item")
                symlink(aside + "/item", item)
            case .file:
                rename(item, aside + "/item")
                close(open(item, O_CREAT | O_WRONLY, 0o644))
            case .folder:
                rename(item, aside + "/item")
                mkdir(item, 0o755)
            case .parent:
                // Öğe aynı, klasörü başka / The same item in another folder
                rename(parent, aside + "/parent")
                mkdir(parent, 0o755)
                rename(aside + "/parent/item", item)
            case .parentLink:
                rename(parent, aside + "/parent")
                symlink(aside + "/parent", parent)
            case .contents:
                let descriptor = open(item, O_WRONLY | O_APPEND)
                write(descriptor, "x", 1)
                close(descriptor)
            case .removal:
                rename(item, aside + "/item")
            }
        }
        var environment = fixture.environment
        let trash = environment.moveToTrash
        let moveCount = Mutex(0)
        environment.moveToTrash = {
            moveCount.withLock { $0 += 1 }
            return try trash($0)
        }
        moment.run(in: &environment, replace)
        let session = try fixture.session(folder, environment: environment)
        let items = try session.confirm("parent/item")
        if moment == .early {
            replace()
        }

        let outcomes = session.move(items)

        let failure: InspectionFailure =
            switch swap {
            case .parentLink: .symbolicLinkInPath
            case .removal: .missing
            default: .changedSinceScan
            }
        #expect(
            outcomes == [.notMoved(.blocked(.notVerified(failure)))], "\(swap), \(moment)")
        #expect(moveCount.withLock { $0 } == 0)
        #expect(swap == .removal || exists(item))
    }

    // MARK: Uyuşmazlık: taşınan başka bir öğe / Mismatch: another item was moved

    /// Son denetimle taşıma arasına girer: öğeyi kenara alır, yerine başkasını koyar ve onu
    /// taşıtır. `afterwards` taşımadan sonra çalışır.
    /// Gets in between the last check and the move: puts the item aside and another in its place,
    /// which is then moved. `afterwards` runs after the move.
    private func intruding(
        _ environment: TrashEnvironment, aside: String, isFolder: Bool = false,
        afterwards: @escaping @Sendable (String) -> Void = { _ in }
    ) -> TrashEnvironment {
        var environment = environment
        let trash = environment.moveToTrash
        environment.moveToTrash = { url in
            let path = TrashCore.path(of: url)
            rename(path, aside)
            if isFolder {
                mkdir(path, 0o755)
                mkdir(path + "/below", 0o755)
            } else {
                close(open(path, O_CREAT | O_WRONLY, 0o644))
            }
            let result = try trash(url)
            afterwards(path)
            return result
        }
        return environment
    }

    @Test(arguments: ["APFS", "HFS+"])
    func anotherItemThatWasMovedIsPutBack(fileSystem: String) throws {
        let fixture = try ImageFixture(fileSystem)
        defer { fixture.remove() }
        // Sistemin gerçek yanıtı da geri koymaya izin vermelidir
        // The real answer of the system has to allow putting back too
        fixture.environment.syncState = TrashEnvironment.askForSyncState
        for isFolder in [false, true] {
            let folder = "\(isFolder)"
            try fixture.directory(folder)
            let name = "item-" + UUID().uuidString
            if isFolder {
                try fixture.directory(folder + "/" + name)
            } else {
                try fixture.file(folder + "/" + name, size: 10)
            }
            try fixture.file(folder + "/next", size: 10)
            let original = try inode(fixture.path(folder + "/" + name))
            let aside = fixture.path("aside-\(isFolder)")
            let session = try fixture.session(
                folder,
                environment: intruding(fixture.environment, aside: aside, isFolder: isFolder))

            let outcomes = session.move(try session.confirm(name, "next"))

            #expect(outcomes == [.otherItemPutBack, .notMoved(.stoppedEarlier)])
            #expect(try inode(aside) == original)
            #expect(try inode(fixture.path(folder + "/" + name)) != original)
            #expect(exists(fixture.path(folder + "/next")))
            #expect(!exists(fixture.tree.path("volume/.Trashes/\(getuid())/" + name)))
        }
    }

    @Test func aFolderIsPutBackAfterTheLeaseWasReleased() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        let name = "item-" + UUID().uuidString
        try fixture.directory(name)
        let current = Mutex<AccessLease?>(nil)
        let environment = intruding(
            fixture.environment, aside: fixture.path("aside"), isFolder: true
        ) { _ in current.withLock { $0?.release() } }
        let session = try fixture.session(environment: environment)
        let items = try session.confirm(name)
        current.withLock { $0 = session.lease }
        #expect(session.move(items) == [.otherItemPutBack])
        #expect(exists(fixture.path(name + "/below")))
    }

    @Test func nothingIsPutBackOverAnotherItem() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("item", size: 10)
        let environment = intruding(fixture.environment, aside: fixture.path("aside")) { path in
            let descriptor = open(path, O_CREAT | O_WRONLY | O_EXCL, 0o644)
            write(descriptor, "new", 3)
            close(descriptor)
        }
        let session = try fixture.session(environment: environment)
        let outcomes = session.move(try session.confirm("item"))
        guard case .otherItemInTrash(let location, .oldPathOccupied) = outcomes[0] else {
            Issue.record("\(outcomes)")
            return
        }
        #expect(exists(TrashCore.path(of: location)))
        let content = FileManager.default.contents(atPath: fixture.path("item"))
        #expect(content == Data("new".utf8))
    }

    @Test func nothingIsPutBackIntoAnotherFolder() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for folder in ["replaced", "closed"] {
            try fixture.directory(folder)
            try fixture.file(folder + "/item", size: 10)
        }
        func obstacle(
            _ folder: String, _ change: @escaping @Sendable () -> Void
        ) throws -> PutBackObstacle? {
            let environment = intruding(
                fixture.environment, aside: fixture.path("aside-" + folder)
            ) { _ in change() }
            let session = try fixture.session(environment: environment)
            let outcome = session.move(try session.confirm(folder + "/item"))[0]
            guard case .otherItemInTrash(let location, let obstacle) = outcome else {
                Issue.record("\(folder): \(outcome)")
                return nil
            }
            #expect(exists(TrashCore.path(of: location)))
            return obstacle
        }
        let replaced = fixture.path("replaced")
        let moved = fixture.path("moved")
        let first = try obstacle("replaced") {
            rename(replaced, moved)
            mkdir(replaced, 0o755)
        }
        #expect(first == .oldFolderChanged)
        #expect(!exists(replaced + "/item"))
        let closed = fixture.path("closed")
        defer { chmod(closed, 0o755) }
        #expect(try obstacle("closed") { chmod(closed, 0o555) } == .failed(code: EACCES))
    }

    /// Doğru öğe taşınmış, sepette sonradan yeri değişmiş; oradaki başka öğeye dokunulmaz
    /// The right item was moved and then changed its place in the Trash; the other item there is
    /// left alone
    @Test func anUnrelatedItemInTheTrashIsLeftAlone() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        let name = "item-" + UUID().uuidString
        try fixture.file(name, size: 10)
        let trash = fixture.environment.moveToTrash
        fixture.environment.moveToTrash = { url in
            let result = try trash(url)
            if let path = result.map(TrashCore.path(of:)) {
                rename(path, path + "-later")
                close(open(path, O_CREAT | O_WRONLY | O_EXCL, 0o644))
            }
            return result
        }
        let session = try fixture.session()
        let outcome = session.move(try session.confirm(name))[0]
        guard case .uncertain(let location?) = outcome else {
            Issue.record("\(outcome)")
            return
        }
        #expect(location.lastPathComponent == name + "-later")
        #expect(!exists(fixture.path(name)))
    }

    /// Sepete bakma izni yoksa öğenin yeri, izlenen tanıtıcısından doğrulanır
    /// Without permission to look into the Trash the place of the item is verified by the
    /// descriptor that follows it
    @Test func aMoveIntoATrashThatCannotBeReadIsVerified() throws {
        let fixture = try ImageFixture(ownVolume: "APFS")
        let folder = fixture.tree.path("volume/.Trashes/\(getuid())")
        defer {
            chmod(folder, 0o700)
            fixture.remove()
        }
        try fixture.file("item", size: 10)
        let trash = fixture.environment.moveToTrash
        fixture.environment.moveToTrash = { url in
            let result = try trash(url)
            chmod(folder, 0)
            return result
        }
        let session = try fixture.session()
        let outcome = session.move(try session.confirm("item"))[0]
        #expect(!exists(folder + "/item"))
        #expect(outcome.destination?.lastPathComponent == "item")
        chmod(folder, 0o700)
        #expect(exists(folder + "/item"))
    }

    /// Sepetten hemen silinen öğe "taşındı" diye gösterilmez
    /// An item that is gone from the Trash at once is not shown as "moved"
    @Test func anItemThatIsGoneFromTheTrashIsUncertain() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        let name = "item-" + UUID().uuidString
        try fixture.file(name, size: 10)
        let trash = fixture.environment.moveToTrash
        fixture.environment.moveToTrash = { url in
            let result = try trash(url)
            _ = result.map { unlink(TrashCore.path(of: $0)) }
            return result
        }
        let session = try fixture.session()
        guard case .uncertain = session.move(try session.confirm(name))[0] else {
            Issue.record("the item is gone but was reported as moved")
            return
        }
    }

    enum SyncedPart: CaseIterable {
        case item, folderAbove, below, unreadableBelow
    }

    @Test func anItemThatMayBeSyncedIsNeverPutBack() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        for part in SyncedPart.allCases {
            try check(part, on: fixture)
        }
    }

    private func check(_ part: SyncedPart, on fixture: ImageFixture) throws {
        let folder = "\(part)"
        let name = "item-\(part)-" + UUID().uuidString
        try fixture.directory(folder)
        try fixture.directory(folder + "/" + name)
        let isMoved = Mutex(false)
        let below = fixture.tree.path("volume/.Trashes/\(getuid())/\(name)/below")
        defer { chmod(below, 0o755) }
        var environment = intruding(
            fixture.environment, aside: fixture.path("aside-\(part)"), isFolder: true
        ) { _ in
            isMoved.withLock { $0 = true }
            if part == .unreadableBelow {
                chmod(below, 0)
            }
        }
        environment.syncState = { url in
            let path = TrashCore.path(of: url)
            let isMoved = isMoved.withLock { $0 }
            let isSynced =
                switch part {
                case .item: isMoved && path.hasSuffix("/" + name)
                case .folderAbove: isMoved && path.hasSuffix("/folderAbove")
                case .below: isMoved && path.hasSuffix("/below")
                case .unreadableBelow: false
                }
            return SyncState(isSynced: isSynced)
        }
        let session = try fixture.session(folder, environment: environment)
        let outcomes = session.move(try session.confirm(name))
        guard case .otherItemInTrash(let location, .mayBeSynced) = outcomes[0] else {
            Issue.record("\(part): \(outcomes)")
            return
        }
        #expect(exists(TrashCore.path(of: location)))
        #expect(!exists(fixture.path(folder + "/" + name)))
    }

    @Test func aMoveThatCannotBeVerifiedStopsTheWork() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("item", size: 10)
        try fixture.file("next", size: 10)
        let trash = fixture.environment.moveToTrash
        fixture.environment.moveToTrash = { url in
            _ = try trash(url)
            return nil
        }
        let session = try fixture.session()
        let outcomes = session.move(try session.confirm("item", "next"))
        guard case .uncertain(let location?) = outcomes[0] else {
            Issue.record("\(outcomes)")
            return
        }
        #expect(location.path(percentEncoded: false).contains("/.Trashes/"))
        #expect(outcomes[1] == .notMoved(.stoppedEarlier))
    }

    /// Hata bildiren ama öğeyi yerinden eden bir taşıma "taşınmadı" diye gösterilmez
    /// A move that reports an error but did take the item away is not shown as "not moved"
    @Test func anErrorAfterTheItemHasGoneIsUncertain() throws {
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try fixture.file("item", size: 10)
        let trash = fixture.environment.moveToTrash
        fixture.environment.moveToTrash = { url in
            _ = try trash(url)
            throw CocoaError(.fileWriteUnknown)
        }
        let session = try fixture.session()
        guard case .uncertain(.some) = session.move(try session.confirm("item"))[0] else {
            Issue.record("the item is gone but was reported as not moved")
            return
        }
    }

    // MARK: Emniyet / The guard of the tests

    @Test func theGuardRefusesWhatIsNotOnAnImage() throws {
        let tree = try FixtureTree()
        defer { tree.remove() }
        try tree.directory("plain")
        // Bağlama noktası olmayan klasörün sepeti sorulmadan reddedilir
        // A folder that is no mount point is refused before its Trash is asked for
        #expect(throws: TrashOutsideImage.self) { try ImageTrash(root: tree.path("plain")) }
        let fixture = try ImageFixture()
        defer { fixture.remove() }
        try tree.file("outside", size: 1)
        let outside = URL(filePath: tree.path("outside"))
        #expect(throws: TrashOutsideImage.self) {
            _ = try ImageTrash(root: fixture.tree.path("volume")).move(outside)
        }
        #expect(exists(tree.path("outside")))
    }
}

// MARK: Hata eşlemesi / Mapping of errors

@Test func systemErrorsGetATypedReason() {
    #expect(MoveFailure(CocoaError(.fileWriteNoPermission)) == .permissionDenied)
    #expect(MoveFailure(CocoaError(.fileWriteVolumeReadOnly)) == .readOnlyVolume)
    #expect(MoveFailure(CocoaError(.featureUnsupported)) == .noTrashOnVolume)
    #expect(MoveFailure(POSIXError(.EPERM)) == .permissionDenied)
    #expect(
        MoveFailure(CocoaError(.fileWriteUnknown))
            == .other(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError))
}
