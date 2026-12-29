import Darwin
import Foundation
import ScanCore
import Testing

@testable import TrashCore

/// Uydurma bir Mac. Kimlikler katlanmış yoldan üretilir: aynı klasörün her yazımı aynı kimliği
/// alır.
/// A made-up Mac. Identities come from the folded path: every spelling of a folder has the same.
private struct World {
    static let users = "/" + "Users"
    static let home = users + "/sample"
    static let external = "/Volumes/Stick"

    var volume = VolumeFacts(
        mountPoint: "/System/Volumes/Data", fileSystem: "apfs", id: UUID())
    var places = PlaceFacts(
        userID: 501, homePath: World.home, homeKey: World.key(World.home))

    init() {
        let library = Self.home + "/Library"
        places.libraryKey = Self.key(library)
        places.keychainsKey = Self.key(library + "/Keychains")
        places.syncParentKeys = Set(
            PlaceFacts.syncParents.map { Self.key(library + "/" + $0) })
        places.trashKeys = [Self.key(Self.home + "/.Trash")]
        places.protectedFolders = Set(
            PlaceFacts.standardHomeFolders.map { Self.key(Self.home + "/" + $0) })
        places.allowedPlaces = PlaceFacts.startupPlaces.map {
            PlaceFacts.AllowedPlace(
                path: $0.path, key: Self.key("/" + $0.path.joined(separator: "/")),
                concern: $0.concern)
        }
        places.applications = [ApplicationIdentity(key: Self.key("/Applications/This.app"))]
    }

    static func onExternal(_ change: (inout VolumeFacts) -> Void = { _ in }) -> World {
        var world = World()
        world.volume.mountPoint = external
        change(&world.volume)
        return world
    }

    static func key(_ path: String) -> FileKey {
        let names = PathComponents(path)!.names.map(NameFolding.fold)
        let device: Int32 = names.starts(with: ["volumes", "stick"]) ? 2 : 1
        let hash = names.joined(separator: "/").utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
        return FileKey(device: device, inode: hash)
    }

    func item(_ path: String) -> ItemFacts {
        let names = PathComponents(path)!.names
        let mount = PathComponents(volume.mountPoint)!.names.count
        let ancestors = (mount..<max(names.count, mount)).map { depth in
            AncestorFacts(key: Self.key("/" + names.prefix(depth).joined(separator: "/")))
        }
        return ItemFacts(
            path: path, key: Self.key(path), kind: .file, owner: 501, ancestors: ancestors)
    }

    func verdict(
        _ path: String, contents: ContentsFacts = ContentsFacts(),
        _ change: (inout ItemFacts) -> Void = { _ in }
    ) -> TrashVerdict {
        var item = item(path)
        change(&item)
        return TrashPolicy.verdict(for: item, contents: contents, on: volume, places: places)
    }

    func inHome(_ relative: String) -> TrashVerdict { verdict(Self.home + "/" + relative) }
    func onStick(_ relative: String) -> TrashVerdict { verdict(Self.external + "/" + relative) }
}

// MARK: İzin listesi / The allow list

@Test(arguments: ["Projects", "Projects/notes.txt", "Documents/report.txt", "Pictures/a/b.jpg"])
func itemsInTheHomeFolderAreAllowed(path: String) {
    #expect(World().inHome(path) == .allowed)
}

@Test(arguments: [
    "/Applications/Some.app", "/Applications/Folder/Some.app", "/Users/Shared/file",
    "/System/Volumes/Data/Applications/Some.app",
])
func applicationsAndSharedItemsAreAllowed(path: String) {
    #expect(World().verdict(path) == .allowed)
}

@Test(arguments: ["/opt/homebrew/Cellar", "/usr/local/bin/tool"])
func installedToolsNeedConfirmation(path: String) {
    #expect(World().verdict(path).concernKinds == [.installedTools])
}

@Test(arguments: ["Library/Caches/thing", "Library/Application Support/App/data", "library/x/y"])
func theSecondLevelOfTheLibraryNeedsConfirmation(path: String) {
    #expect(World().inHome(path).concernKinds == [.insideLibrary])
}

