import Darwin
import ScanCore

/// Neyin Çöp Sepeti'ne taşınabileceğine karar veren saf fonksiyon. Bir izin listesidir: listede
/// olmayan her şey engellenir. Engeller önce gelir; kalan nedenlerin hepsi toplanır.
///
/// Engel ve uyarı ararken adlar geniş katlamayla **ya da** klasörün (aygıt, inode) kimliğiyle
/// eşleşir. İzin için ikisi birden gerekir: baytı baytına aynı yol **ve** aynı kimlik.
///
/// The pure function that decides what may be moved to the Trash. It is an allow list: whatever
/// is not on it is blocked. Blocks come first; all remaining reasons are collected.
///
/// When looking for blocks and warnings, a folder matches by its widely folded name **or** by its
/// (device, inode). To be allowed takes both: the same path byte for byte **and** the same
/// identity.
struct TrashPolicy {
    private let item: ItemFacts
    private let contents: ContentsFacts
    private let volume: VolumeFacts
    private let places: PlaceFacts
    /// Birimin köküne göre / Relative to the root of the volume
    private let names: [String]
    private let absoluteNames: [String]
    private let mountNames: [String]
    private let homeNames: [String]

    static func verdict(
        for item: ItemFacts, contents: ContentsFacts, on volume: VolumeFacts, places: PlaceFacts
    ) -> TrashVerdict {
        guard let policy = TrashPolicy(item, contents, volume, places) else {
            return .blocked(.notVerified(.unexpectedLocation))
        }
        return policy.verdict()
    }

    private init?(
        _ item: ItemFacts, _ contents: ContentsFacts, _ volume: VolumeFacts, _ places: PlaceFacts
    ) {
        guard let path = PathComponents(item.path), let mount = PathComponents(volume.mountPoint),
            let home = PathComponents(places.homePath), !home.names.isEmpty,
            PathComponents.starts(path.names, with: mount.names)
        else {
            return nil
        }
        self.item = item
        self.contents = contents
        self.volume = volume
        self.places = places
        absoluteNames = path.names
        mountNames = mount.names
        homeNames = home.names
        names = Array(path.names.dropFirst(mount.names.count))
        // Birimin kökünden üst klasöre kadar her düzeyin kimliği bilinmelidir
        // The identity of every level from the volume root to the parent has to be known
        guard item.ancestors.count == names.count else {
            return nil
        }
    }

    /// Sistem ve Data birimleri aynı köke birleşir / The System and Data volumes share one root
    private var isOnStartupDisk: Bool {
        mountNames.isEmpty
    }

    private func verdict() -> TrashVerdict {
        if let reason = volumeBlock() ?? itemBlock() ?? homeBlock()
            ?? applicationBlock() ?? (isOnStartupDisk ? nil : externalBlock()) ?? contents.block
        {
            return .blocked(reason)
        }
        var concerns = contents.concerns
        func note(_ kind: Concern.Kind) {
            // Öğenin kendisi ilk örnektir / The item itself is the first example
            var tally = ContentsFacts.Tally(
                count: 1, examples: [names.last ?? ""], findings: [""])
            if let below = concerns[kind] {
                tally.count += below.count
                tally.examples += below.examples
                tally.findings.formUnion(below.findings)
            }
            concerns[kind] = tally
        }

        if !isOnStartupDisk {
            // Ev harici birimdeyse de sahiplik aranır / Ownership counts even if home is there
            if volume.ignoresOwnership {
                note(.unknownOwner)
            } else if item.owner != places.userID {
                return .blocked(.notOwned)
            }
        } else if !isInsideHome {
            guard let place = places.allowedPlaces.first(where: isInside) else {
                return .blocked(.outsideAllowedLocations)
            }
            if let concern = place.concern {
                note(concern)
            }
        }

        for below in placesBelowHome {
            if let first = below.first, NameFolding.isHidden(first) {
                note(.hiddenHomeItem)
                break
            }
        }
        if isInsideLibrary {
            note(.insideLibrary)
        }
        if let name = names.last, NameFolding.isPhotoLibrary(name) {
            note(.photoLibrary)
        }
        if names.contains(where: NameFolding.isBackup) {
            note(.backup)
        }
        // Bulut klasörü uyarıyı yalnızca ekler / The cloud folder only ever adds the warning
        if item.sync.isSynced || isInSyncParent(directly: false) {
            note(.synced)
        }
        if item.sync.isShared {
            note(.sharedWithOthers)
        }
        let found = Concern.Kind.allCases.compactMap { kind in
            concerns[kind].map {
                Concern(
                    kind: kind, count: $0.count, examples: $0.examples, findings: $0.findings)
            }
        }
        return found.isEmpty ? .allowed : .needsConfirmation(found)
    }

