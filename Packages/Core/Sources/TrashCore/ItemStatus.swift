import Darwin
import Foundation
import ScanCore

/// Diskteki bir öğenin şu anki durumu; bağlar izlenmez.
/// The present state of an item on disk; links are not followed.
struct ItemStatus {
    var key: FileKey
    var kind: NodeKind
    var owner: uid_t
    /// `st_flags`
    var flags: UInt32
    var modificationTime: FileTime
    var length: UInt64
    /// Yalnızca klasörde okunur / Read for folders only
    var isSyncRoot = false
    var isMountPoint = false
    var isLinkedFolder = false

    /// `name` `folder`'a göredir; mutlak yol için `AT_FDCWD` verilir
    /// `name` is relative to `folder`; pass `AT_FDCWD` for an absolute path
    init(
        of name: String, in folder: Int32 = AT_FDCWD, environment: TrashEnvironment
    ) throws(InspectionFailure) {
        var status = stat()
        let isAbsolute = name.utf8.first == UInt8(ascii: "/")
        guard
            fstatat(
                folder, name, &status, isAbsolute ? AT_SYMLINK_NOFOLLOW_ANY : AT_SYMLINK_NOFOLLOW)
                == 0
        else {
            throw InspectionFailure(code: errno)
        }
        self.init(status)
        if kind == .folder {
            try readFolderAttributes(name, in: folder)
        }
        if let adjust = environment.adjustStatus {
            let last = name.utf8.split(separator: UInt8(ascii: "/")).last
            adjust(last.map { String(decoding: $0, as: UTF8.self) } ?? name, &self)
        }
    }

    init(_ status: stat) {
        key = FileKey(device: status.st_dev, inode: status.st_ino)
        kind =
            switch status.st_mode & S_IFMT {
            case S_IFDIR: .folder
            case S_IFREG: .file
            case S_IFLNK: .symbolicLink
            default: .other
            }
        owner = status.st_uid
        flags = status.st_flags
        modificationTime = FileTime(
            seconds: status.st_mtimespec.tv_sec, nanoseconds: status.st_mtimespec.tv_nsec)
        length = UInt64(max(status.st_size, 0))
    }

    /// `stat`'ta olmayanlar: eşzamanlama kökü, bağlama durumu ve klasörün bağ sayısı
    /// What `stat` lacks: the sync root, the mount status and the link count of a folder
    private mutating func readFolderAttributes(
        _ name: String, in folder: Int32
    ) throws(InspectionFailure) {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.dirattr = attrgroup_t(ATTR_DIR_LINKCOUNT) | attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        // Uzunluk, beş kümelik dönen öznitelikler, iki 32 bitlik ve bir 64 bitlik değer
        // The length, the five groups of returned attributes, two 32-bit and one 64-bit value
        var words = [UInt32](repeating: 0, count: 10)
        let size = words.count * MemoryLayout<UInt32>.stride
        let options = UInt(FSOPT_NOFOLLOW) | UInt(FSOPT_ATTR_CMN_EXTENDED)
        guard getattrlistat(folder, name, &request, &words, size, options) == 0 else {
            throw InspectionFailure(code: errno)
        }
        var next = 6
        // Bu ikisi söylenmezse en kötüsü varsayılır / If these two are not told, the worst is assumed
        isLinkedFolder = true
        isMountPoint = true
        if words[3] & attrgroup_t(ATTR_DIR_LINKCOUNT) != 0 {
            isLinkedFolder = words[next] > 1
            next += 1
        }
        if words[3] & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 {
            let mounted = UInt32(DIR_MNTSTATUS_MNTPOINT) | UInt32(DIR_MNTSTATUS_TRIGGER)
            isMountPoint = words[next] & mounted != 0
            next += 1
        }
        if words[5] & attrgroup_t(ATTR_CMNEXT_EXT_FLAGS) != 0 {
            isSyncRoot = words[next] & UInt32(EF_IS_SYNC_ROOT) != 0
        }
    }

    var isDataless: Bool {
        flags & UInt32(SF_DATALESS) != 0
    }

    var isSynced: Bool {
        isDataless || isSyncRoot
    }

    /// Taramada görülen öğeyle aynı mı. Klasörde zaman karşılaştırılmaz: içeriği değişebilir.
    /// Whether it is the item the scan saw. The time of a folder is not compared: its contents
    /// may change.
    func matches(_ identity: NodeIdentity) -> Bool {
        key == FileKey(identity) && kind == identity.kind
            && (kind == .folder
                || (modificationTime == identity.modificationTime
                    && length == identity.dataLength))
    }
}

extension FileKey {
    init(_ identity: NodeIdentity) {
        self.init(device: identity.device, inode: identity.inode)
    }
}

/// Kapsam bitince kapanan klasör tanıtıcısı / A folder descriptor closed at the end of its scope
struct OpenFolder: ~Copyable {
    let descriptor: Int32

    /// Yolun hiçbir yerinde sembolik bağa izin vermez
    /// Allows no symbolic link anywhere in the path
    init(_ path: String, in folder: Int32 = AT_FDCWD) throws(InspectionFailure) {
        while true {
            let result = openat(
                folder, path,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
            if result >= 0 {
                descriptor = result
                return
            }
            if errno != EINTR {
                throw InspectionFailure(code: errno)
            }
        }
    }

    deinit {
        close(descriptor)
    }

    func key() throws(InspectionFailure) -> FileKey {
        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            throw InspectionFailure(code: errno)
        }
        return FileKey(device: status.st_dev, inode: status.st_ino)
    }