@Test(arguments: [".ssh", ".ssh/id", ".gnupg/keys/one", ".zshrc", ".\u{301}odd/file"])
func dotItemsAtTheHomeRootNeedConfirmationWithWhatIsInside(path: String) {
    #expect(World().inHome(path).concernKinds == [.hiddenHomeItem])
}

@Test func dotItemsDeeperInTheHomeFolderAreOrdinary() {
    #expect(World().inHome("Projects/.git") == .allowed)
}

@Test(arguments: ["Photos.photoslibrary", "Pictures/PHOTOS.PhotosLibrary"])
func photoLibrariesNeedConfirmation(path: String) {
    #expect(World().inHome(path).concernKinds == [.photoLibrary])
}

@Test func itemsOnAnExternalVolumeAreAllowedIfTheUserOwnsThem() {
    let world = World.onExternal()
    #expect(world.onStick("folder/file") == .allowed)
    #expect(world.verdict(World.external + "/file") { $0.owner = 502 } == .blocked(.notOwned))
    #expect(world.verdict(World.external + "/file") { $0.owner = 0 } == .blocked(.notOwned))
}

@Test func aVolumeThatIgnoresOwnershipNeedsConfirmation() {
    let world = World.onExternal { $0.ignoresOwnership = true }
    #expect(world.onStick("file").concernKinds == [.unknownOwner])
    // Bildirilen sahip bir şey söylemez / The reported owner says nothing
    #expect(
        world.verdict(World.external + "/file") { $0.owner = 99 }.concernKinds == [.unknownOwner])
}

@Test func allReasonsAreCollected() throws {
    var contents = ContentsFacts()
    contents.add(.locked, "a/locked")
    contents.add(.photoLibrary, "a/One.photoslibrary")
    let verdict = World().verdict(
        World.home + "/.hidden.photoslibrary", contents: contents
    ) { $0.sync = SyncState(isSynced: true, isShared: true) }
    guard case .needsConfirmation(let concerns) = verdict else {
        Issue.record("\(verdict)")
        return
    }
    #expect(
        concerns.map(\.kind) == [
            .synced, .sharedWithOthers, .photoLibrary, .hiddenHomeItem, .locked,
        ])
    #expect(
        concerns[2]
            == Concern(
                kind: .photoLibrary, count: 2,
                examples: [".hidden.photoslibrary", "a/One.photoslibrary"]))
}

@Test(arguments: ["CloudStorage/Provider", "Mobile Documents/com~apple~CloudDocs"])
func cloudFoldersAreBlockedAndWhatIsInThemAsksFirst(folder: String) {
    #expect(
        World().inHome("Library/" + folder + "/file").concernKinds == [.synced, .insideLibrary])
    #expect(World().inHome("Library/" + folder) == .blocked(.syncRoot))
    // Yazımı farklı, kimliği tanınmayan klasör / Spelled differently, with an unknown identity
    var world = World()
    world.places.syncParentKeys = []
    #expect(world.inHome(("Library/" + folder).uppercased()) == .blocked(.syncRoot))
    // Yalnızca kimliği tanınan klasör / Known by its identity only
    let parent = "/Library/" + folder.split(separator: "/")[0]
    let moved = World().verdict(World.home + "/Elsewhere/item") {
        $0.ancestors[3].key = World.key(World.home + parent)
    }
    #expect(moved == .blocked(.syncRoot))
}

@Test func theMarkOfTheSystemMakesASyncRootAnywhere() {
    #expect(
        World().verdict(World.home + "/Projects") {
            $0.isSyncRoot = true
            $0.flags = UInt32(UF_IMMUTABLE)
        } == .blocked(.syncRoot))
    #expect(
        World.onExternal().verdict(World.external + "/cloud") { $0.isSyncRoot = true }
            == .blocked(.syncRoot))
}

@Test func theCloudFolderAddsTheWarningByItsIdentityToo() {
    // Kimliğinden de tanınır / It is known by its identity too
    let verdict = World().verdict(World.home + "/Elsewhere/Provider/file") {
        $0.ancestors[3].key = World.key(World.home + "/Library/CloudStorage")
    }
    #expect(verdict.concernKinds == [.synced])
}

// MARK: Engeller / Blocks