    // MARK: Engeller / Blocks

    private func volumeBlock() -> BlockReason? {
        if !volume.isLocal {
            return .networkVolume
        }
        // `/System/Volumes` altına macOS'in kendi birimleri bağlanır
        // The volumes of macOS itself are mounted below `/System/Volumes`
        if volume.isSnapshot || PathComponents.startsFolded(mountNames, with: ["System"]) {
            return .systemVolume
        }
        if !volume.hasPersistentIDs || volume.id == nil
            || !VolumeFacts.supportedFileSystems.contains(volume.fileSystem)
        {
            return .unsupportedVolume
        }
        if volume.isReadOnly {
            return .readOnlyVolume
        }
        return !isOnStartupDisk && volume.hasMacOS ? .macOSInstallation : nil
    }

    private func itemBlock() -> BlockReason? {
        guard let root = item.ancestors.first, item.key != root.key else {
            return .volumeRoot
        }
        if let reason = item.scanBlock {
            return reason
        }
        if item.isMountPoint || item.key.device != root.key.device {
            return .mountPoint
        }
        if item.flags & UInt32(bitPattern: SF_FIRMLINK) != 0 {
            return .firmlink
        }
        if item.flags & ItemFacts.systemFlags != 0 {
            return .systemProtected
        }
        // Kilitten önce: kilidini açmak işe yaramaz / Before the lock: unlocking it is no use
        if item.isSyncRoot || places.syncParentKeys.contains(item.key)
            || isInSyncParent(directly: true)
        {
            return .syncRoot
        }
        if item.flags & ItemFacts.lockedFlag != 0 {
            return .locked
        }
        if item.isLinkedFolder {
            return .linkedFolder
        }
        if places.applications.contains(where: { $0.matches(item.key) }) {
            return .thisApplication
        }
        // Birimin kökü paket sayılmaz / The root of the volume does not count as a package
        let isInsidePackage = zip(item.ancestors.dropFirst(), names).contains { folder, name in
            folder.isPackage
                || [".app", ".photoslibrary"].contains { NameFolding.hasEnding(name, $0) }
        }
        return isInsidePackage ? .insidePackage : nil
    }

    /// Kimliği tutmasa da bu uygulamanın yolu / The path of this application, whatever its identity
    private func applicationBlock() -> BlockReason? {
        guard let application = places.applicationPath.flatMap(PathComponents.init),
            PathComponents.startsFolded(application.names, with: absoluteNames)
        else {
            return nil
        }
        return application.names.count == absoluteNames.count
            ? .thisApplication : .containsThisApplication
    }

