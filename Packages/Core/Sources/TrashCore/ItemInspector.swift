import Darwin
import Foundation
import LeasedAccess
import ScanCore
import UniformTypeIdentifiers

/// Öğeyi diskten okur, taramadakiyle aynı olduğunu denetler ve politikanın bilgisini toplar.
/// Hiçbir şey taşımaz.
///
/// Reads an item from disk, checks that it is the one the scan saw and collects what the policy
/// needs. It moves nothing.
struct ItemInspector {
    let environment: TrashEnvironment
    let lease: AccessLease

    struct Result {
        var verdict: TrashVerdict
        var contents = ContentsFacts()
        var fileSystemID: fsid_t
    }

    /// Doğrulanmış öğe ve açık üst klasörü / A verified item and its open parent
    struct Opened: ~Copyable {
        let parent: OpenFolder
        let status: ItemStatus
    }

    /// `known` az önce okunan içeriktir: verilirse alt ağaç yeniden okunmaz, geri kalan her şey
    /// yeniden sorulur.
    /// `known` is what was just read below the item: if given, the subtree is not read again, but
    /// everything else is asked for once more.
    func inspect(
        _ target: TrashTarget, known: ContentsFacts? = nil
    ) throws(InspectionFailure) -> Result {
        let opened = try open(target)
        let status = opened.status
        let volume = try volumeFacts(of: opened.parent)
        var result = Result(
            verdict: .blocked(.unsupportedVolume),
            fileSystemID: try opened.parent.fileSystem().f_fsid)
        guard volume.hasPersistentIDs else {
            // Kimliğe güvenilemez; öğeye daha fazla bakılmaz
            // The identity cannot be trusted; the item is not looked at any further
            return result
        }
        let places = try placeFacts()
        let item = try itemFacts(of: target, status: status, parent: opened.parent, volume: volume)
        // Engellenen öğenin alt ağacı okunmaz / The subtree of a blocked item is not read
        result.verdict = TrashPolicy.verdict(
            for: item, contents: ContentsFacts(), on: volume, places: places)
        if case .blocked = result.verdict {
            return result
        }
        result.contents = try contentsFacts(
            of: target, item: item, status: status, parent: opened.parent, places: places,
            known: known)
        result.verdict = TrashPolicy.verdict(
            for: item, contents: result.contents, on: volume, places: places)
        return result
    }

    /// Üst klasörü yolundan bağ izlemeden açar; o, birimi ve öğe taramada görülenler olmalıdır.
    /// Aynı yere bağlanan başka bir diskte aygıt numarası ve inode da aynı olabilir.
    /// Opens the parent by its path without following links; it, its volume and the item have to
    /// be the ones the scan saw. On another disk mounted at the same place, device number and
    /// inode can be the same too.
    ///
    /// Taşımadan sonra `checksAccess` kapatılır: kira o arada bırakılmış olabilir, ama servis onu
    /// tuttuğu için erişim sürer.
    /// After a move `checksAccess` is off: the lease may have been released meanwhile, but the
    /// service holds it, so access goes on.
    func open(
        _ target: TrashTarget, checksAccess: Bool = true
    ) throws(InspectionFailure) -> Opened {
        if checksAccess {
            try checkAccess(target)
        }
        guard let (folder, name) = splitLast(target.path), let expected = target.parentIdentity
        else {
            throw .unexpectedLocation
        }
        guard target.path.utf8.count < Int(PATH_MAX) else {
            throw .pathTooLong
        }
        let parent = try OpenFolder(folder)
        guard try parent.key() == FileKey(expected), parent.volumeID() == target.volumeID else {
            throw .changedSinceScan
        }
        let status = try ItemStatus(of: name, in: parent.descriptor, environment: environment)
        guard status.matches(target.identity) else {
            throw .changedSinceScan
        }
        return Opened(parent: parent, status: status)
    }

    private func checkAccess(_ target: TrashTarget) throws(InspectionFailure) {
        // Kapalı değilse yerelde olmayan bir klasöre bakmak onu indirebilirdi
        // Otherwise looking at a folder that is not local could download it
        guard environment.downloadsAreDisabled() else {
            throw .downloadPolicyNotInEffect
        }
        guard let location = try? lease.location(),
            try Self.resolved(location.path(percentEncoded: false)).utf8.elementsEqual(
                target.rootPath.utf8)
        else {
            throw .accessEnded
        }
    }