@Test(arguments: [
    "/Library/Caches/x", "/private/var/log/x", World.users + "/other", World.users + "/other/file",
    "/System/Library/x", "/System/Volumes/Data/stray", "/etc", "/opt/other/x", "/usr/bin/tool",
    "/usr/localx/y", "/ApplicationsOld/Some.app", World.users + "/Shared2/file",
])
func everythingElseOnTheStartupDiskIsBlocked(path: String) {
    #expect(World().verdict(path) == .blocked(.outsideAllowedLocations))
}

@Test func aPathThatOnlyStartsLikeTheHomeFolderIsBlocked() {
    #expect(World().verdict(World.home + "2/file") == .blocked(.outsideAllowedLocations))
    #expect(World().verdict(World.home + " /file") == .blocked(.outsideAllowedLocations))
}

@Test(arguments: [
    "/Applications", "/applications", "/Users/Shared", "/opt/homebrew", "/opt", "/usr/local",
    "/System/Volumes/Data/Applications", "/Users",
])
func theAllowedPlacesThemselvesAreBlocked(path: String) {
    #expect(World().verdict(path) == .blocked(.protectedFolder))
}

@Test func volumeRootsAreBlocked() {
    #expect(World().verdict("/") == .blocked(.volumeRoot))
    #expect(World().verdict("/System/Volumes/Data") == .blocked(.volumeRoot))
    #expect(World.onExternal().verdict(World.external) == .blocked(.volumeRoot))
    // Aynı kök başka bir yoldan / The same root by another path
    let verdict = World.onExternal().verdict(World.external + "/x") {
        $0.key = $0.ancestors[0].key
    }
    #expect(verdict == .blocked(.volumeRoot))
}

@Test func theHomeFolderAndItsStandardFoldersAreBlocked() {
    #expect(World().verdict(World.home) == .blocked(.protectedFolder))
    for name in PlaceFacts.standardHomeFolders {
        #expect(World().inHome(name) == .blocked(.protectedFolder), "\(name)")
        #expect(World().inHome(name.uppercased()) == .blocked(.protectedFolder), "\(name)")
    }
}

@Test func theLibraryIsProtected() {
    #expect(World().inHome("Library/Caches") == .blocked(.libraryFolder))
    #expect(World().inHome("LIBRARY/Preferences") == .blocked(.libraryFolder))
    #expect(World().inHome("Library/Keychains") == .blocked(.keychains))
    #expect(World().inHome("Library/Keychains/login") == .blocked(.keychains))
    #expect(World().inHome("library/KEYCHAINS/a/b") == .blocked(.keychains))
}

/// `ſ` ve sıfır genişlikli karakterler HFS+ ve APFS'te aynı klasörü açabilir
/// `ſ` and zero-width characters can open the same folder on HFS+ and APFS
@Test(arguments: [
    "Library/Keychain\u{17F}/login", "Lib\u{200C}rary/Keychains/login",
    "\u{FEFF}Library/Keychains",
])
func oddSpellingsDoNotGetPastAProtection(path: String) {
    // Kimlik de başka görünsün; yalnızca ad kalsın
    // The identity differs too, so only the name is left
    let verdict = World().verdict(World.home + "/" + path) { item in
        for index in item.ancestors.indices.dropFirst(3) {
            item.ancestors[index].key.inode ^= 1
        }
        item.key.inode ^= 1
    }
    #expect(verdict == .blocked(.keychains))
}

@Test func composedAndDecomposedSpellingsOfTheHomeFolder() {
    let composed = World.users + "/jos\u{E9}"
    let decomposed = World.users + "/jose\u{301}"
    var world = World()
    world.places.homePath = composed
    world.places.homeKey = World.key(composed)
    #expect(world.verdict(composed + "/file") == .allowed)
    // Korur ama izin vermez / It protects, but does not allow
    #expect(world.verdict(decomposed + "/file") == .blocked(.outsideAllowedLocations))
    #expect(world.verdict(decomposed + "/Library/Keychains/x") == .blocked(.keychains))
    #expect(world.verdict(decomposed) == .blocked(.protectedFolder))
}