    private func homeBlock() -> BlockReason? {
        // Bulut klasörlerinin de kendi sepeti olabilir / Cloud folders may have a Trash of their own
        if names.contains(where: NameFolding.isTrash) {
            return .alreadyInTrash
        }
        if item.ancestors.contains(where: { places.trashKeys.contains($0.key) })
            || places.trashKeys.contains(item.key)
        {
            return .alreadyInTrash
        }
        if item.ancestors.contains(where: { $0.key == places.keychainsKey })
            || item.key == places.keychainsKey
        {
            return .keychains
        }
        if places.protectedFolders.contains(item.key) || item.key == places.homeKey {
            return .protectedFolder
        }
        // Ev bu öğenin içinde / The home folder is inside this item
        if PathComponents.startsFolded(homeNames, with: absoluteNames) {
            return .protectedFolder
        }
        if let parent = item.ancestors.last, parent.key == places.libraryKey {
            return .libraryFolder
        }
        for below in placesBelowHome {
            let folded = below.map(NameFolding.fold)
            guard let first = folded.first else {
                return .protectedFolder
            }
            if folded.count == 1,
                PlaceFacts.standardHomeFolders.contains(where: { $0.lowercased() == first })
            {
                return .protectedFolder
            }
            if first == "library" {
                if folded[1] == "keychains" {
                    return .keychains
                }
                if folded.count == 2 {
                    return .libraryFolder
                }
            }
        }
        // İzinli yerin kendisi ve üstü / An allowed place itself and what is above it
        let isPlace = PlaceFacts.startupPlaces.contains {
            isOnStartupDisk && PathComponents.startsFolded($0.path, with: names)
        }
        return isPlace || places.allowedPlaces.contains { $0.key == item.key }
            ? .protectedFolder : nil
    }

    private func externalBlock() -> BlockReason? {
        guard let first = names.first else {
            return .volumeRoot
        }
        let folded = NameFolding.fold(first)
        // Kullanıcının kendi noktalı öğesi sistemin kinden ayrılamaz, hepsi engellenir
        // A dot item of the user cannot be told from one of the system, so all are blocked
        if ["library", "system", "users"].contains(folded) || NameFolding.isHidden(first) {
            return .externalSystemFolder
        }
        let holdsBackup = contents.concerns[.backup] != nil
        if volume.hasTimeMachine || NameFolding.isTimeMachine(first) {
            return .backup
        }
        return holdsBackup || names.contains(where: NameFolding.isBackup) ? .backup : nil
    }

    // MARK: Konum / Location

    /// Evin altındaki adlar, hem yola hem kimliğe göre; öğe evde değilse boş
    /// The names below the home folder, by path and by identity; empty if not in the home folder
    private var placesBelowHome: [[String]] {
        var result: [[String]] = []
        if PathComponents.startsFolded(absoluteNames, with: homeNames) {
            result.append(Array(absoluteNames.dropFirst(homeNames.count)))
        }
        if let depth = item.ancestors.firstIndex(where: { $0.key == places.homeKey }) {
            result.append(Array(names.dropFirst(depth)))
        }
        return result
    }

    private var isInsideHome: Bool {
        let depth = homeNames.count - mountNames.count
        return absoluteNames.count > homeNames.count
            && PathComponents.starts(absoluteNames, with: homeNames)
            && item.ancestors.indices.contains(depth)
            && item.ancestors[depth].key == places.homeKey
    }

    private func isInside(_ place: PlaceFacts.AllowedPlace) -> Bool {
        names.count > place.path.count && PathComponents.starts(names, with: place.path)
            && item.ancestors[place.path.count].key == place.key
    }

    private var isInsideLibrary: Bool {
        placesBelowHome.contains { $0.count > 2 && NameFolding.fold($0[0]) == "library" }
            || item.ancestors.contains { $0.key == places.libraryKey }
    }

    /// Bulut klasörlerinin durduğu bir yerde; `directly` ise onlardan biri
    /// In a place that holds cloud folders; with `directly`, one of these itself
    private func isInSyncParent(directly: Bool) -> Bool {
        let folders = directly ? item.ancestors.suffix(1) : item.ancestors[...]
        return folders.contains { places.syncParentKeys.contains($0.key) }
            || placesBelowHome.contains { below in
                (directly ? below.count == 3 : below.count > 2)
                    && PlaceFacts.syncParents.contains {
                        PathComponents.startsFolded(below, with: ["Library", $0])
                    }
            }
    }
}