    /// Sembolik bağsız yol / The path free of symbolic links
    private static func resolved(_ path: String) throws(InspectionFailure) -> String {
        guard let resolved = realpath(path, nil) else {
            throw InspectionFailure(code: errno)
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Son bileşeni izlenmeden, geri kalanı sembolik bağsız yol
    /// The path with its last component not followed and the rest free of symbolic links
    func withoutLinks(_ path: String) throws(InspectionFailure) -> String {
        guard let (folder, name) = splitLast(path) else {
            throw .unexpectedLocation
        }
        return join(try Self.resolved(folder), name)
    }

    // MARK: Birim / Volume

    private func volumeFacts(of folder: borrowing OpenFolder) throws(InspectionFailure)
        -> VolumeFacts
    {
        let status = try folder.fileSystem()
        let mountPoint = Self.string(status.f_mntonname)
        let url = URL(filePath: mountPoint, directoryHint: .isDirectory)
        let values = try? url.resourceValues(forKeys: [.volumeSupportsPersistentIDsKey])
        var facts = VolumeFacts(
            mountPoint: mountPoint, fileSystem: Self.string(status.f_fstypename),
            id: folder.volumeID(),
            isLocal: status.f_flags & UInt32(MNT_LOCAL) != 0,
            isReadOnly: status.f_flags & UInt32(MNT_RDONLY) != 0,
            isSnapshot: status.f_flags & UInt32(MNT_SNAPSHOT) != 0,
            hasPersistentIDs: values?.volumeSupportsPersistentIDs == true,
            ignoresOwnership: status.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0)
        if facts.hasPersistentIDs, PathComponents(mountPoint)?.names.isEmpty == false {
            // Okunamayan kök hata verir: ne olduğu bilinmeyen birimden taşınmaz
            // A root that cannot be read is an error: nothing is moved off a volume of unknown
            // kind
            let root = Set(try OpenFolder(mountPoint).names().map(NameFolding.fold))
            facts.hasMacOS = hasMacOS(at: mountPoint, names: root)
            facts.hasTimeMachine = root.contains("backup_manifest.plist")
        }
        return facts
    }

    private func hasMacOS(at mountPoint: String, names: Set<String>) -> Bool {
        if names.isSuperset(of: ["users", "library"]) {
            return true
        }
        guard names.contains("system") else {
            return false
        }
        var status = stat()
        let version = join(mountPoint, "System/Library/CoreServices/SystemVersion.plist")
        return stat(version, &status) == 0 || (errno != ENOENT && errno != ENOTDIR)
    }

    private static func string<Characters>(_ characters: Characters) -> String {
        withUnsafeBytes(of: characters) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    // MARK: Yerler / Places

    private func placeFacts() throws(InspectionFailure) -> PlaceFacts {
        // Ev bulunamazsa neyin korunacağı bilinmez, bu yüzden hata verir
        // Without the home folder it is unknown what to protect, so this is an error
        let homePath = try Self.resolved(environment.homePath)
        let home = try OpenFolder(homePath)
        var facts = PlaceFacts(
            userID: environment.userID, homePath: try home.canonicalPath(),
            homeKey: try home.key())
        for name in PlaceFacts.standardHomeFolders {
            facts.protectedFolders.formUnion(try Self.keys(join(homePath, name)))
        }
        facts.libraryKey = try Self.keys(join(homePath, "Library")).last
        for name in PlaceFacts.syncParents {
            facts.syncParentKeys.formUnion(try Self.keys(join(homePath, "Library/" + name)))
        }
        facts.keychainsKey = try Self.keys(join(homePath, "Library/Keychains")).last
        facts.trashKeys = Set(try Self.keys(join(homePath, ".Trash")))
        for place in PlaceFacts.startupPlaces {
            var status = stat()
            if lstat("/" + place.path.joined(separator: "/"), &status) == 0 {
                facts.allowedPlaces.append(
                    PlaceFacts.AllowedPlace(
                        path: place.path, key: ItemStatus(status).key, concern: place.concern))
            }
        }
        guard let application = environment.application else {
            throw .applicationNotFound
        }
        facts.applicationPath = environment.applicationPath
        facts.applications = [application]
        if let current = ApplicationIdentity(path: environment.applicationPath) {
            facts.applications.append(current)
        }
        return facts
    }

    /// Öğenin, sembolik bağsa hedefinin de kimliği. Yalnızca olmayan öğe boş verir; okunamayanın
    /// neyi koruduğu bilinmez.
    /// The identity of an item and, for a symbolic link, of its target. Only an item that does not
    /// exist gives nothing; for one that cannot be read it is unknown what to protect.
    private static func keys(_ path: String) throws(InspectionFailure) -> [FileKey] {
        var result: [FileKey] = []
        for flags in [AT_SYMLINK_NOFOLLOW, 0] {
            var status = stat()
            if fstatat(AT_FDCWD, path, &status, flags) == 0 {
                result.append(ItemStatus(status).key)
            } else if ![ENOENT, ENOTDIR, ELOOP].contains(errno) {
                throw InspectionFailure(code: errno)
            }
        }
        return result
    }

    // MARK: Öğe / Item

    private func itemFacts(
        of target: TrashTarget, status: ItemStatus, parent: borrowing OpenFolder,
        volume: VolumeFacts
    ) throws(InspectionFailure) -> ItemFacts {
        guard let (_, name) = splitLast(target.path) else {
            throw .unexpectedLocation
        }
        let path = join(try parent.canonicalPath(), name)
        guard let names = PathComponents(path)?.names,
            let mount = PathComponents(volume.mountPoint)?.names,
            PathComponents.starts(names, with: mount), names.count > mount.count
        else {
            throw .unexpectedLocation
        }
        var item = ItemFacts(
            path: path, key: status.key, kind: status.kind, owner: status.owner,
            flags: status.flags, ancestors: [], isMountPoint: status.isMountPoint,
            isLinkedFolder: status.isLinkedFolder, isSyncRoot: status.isSyncRoot,
            scanBlock: target.scanBlock)
        item.sync = syncState(ofItemAt: target.path, isFolder: status.kind == .folder)
        item.sync.isSynced = item.sync.isSynced || status.isSynced

        var folder = volume.mountPoint
        for (index, name) in names.dropFirst(mount.count).enumerated() {
            let status = try ItemStatus(of: folder, environment: environment)
            guard status.kind == .folder, status.key.device == item.key.device else {
                throw .unexpectedLocation
            }
            // Birimin kökü paket sayılmaz / The root of the volume does not count as a package
            let isPackage = index == 0 ? false : try Self.isPackage(folder)
            item.ancestors.append(AncestorFacts(key: status.key, isPackage: isPackage))
            item.sync.isSynced = item.sync.isSynced || status.isSynced
            folder = join(folder, name)
        }
        // Yol yeniden yazılırken değişmediyse son klasör açık olandır
        // Unless the path changed meanwhile, the last folder is the open one
        guard item.ancestors.last?.key == (try parent.key()) else {
            throw .changedSinceScan
        }
        return item
    }

    /// Finder'ın tek öğe gibi gösterdiği klasör; paket biti de sayılır
    /// A folder Finder shows as one item; the package bit counts too
    private static func isPackage(_ path: String) throws(InspectionFailure) -> Bool {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        let type = UTType(filenameExtension: url.pathExtension, conformingTo: .directory)
        if type?.conforms(to: .package) == true {
            return true
        }
        guard let values = try? url.resourceValues(forKeys: [.isPackageKey]),
            let isPackage = values.isPackage
        else {
            throw .unexpectedLocation
        }
        return isPackage
    }

    /// Sistem iCloud öğesini görünen yolundan tanır, bu yüzden taranan yol sorulur
    /// The system knows an iCloud item by its visible path, so the scanned path is asked about
    func syncState(ofItemAt path: String, isFolder: Bool) -> SyncState {
        var state = SyncState()
        var current = path
        while let (folder, _) = splitLast(current) {
            state.add(
                environment.syncState(
                    URL(
                        filePath: current,
                        directoryHint: current == path && !isFolder
                            ? .notDirectory : .isDirectory)))
            current = folder
        }
        return state
    }

    // MARK: Alt ağaç / Subtree

    /// Öğenin üstüne ya da içine bağlı bir birim; bağlama tablosundan
    /// A volume mounted on or inside the item, from the mount table
    func mountPoint(insideCanonical path: String) throws(InspectionFailure) -> String? {
        let volumes = environment.mountedVolumes()
        // Boş tablo okunamamış demektir / An empty table means that it could not be read
        guard let names = PathComponents(path)?.names, !volumes.isEmpty else {
            throw .unexpectedLocation
        }
        return volumes.lazy.compactMap { mounted -> String? in
            guard let mount = PathComponents(mounted.mountPoint)?.names,
                PathComponents.startsFolded(mount, with: names)
            else {
                return nil
            }
            let below = mount.dropFirst(names.count)
            return below.isEmpty ? names.last : below.joined(separator: "/")
        }.first
    }

    private func contentsFacts(
        of target: TrashTarget, item: ItemFacts, status: ItemStatus, parent: borrowing OpenFolder,
        places: PlaceFacts, known: ContentsFacts?
    ) throws(InspectionFailure) -> ContentsFacts {
        let isUnread = status.kind == .folder && status.isDataless
        if let known, known.isUnread != isUnread {
            // Klasör bu arada indirildi ya da kaldırıldı / It was downloaded or evicted meanwhile
            throw .changedSinceScan
        }
        var walk = SubtreeWalk(
            environment: environment, lease: lease, device: item.key.device, places: places,
            path: target.path, sync: item.sync)
        walk.facts = known ?? ContentsFacts(isUnread: isUnread)
        walk.noteRunningApplications(itemPath: item.path, itemKey: item.key)
        if let mount = try mountPoint(insideCanonical: item.path) {
            walk.facts.block = .containsMountPoint(mount)
        } else if known == nil, status.kind == .folder, !isUnread {
            try walk.run(from: parent, expecting: item.key)
        }
        return walk.facts
    }

    /// Klasörün altında eşzamanlanan ya da okunamayan bir şey var mı
    /// Whether anything below the folder is synced or cannot be read
    ///
    /// Taşımadan sonra sorulur, bu yüzden bırakılmış kiraya bakmaz
    /// Asked after a move, so a released lease does not count
    func mayHoldSyncedItems(at path: String, key: FileKey) -> Bool {
        guard let (folder, _) = splitLast(path), let parent = try? OpenFolder(folder),
            let places = try? placeFacts()
        else {
            return true
        }
        var walk = SubtreeWalk(
            environment: environment, lease: nil, device: key.device, places: places,
            path: path, sync: SyncState())
        guard (try? walk.run(from: parent, expecting: key)) != nil, walk.facts.block == nil else {
            return true
        }
        return walk.facts.concerns[.synced] != nil || walk.facts.concerns[.unreadable] != nil
    }
}