/// Diskteki yazım her zaman tanıtıcıdan okunur; başka yazım izin listesinde değildir
/// The spelling on disk always comes from the descriptor; any other is not on the allow list
@Test(arguments: ["/applications/Some.app", "/USERS/SHARED/file", "/usr/LOCAL/bin"])
func anotherCaseIsNotAllowed(path: String) {
    #expect(World().verdict(path) == .blocked(.outsideAllowedLocations))
}

@Test func anAllowedPathNeedsTheRightIdentityToo() {
    let application = World().verdict("/Applications/Some.app") { $0.ancestors[1].key.inode ^= 1 }
    #expect(application == .blocked(.outsideAllowedLocations))
    let inHome = World().verdict(World.home + "/file") { $0.ancestors[2].key.inode ^= 1 }
    #expect(inHome == .blocked(.outsideAllowedLocations))
}

@Test func protectedFoldersAreKnownByTheirIdentity() {
    func verdict(as original: String) -> TrashVerdict {
        World().verdict(World.home + "/Projects/link") { $0.key = World.key(original) }
    }
    #expect(verdict(as: World.home + "/Documents") == .blocked(.protectedFolder))
    #expect(verdict(as: World.home) == .blocked(.protectedFolder))
    #expect(verdict(as: "/Applications") == .blocked(.protectedFolder))
    #expect(verdict(as: World.home + "/.Trash") == .blocked(.alreadyInTrash))
    #expect(verdict(as: World.home + "/Library/Keychains") == .blocked(.keychains))
    #expect(verdict(as: "/Applications/This.app") == .blocked(.thisApplication))
    let inside = World().verdict(World.home + "/Projects/link/file") {
        $0.ancestors[4].key = World.key(World.home + "/Library")
    }
    #expect(inside == .blocked(.libraryFolder))
}

@Test func whatIsInTheTrashIsBlocked() {
    #expect(World().inHome(".Trash") == .blocked(.alreadyInTrash))
    #expect(World().inHome(".Trash/file") == .blocked(.alreadyInTrash))
    #expect(World().inHome(".trash/folder/file") == .blocked(.alreadyInTrash))
    #expect(World.onExternal().onStick(".Trashes/501/file") == .blocked(.alreadyInTrash))
    // Bulut klasörünün kendi sepeti / The Trash of a cloud folder
    let cloud = "Library/Mobile Documents/com~apple~CloudDocs/.Trash"
    #expect(World().inHome(cloud) == .blocked(.alreadyInTrash))
    #expect(World().inHome(cloud + "/file") == .blocked(.alreadyInTrash))
}

@Test func thisApplicationIsKnownByItsPathToo() {
    var world = World()
    world.places.applicationPath = "/Applications/Folder/Other.app"
    #expect(world.verdict("/Applications/folder/OTHER.app") == .blocked(.thisApplication))
    #expect(world.verdict("/Applications/Folder") == .blocked(.containsThisApplication))
    #expect(world.verdict("/Applications/Folder/Another.app") == .allowed)
}

/// macOS indirilen uygulamayı başka aygıt numaralı bir görünümden çalıştırabilir
/// macOS may run a downloaded application from a view with another device number
@Test func aTranslocatedApplicationIsKnownByItsInode() {
    let path = World.home + "/Downloads/Thing.app"
    var world = World()
    let inode = World.key(path).inode
    world.places.applications = [
        ApplicationIdentity(key: FileKey(device: 77, inode: inode), isTranslocated: true)
    ]
    #expect(world.verdict(path) == .blocked(.thisApplication))
    // Finder'da adı değiştirilmiş olabilir / It may have been renamed in Finder
    let renamed = world.verdict(World.home + "/Downloads/Else") { $0.key.inode = inode }
    #expect(renamed == .blocked(.thisApplication))
    world.places.applications[0].isTranslocated = false
    #expect(world.verdict(path) == .allowed)
}

@Test func itemFlagsBlock() {
    func verdict(_ flag: Int32) -> TrashVerdict {
        World().verdict(World.home + "/file") { $0.flags = UInt32(bitPattern: flag) }
    }
    for flag in [SF_RESTRICTED, SF_NOUNLINK, SF_IMMUTABLE, UF_DATAVAULT] {
        #expect(verdict(Int32(flag)) == .blocked(.systemProtected))
    }
    #expect(verdict(Int32(UF_IMMUTABLE)) == .blocked(.locked))
    #expect(verdict(Int32(SF_FIRMLINK)) == .blocked(.firmlink))
    #expect(verdict(Int32(UF_HIDDEN)) == .allowed)
}

