import Darwin
import FileAccess
import Foundation
import ScanCore

/// Bir klasörün altını diskten okur ve taşımayı engelleyen ya da ek onay isteyen her şeyi
/// arar. Dosya içeriği açmaz, bağ izlemez, başka birime geçmez. Bir anda tek klasör açıktır:
/// her biri öğeye göre yolundan açılır; `PATH_MAX`'tan derini okunamayan bölüm sayılır.
///
/// Reads what is below a folder from disk and looks for everything that blocks the move or asks
/// for extra confirmation. It opens no file contents, follows no links and crosses into no other
/// volume. One folder is open at a time: each is opened by its path relative to the item;
/// anything deeper than `PATH_MAX` counts as a part that could not be read.
struct SubtreeWalk {
    let environment: TrashEnvironment
    let lease: AccessLease
    let device: Int32
    let places: PlaceFacts
    /// Öğenin görünen yolu / The visible path of the item
    let path: String
    /// Öğe zaten eşzamanlanıyor ya da paylaşılıyorsa içi ayrıca sayılmaz
    /// If the item itself is synced or shared, what is inside is not counted again
    let sync: SyncState
    var facts = ContentsFacts()
    private var runningApplications: [FileKey: String] = [:]
    private var foundApplications: Set<String> = []

    private struct Folder {
        /// Öğeye göre; öğenin kendisi için boş / Relative to the item; empty for the item
        var path: String
        var key: FileKey
        var sync: SyncState
    }

    init(
        environment: TrashEnvironment, lease: AccessLease, device: Int32, places: PlaceFacts,
        path: String, sync: SyncState
    ) {
        self.environment = environment
        self.lease = lease
        self.device = device
        self.places = places
        self.path = path
        self.sync = sync
    }

    /// Öğenin kendisi olan ya da yoluna göre içinde duran uygulamalar hemen, ötekiler kimlikleri
    /// yürüyüşte görülünce sayılır.
    /// Applications that are the item, or are inside it by their path, count at once; others when
    /// the walk meets their identity.
    mutating func noteRunningApplications(itemPath: String, itemKey: FileKey) {
        let item = PathComponents(itemPath)?.names ?? []
        for application in environment.runningApplications() {
            var status = stat()
            if stat(application.path, &status) == 0 {
                runningApplications[ItemStatus(status).key] = application.name
            }
            if let names = PathComponents(application.path)?.names, !item.isEmpty,
                PathComponents.startsFolded(names, with: item)
            {
                found(application: application.name)
            }
        }
        if let name = runningApplications[itemKey] {
            found(application: name)
        }
    }

    private mutating func found(application name: String) {
        if foundApplications.insert(name).inserted {
            facts.concerns[.runningApplication] = ContentsFacts.Tally(
                count: foundApplications.count,
                examples: Array(foundApplications.sorted().prefix(Concern.exampleLimit)))
        }
    }

    mutating func run(
        from parent: borrowing OpenFolder, expecting key: FileKey
    ) throws(InspectionFailure) {
        guard let (_, name) = splitLast(path) else {
            throw .unexpectedLocation
        }
        let root: OpenFolder
        do {
            root = try OpenFolder(name, in: parent.descriptor)
        } catch {
            facts.add(.unreadable, name)
            return
        }
        var pending = [Folder(path: "", key: key, sync: sync)]
        while let folder = pending.popLast(), facts.block == nil {
            if lease.isReleased {
                throw .accessEnded
            }
            do throws(InspectionFailure) {
                let opened = try OpenFolder(
                    folder.path.isEmpty ? "." : folder.path, in: root.descriptor)
                guard try opened.key() == folder.key else {
                    throw .changedSinceScan
                }
                for name in try opened.names() {
                    if let child = look(at: name, in: opened, folder: folder) {
                        pending.append(child)
                    }
                    if facts.block != nil {
                        return
                    }
                }
            } catch {
                facts.add(.unreadable, folder.path.isEmpty ? name : folder.path)
            }
        }
    }

    /// Girilecek bir alt klasörse onu verir / Returns the item if it is a folder to be entered
    private mutating func look(
        at name: String, in opened: borrowing OpenFolder, folder: Folder
    ) -> Folder? {
        let relative = folder.path.isEmpty ? name : folder.path + "/" + name
        let status: ItemStatus
        do {
            status = try ItemStatus(of: name, in: opened.descriptor, environment: environment)
        } catch {
            facts.add(.unreadable, relative)
            return nil
        }
        if status.isMountPoint || status.key.device != device {
            facts.block = .containsMountPoint(relative)
            return nil
        }
        if status.isLinkedFolder {
            facts.block = .containsLinkedFolder(relative)
            return nil
        }
        if status.key == places.applicationKey {
            facts.block = .containsThisApplication
            return nil
        }
        if status.key == places.homeKey || status.key == places.keychainsKey
            || places.protectedFolders.contains(status.key)
            || places.trashKeys.contains(status.key)
            || places.allowedPlaces.contains(where: { $0.key == status.key })
        {
            facts.block = .containsProtectedFolder(relative)
            return nil
        }
        if let application = runningApplications[status.key] {
            found(application: application)
        }
        if status.flags & ItemFacts.systemFlags != 0 {
            facts.add(.systemProtected, relative)
        } else if status.flags & ItemFacts.lockedFlag != 0 {
            facts.add(.locked, relative)
        }
        if NameFolding.isBackup(name) {
            facts.add(.backup, relative)
        }
        if status.kind != .symbolicLink, NameFolding.isPhotoLibrary(name) {
            facts.add(.photoLibrary, relative)
        }
        var state = SyncState(isSynced: status.isSynced)
        // Dosyanın eşzamanlandığını klasörü söyler; her dosyaya sormak yavaştır
        // The folder tells that a file is synced; asking about each file is slow
        if status.kind == .folder {
            state.add(
                environment.syncState(
                    URL(filePath: join(path, relative), directoryHint: .isDirectory)))
        }
        if state.isSynced, !folder.sync.isSynced {
            facts.add(.synced, relative)
        }
        if state.isShared, !folder.sync.isShared {
            facts.add(.sharedWithOthers, relative)
        }
        state.add(folder.sync)
        // Yerelde olmayan klasör açılmaz / A folder that is not local is not opened
        guard status.kind == .folder, !status.isDataless else {
            return nil
        }
        return Folder(path: relative, key: status.key, sync: state)
    }
}