    /// Diskteki yazımıyla, firmlink'siz yol / The path as spelled on disk, without firmlinks
    func canonicalPath() throws(InspectionFailure) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fcntl(descriptor, F_GETPATH_NOFIRMLINK, &buffer) == 0 else {
            throw InspectionFailure(code: errno)
        }
        return String(
            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func fileSystem() throws(InspectionFailure) -> statfs {
        var status = statfs()
        guard fstatfs(descriptor, &status) == 0 else {
            throw InspectionFailure(code: errno)
        }
        return status
    }

    /// Birimin UUID'si; yoksa `nil` / The UUID of the volume; `nil` if it has none
    func volumeID() -> UUID? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr =
            attrgroup_t(truncatingIfNeeded: ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        var result: (length: UInt32, id: uuid_t) = (0, UUID_NULL)
        let size = MemoryLayout.size(ofValue: result)
        guard fgetattrlist(descriptor, &request, &result, size, 0) == 0,
            result.length == UInt32(size), uuid_is_null(&result.id) == 0
        else {
            return nil
        }
        return UUID(uuid: result.id)
    }

    /// Girdi adları; yarım liste hata sayılır / The entry names; a partial list is an error
    func names() throws(InspectionFailure) -> [String] {
        // Akış kendi tanıtıcısını kapatır / The stream closes its own descriptor
        let own = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
        guard own >= 0 else {
            throw InspectionFailure(code: errno)
        }
        guard let stream = fdopendir(own) else {
            let code = errno
            close(own)
            throw InspectionFailure(code: code)
        }
        defer { closedir(stream) }
        var result: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else {
                    throw InspectionFailure(code: errno)
                }
                return result
            }
            let offset = MemoryLayout<dirent>.offset(of: \.d_name)!
            let name = String(
                decoding: UnsafeRawBufferPointer(
                    start: UnsafeRawPointer(entry) + offset, count: Int(entry.pointee.d_namlen)),
                as: UTF8.self)
            if name != ".", name != ".." {
                result.append(name)
            }
        }
    }
}

/// Taşınırken izlenen öğe. Tanıtıcı içeriği okumaz ve birimin çıkarılmasını engellemez; öğe nereye
/// giderse gitsin yolunu söyler, yeni klasörüne bakma izni olmasa da.
/// The item followed while it is moved. The descriptor reads no contents and does not keep the
/// volume from being ejected; it tells the item's path wherever it goes, even without permission to
/// look into its new folder.
struct TrackedItem: ~Copyable {
    let key: FileKey
    private let fileSystemID: fsid_t
    private let descriptor: Int32

    init(_ name: String, in parent: borrowing OpenFolder, key: FileKey, fileSystemID: fsid_t) {
        self.key = key
        self.fileSystemID = fileSystemID
        let opened = openat(
            parent.descriptor, name, O_EVTONLY | O_SYMLINK | O_CLOEXEC | O_NONBLOCK)
        var status = stat()
        if opened >= 0, fstat(opened, &status) != 0 || ItemStatus(status).key != key {
            close(opened)
            descriptor = -1
        } else {
            descriptor = opened
        }
    }

    deinit {
        if descriptor >= 0 {
            close(descriptor)
        }
    }

    /// Şu anki yeri. Açılamayan öğeninki numarasından sorulur; birden çok bağı olan dosyada
    /// herhangi biri olabilir.
    /// Where it is now. For an item that could not be opened its number is used; for a file with
    /// several links it can be any of them.
    func path() -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        var fileSystem = fileSystemID
        guard
            descriptor >= 0 && fcntl(descriptor, F_GETPATH, &buffer) == 0
                || fsgetpath(&buffer, buffer.count, &fileSystem, key.inode) > 0
        else {
            return nil
        }
        return String(
            decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// `path` son bileşeni olmadan ve son bileşeni. Kök için `nil`.
/// `path` without its last component, and that component. `nil` for the root.
func splitLast(_ path: String) -> (folder: String, name: String)? {
    let bytes = path.utf8
    guard let slash = bytes.lastIndex(of: UInt8(ascii: "/")) else {
        return nil
    }
    let name = String(decoding: bytes[bytes.index(after: slash)...], as: UTF8.self)
    let folder = String(decoding: bytes[..<slash], as: UTF8.self)
    return name.isEmpty ? nil : (folder.isEmpty ? "/" : folder, name)
}

func join(_ folder: String, _ name: String) -> String {
    folder.utf8.last == UInt8(ascii: "/") ? folder + name : folder + "/" + name
}

/// Sondaki `/` olmadan yol: onunla bir sembolik bağ izlenirdi
/// The path without a trailing `/`, which would make a symbolic link be followed
func path(of url: URL) -> String {
    var bytes = Array(url.path(percentEncoded: false).utf8)
    while bytes.count > 1, bytes.last == UInt8(ascii: "/") {
        bytes.removeLast()
    }
    return String(decoding: bytes, as: UTF8.self)
}