@Test func mountPointsAndLinkedFoldersAreBlocked() {
    let path = World.home + "/folder"
    #expect(World().verdict(path) { $0.isMountPoint = true } == .blocked(.mountPoint))
    #expect(World().verdict(path) { $0.key.device = 9 } == .blocked(.mountPoint))
    #expect(World().verdict(path) { $0.isLinkedFolder = true } == .blocked(.linkedFolder))
    #expect(
        World().verdict(path) { $0.scanBlock = .otherSystemData } == .blocked(.otherSystemData))
}

@Test func thePartsOfAPackageAreBlocked() {
    #expect(World().verdict("/Applications/Some.app/Contents") == .blocked(.insidePackage))
    #expect(
        World().inHome("Pictures/Photos.photoslibrary/originals/a.heic") == .blocked(.insidePackage)
    )
    let flagged = World().verdict(World.home + "/Document.odd/part") {
        $0.ancestors[3].isPackage = true
    }
    #expect(flagged == .blocked(.insidePackage))
}

@Test func volumesThatCannotBeTrusted() {
    func verdict(_ change: (inout VolumeFacts) -> Void) -> TrashVerdict {
        World.onExternal(change).onStick("file")
    }
    #expect(verdict { $0.isLocal = false } == .blocked(.networkVolume))
    #expect(verdict { $0.isReadOnly = true } == .blocked(.readOnlyVolume))
    #expect(verdict { $0.isSnapshot = true } == .blocked(.systemVolume))
    #expect(verdict { $0.hasPersistentIDs = false } == .blocked(.unsupportedVolume))
    #expect(verdict { $0.fileSystem = "exfat" } == .blocked(.unsupportedVolume))
    #expect(verdict { $0.id = nil } == .blocked(.unsupportedVolume))
    #expect(verdict { $0.hasMacOS = true } == .blocked(.macOSInstallation))
    var preboot = World()
    preboot.volume.mountPoint = "/System/Volumes/Preboot"
    #expect(preboot.verdict("/System/Volumes/Preboot/x") == .blocked(.systemVolume))
}

@Test(arguments: [
    "Library", "Library/x", "System/x", "Users/someone/file", "users/x", ".Spotlight-V100",
    ".fseventsd/x", ".DocumentRevisions-V100", ".anything",
])
func systemFoldersOfAnExternalVolumeAreBlocked(path: String) {
    #expect(World.onExternal().onStick(path) == .blocked(.externalSystemFolder))
}

@Test(arguments: [
    "Backups.backupdb", "backups.BACKUPDB/Mac/x", "a/Mac.backupbundle", "Mac.sparsebundle",
    "a/2026-01-01.backup",
])
func backupsOnAnExternalVolumeAreBlocked(path: String) {
    #expect(World.onExternal().onStick(path) == .blocked(.backup))
    #expect(World().inHome(path).concernKinds == [.backup])
}

@Test func aTimeMachineDiskIsBlocked() {
    let disk = World.onExternal { $0.hasTimeMachine = true }
    #expect(disk.onStick("anything/file") == .blocked(.backup))
    for name in ["2026-01-01.previous", "2026-01-01.inprogress", "2026-01-01.INTERRUPTED"] {
        #expect(World.onExternal().onStick(name + "/Data/file") == .blocked(.backup), "\(name)")
    }
    #expect(World.onExternal().onStick("folder/notes.previous") == .allowed)
    #expect(World().inHome("notes.previous") == .allowed)
}

@Test func aFolderHoldingABackupIsBlockedOnlyOnAnExternalVolume() {
    var contents = ContentsFacts()
    contents.add(.backup, "a/Mac.sparsebundle")
    let external = World.onExternal().verdict(World.external + "/folder", contents: contents)
    #expect(external == .blocked(.backup))
    #expect(
        World().verdict(World.home + "/folder", contents: contents).concernKinds == [.backup])
}

