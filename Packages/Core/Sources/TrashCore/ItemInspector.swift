import Darwin
import FileAccess
import Foundation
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
        var fileSystemID: fsid_t
    }

    /// Doğrulanmış öğe ve açık üst klasörü / A verified item and its open parent
    struct Opened: ~Copyable {
        let parent: OpenFolder
        let status: ItemStatus
    }

    func inspect(_ target: TrashTarget) throws(InspectionFailure) -> Result {
        let opened = try open(target)
        let status = opened.status
        let volume = try volumeFacts(of: opened.parent)
        let fileSystemID = try opened.parent.fileSystem().f_fsid
        guard volume.hasPersistentIDs else {
            // Kimliğe güvenilemez; öğeye daha fazla bakılmaz
            // The identity cannot be trusted; the item is not looked at any further
            return Result(verdict: .blocked(.unsupportedVolume), fileSystemID: fileSystemID)
        }
        let places = try placeFacts()
        let item = try itemFacts(of: target, status: status, parent: opened.parent, volume: volume)
        // Engellenen öğenin alt ağacı okunmaz / The subtree of a blocked item is not read
        let itself = TrashPolicy.verdict(
            for: item, contents: ContentsFacts(), on: volume, places: places)
        if case .blocked = itself {
            return Result(verdict: itself, fileSystemID: fileSystemID)
        }
        let contents = try contentsFacts(
            of: target, item: item, status: status, parent: opened.parent, places: places)
        return Result(
            verdict: TrashPolicy.verdict(for: item, contents: contents, on: volume, places: places),
            fileSystemID: fileSystemID)
    }

    /// Üst klasörü yolundan bağ izlemeden açar; o ve öğe taramada görülenler olmalıdır.
    /// Opens the parent by its path without following links; it and the item have to be the
    /// ones the scan saw.
    func open(_ target: TrashTarget) throws(InspectionFailure) -> Opened {
        try checkAccess(target)
        guard let (folder, name) = splitLast(target.path), let expected = target.parentIdentity
        else {
            throw .unexpectedLocation
        }
        guard target.path.utf8.count < Int(PATH_MAX) else {
            throw .pathTooLong
        }
        let parent = try OpenFolder(folder)
        guard try parent.key() == FileKey(expected) else {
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
            isLocal: status.f_flags & UInt32(MNT_LOCAL) != 0,
            isReadOnly: status.f_flags & UInt32(MNT_RDONLY) != 0,
            isSnapshot: status.f_flags & UInt32(MNT_SNAPSHOT) != 0,
            hasPersistentIDs: values?.volumeSupportsPersistentIDs == true,
            ignoresOwnership: status.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0)
        if facts.hasPersistentIDs, PathComponents(mountPoint)?.names.isEmpty == false {
            facts.hasMacOS = try hasMacOS(at: mountPoint)
        }
        return facts
    }

    /// Okunamayan kök hata verir: ne olduğu bilinmeyen birimden taşınmaz
    /// A root that cannot be read is an error: nothing is moved off a volume of unknown kind
    private func hasMacOS(at mountPoint: String) throws(InspectionFailure) -> Bool {
        let names = Set(try OpenFolder(mountPoint).names().map(NameFolding.fold))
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
        func keys(_ relative: String) -> [FileKey] {
            // Sembolik bağsa hem bağ hem hedefi / For a symbolic link, both it and its target
            let path = join(homePath, relative)
            var link = stat()
            var target = stat()
            return [
                lstat(path, &link) == 0 ? ItemStatus(link).key : nil,
                stat(path, &target) == 0 ? ItemStatus(target).key : nil,
            ].compactMap { $0 }
        }
        facts.protectedFolders = Set(PlaceFacts.standardHomeFolders.flatMap(keys))
        facts.libraryKey = keys("Library").last
        facts.cloudStorageKey = keys("Library/CloudStorage").last
        facts.keychainsKey = keys("Library/Keychains").last
        facts.trashKeys = Set(keys(".Trash"))
        for place in PlaceFacts.startupPlaces {
            var status = stat()
            if lstat("/" + place.path.joined(separator: "/"), &status) == 0 {
                facts.allowedPlaces.append(
                    PlaceFacts.AllowedPlace(
                        path: place.path, key: ItemStatus(status).key, concern: place.concern))
            }
        }
        var application = stat()
        if stat(environment.applicationPath, &application) == 0 {
            facts.applicationKey = ItemStatus(application).key
        }
        return facts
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
            isLinkedFolder: status.isLinkedFolder, scanBlock: target.scanBlock)
        item.sync = syncState(ofItemAt: target.path, status: status)

        var folder = volume.mountPoint
        for (index, name) in names.dropFirst(mount.count).enumerated() {
            let status = try ItemStatus(of: folder, environment: environment)
            guard status.kind == .folder, status.key.device == item.key.device else {
                throw .unexpectedLocation
            }
            item.ancestors.append(
                AncestorFacts(key: status.key, isPackage: index > 0 && Self.isPackage(folder)))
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
    private static func isPackage(_ path: String) -> Bool {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        let type = UTType(filenameExtension: url.pathExtension, conformingTo: .directory)
        return type?.conforms(to: .package) == true
            || (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    /// Sistem iCloud öğesini görünen yolundan tanır, bu yüzden taranan yol sorulur
    /// The system knows an iCloud item by its visible path, so the scanned path is asked about
    func syncState(ofItemAt path: String, status: ItemStatus) -> SyncState {
        var state = SyncState(isSynced: status.isSynced)
        var current = path
        while let (folder, _) = splitLast(current) {
            state.add(
                environment.syncState(
                    URL(
                        filePath: current,
                        directoryHint: current == path && status.kind != .folder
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
        places: PlaceFacts
    ) throws(InspectionFailure) -> ContentsFacts {
        var walk = SubtreeWalk(
            environment: environment, lease: lease, device: item.key.device, places: places,
            path: target.path, sync: item.sync)
        walk.noteRunningApplications(itemPath: item.path, itemKey: item.key)
        if let mount = try mountPoint(insideCanonical: item.path) {
            walk.facts.block = .containsMountPoint(mount)
        } else if status.kind == .folder, !status.isDataless {
            try walk.run(from: parent, expecting: item.key)
        }
        return walk.facts
    }

    /// Klasörün altında eşzamanlanan ya da okunamayan bir şey var mı
    /// Whether anything below the folder is synced or cannot be read
    func mayHoldSyncedItems(at path: String, key: FileKey) -> Bool {
        guard let (folder, _) = splitLast(path), let parent = try? OpenFolder(folder),
            let places = try? placeFacts()
        else {
            return true
        }
        var walk = SubtreeWalk(
            environment: environment, lease: lease, device: key.device, places: places,
            path: path, sync: SyncState())
        guard (try? walk.run(from: parent, expecting: key)) != nil, walk.facts.block == nil else {
            return true
        }
        return walk.facts.concerns[.synced] != nil || walk.facts.concerns[.unreadable] != nil
    }
}
