import Darwin

/// `getattrlistbulk` desteklemeyen dosya sistemi için klasör listeleme: açık tanıtıcı üzerinde
/// `readdir` ve her girdi için `fstatat`. Yol kurulmaz ve çalışma klasörü değişmez; yürüyüşün
/// bütün kuralları (bağlar izlenmez, bağlama noktası geçilmez) aynen geçerlidir.
///
/// Lists a folder of a file system without `getattrlistbulk`: `readdir` on the open descriptor
/// and `fstatat` per entry. No path is built and the working folder is not changed, so all the
/// rules of the walk hold as they are (no following of links, no crossing of mount points).
struct DirectoryStream {
    struct Failure: Error {
        let code: Int32
    }

    private let stream: UnsafeMutablePointer<DIR>
    private let folder: Int32

    /// `descriptor` çağıranındır; akış kendi tanıtıcısını açar ve `close` ile kapatılmalıdır
    /// `descriptor` stays the caller's; the stream opens its own and has to be closed
    init(_ descriptor: Int32) throws(Failure) {
        folder = descriptor
        let own = openat(descriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
        guard own >= 0 else {
            throw Failure(code: errno)
        }
        guard let stream = fdopendir(own) else {
            let code = errno
            Darwin.close(own)
            throw Failure(code: code)
        }
        self.stream = stream
    }

    func close() {
        closedir(stream)
    }

    /// Girdinin adı bir sonraki çağrıya kadar geçerlidir; `nil` klasörün sonu
    /// The name of an entry is valid until the next call; `nil` is the end of the folder
    mutating func next(parentDevice: Int32) throws(Failure) -> BulkEntry? {
        while true {
            errno = 0
            guard let item = readdir(stream) else {
                // Yarım liste tamam sayılmasın / A partial list must not pass as complete
                guard errno == 0 else {
                    throw Failure(code: errno)
                }
                return nil
            }
            let length = Int(item.pointee.d_namlen)
            let offset = MemoryLayout<dirent>.offset(of: \.d_name)!
            let name = UnsafeRawBufferPointer(
                start: UnsafeRawPointer(item) + offset, count: length)
            let dot = UInt8(ascii: ".")
            if length == 0 || (length <= 2 && name.allSatisfy { $0 == dot }) {
                continue
            }
            var entry = BulkEntry()
            entry.name = name
            var status = stat()
            let terminated = (UnsafeRawPointer(item) + offset).assumingMemoryBound(to: CChar.self)
            guard fstatat(folder, terminated, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
                entry.errorCode = errno
                entry.objectType = Self.objectType(ofEntry: Int32(item.pointee.d_type))
                return entry
            }
            entry.device = status.st_dev
            entry.inode = status.st_ino
            entry.modificationTime = TreeScanner.modificationTime(status)
            entry.bsdFlags = status.st_flags
            entry.objectType = Self.objectType(ofMode: status.st_mode)
            // Klasörde `st_nlink` bağ sayısı değildir / For a folder it is not the link count
            if status.st_mode & S_IFMT == S_IFDIR {
                readFolderAttributes(terminated, into: &entry)
                if status.st_dev != parentDevice {
                    entry.mountStatus =
                        (entry.mountStatus ?? 0) | UInt32(DIR_MNTSTATUS_MNTPOINT)
                }
            } else {
                entry.linkCount = UInt32(status.st_nlink)
                entry.allocatedSize = Int64(clamping: TreeScanner.allocatedSize(status))
                entry.dataLength = status.st_size
            }
            return entry
        }
    }

    /// Bağlama durumu (otomatik bağlama tetikleyicisi dahil) ve klasörün bağ sayısı `stat`'ta
    /// yoktur; her dosya sisteminde çalışan `getattrlistat` ile sorulur.
    /// The mount status (automount triggers included) and the link count of a folder are not in
    /// `stat`; `getattrlistat`, which works on every file system, is asked for them.
    private func readFolderAttributes(_ name: UnsafePointer<CChar>, into entry: inout BulkEntry) {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.dirattr = attrgroup_t(ATTR_DIR_LINKCOUNT) | attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        // Uzunluk, beş kümelik dönen öznitelikler, en çok iki değer
        // The length, the five groups of returned attributes, at most two values
        var words = [UInt32](repeating: 0, count: 8)
        let size = words.count * MemoryLayout<UInt32>.stride
        guard getattrlistat(folder, name, &request, &words, size, UInt(FSOPT_NOFOLLOW)) == 0 else {
            // Bağlama durumu bilinmeyen klasör açılmaz / Not opened without its mount status
            entry.errorCode = errno
            return
        }
        var next = 6
        if words[3] & attrgroup_t(ATTR_DIR_LINKCOUNT) != 0 {
            entry.folderLinkCount = words[next]
            next += 1
        }
        if words[3] & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 {
            entry.mountStatus = words[next]
        }
    }

    /// `sys/vnode.h` türleri / The types of `sys/vnode.h`
    private static func objectType(ofMode mode: mode_t) -> UInt32 {
        switch mode & S_IFMT {
        case S_IFREG: 1
        case S_IFDIR: 2
        case S_IFLNK: 5
        default: 0
        }
    }

    private static func objectType(ofEntry type: Int32) -> UInt32 {
        switch type {
        case DT_REG: 1
        case DT_DIR: 2
        case DT_LNK: 5
        default: 0
        }
    }
}