@Test func theProtectionsOfTheHomeFolderHoldOnAnExternalVolume() {
    var world = World.onExternal()
    let home = World.external + "/people/sample"
    world.places.homePath = home
    world.places.homeKey = World.key(home)
    #expect(world.verdict(home + "/file") == .allowed)
    #expect(world.verdict(home + "/file") { $0.owner = 0 } == .blocked(.notOwned))
    #expect(world.verdict(home + "/Library/Keychains/x") == .blocked(.keychains))
    #expect(world.verdict(home) == .blocked(.protectedFolder))
    #expect(world.verdict(World.external + "/people") == .blocked(.protectedFolder))
}

@Test func findingsInTheSubtree() {
    let path = World.home + "/folder"
    for kind in [
        Concern.Kind.runningApplication, .systemProtected, .locked, .backup, .unreadable,
        .photoLibrary, .synced,
    ] {
        var contents = ContentsFacts()
        contents.add(kind, "example")
        #expect(
            World().verdict(path, contents: contents)
                == .needsConfirmation([Concern(kind: kind, count: 1, examples: ["example"])]))
    }
    for block in [
        BlockReason.containsMountPoint("a"), .containsProtectedFolder("a"),
        .containsThisApplication, .containsLinkedFolder("a"),
    ] {
        #expect(
            World().verdict(path, contents: ContentsFacts(block: block)) == .blocked(block))
    }
}

@Test func aPathThatDoesNotFitTheVolumeIsBlocked() {
    let blocked = TrashVerdict.blocked(.notVerified(.unexpectedLocation))
    #expect(World.onExternal().verdict("/Volumes/Other/file") == blocked)
    #expect(World().verdict(World.home + "/file") { $0.ancestors.removeLast() } == blocked)
    #expect(World().verdict(World.home + "/file") { $0.path = World.home + "/a/../b" } == blocked)
    #expect(World().verdict(World.home + "/file") { $0.path = "file" } == blocked)
    var homeless = World()
    homeless.places.homePath = "/"
    #expect(homeless.verdict("/Applications/Some.app") == blocked)
}

@Test func aConfirmationCoversNoMoreThanWhatWasShown() {
    let locked = Concern(kind: .locked, count: 2, examples: ["a", "b"])
    #expect(locked.covers(Concern(kind: .locked, count: 1, examples: ["b"])))
    #expect(!locked.covers(Concern(kind: .locked, count: 2, examples: ["b", "c"])))
    #expect(!locked.covers(Concern(kind: .locked, count: 3, examples: ["a", "b", "c"])))
    #expect(!locked.covers(Concern(kind: .unreadable, count: 1, examples: ["a"])))
    let running = Concern(kind: .runningApplication, count: 1, examples: ["One"])
    #expect(!running.covers(Concern(kind: .runningApplication, count: 1, examples: ["Two"])))
}

private func concern(_ verdict: TrashVerdict) throws -> Concern {
    guard case .needsConfirmation(let concerns) = verdict else {
        throw InspectionFailure.unexpectedLocation
    }
    return try #require(concerns.first)
}

@Test func aConfirmationCoversMoreThanTheExamplesShown() throws {
    func locked(_ names: [String]) throws -> Concern {
        var contents = ContentsFacts()
        for name in names {
            contents.add(.locked, name)
        }
        return try concern(World().verdict(World.home + "/folder", contents: contents))
    }
    let seven = ["a", "b", "c", "d", "e", "f", "g"]
    let shown = try locked(seven)
    #expect(shown.count == 7)
    #expect(shown.examples == ["a", "b", "c", "d", "e"])
    #expect(try shown.covers(locked(seven.reversed())))
    #expect(try shown.covers(locked(["g"])))
    // Gösterilmeyen altıncı değişse de fark edilir / A change of the sixth, not shown, counts too
    #expect(try !shown.covers(locked(["a", "b", "c", "d", "e", "x", "g"])))
}

@Test func confirmingWhatIsInsideDoesNotCoverTheItemItself() throws {
    var contents = ContentsFacts()
    contents.add(.synced, "same")
    let inside = try concern(World().verdict(World.home + "/same", contents: contents))
    let itself = try concern(World().verdict(World.home + "/same") { $0.sync.isSynced = true })
    #expect(inside == itself)
    #expect(!inside.covers(itself))
    #expect(!itself.covers(inside))
}
