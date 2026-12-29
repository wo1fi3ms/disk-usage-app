import Darwin
import FileAccess

/// Hangi dosyaların paylaşım bilgisinin okunacağı / Whose sharing information is read
enum DetailScope {
    case none
    /// Yalnızca blok paylaşıyor olabilecekler / Only those that may share blocks
    case sharing
    case all
}

/// Klasör olmayan bir öğenin paylaşım bilgisi / The sharing information of a non-folder
struct FileDetail {
    var file: FileID
    var linkCount: UInt32
    var allocated: UInt64
    /// Silinirse hemen boşalacak bayt: kopya ya da anlık görüntüyle paylaşılmayanlar
    /// Bytes freed at once on deletion: those no clone or snapshot holds
    var privateSize: UInt64
    var cloneID: UInt64?

    init(
        file: FileID, linkCount: UInt32 = 1, allocated: UInt64, privateSize: UInt64,
        cloneID: UInt64? = nil
    ) {
        self.file = file
        self.linkCount = linkCount
        self.allocated = allocated
        self.privateSize = privateSize
        self.cloneID = cloneID
    }

    /// Özel boyut dönmezse dosyanın tamamı yalnızca klon ve anlık görüntü tutamayan bir dosya
    /// sisteminde boşalır sayılır; başka yerde hiçbir şey.
    /// Without a private size all of a file is taken as freed only on a file system that holds
    /// neither clones nor snapshots; anywhere else nothing.
    init(_ entry: BulkEntry, node: NewNode, ownsItsBlocks: Bool) {
        let isShared = !ownsItsBlocks || node.flags.contains(.mayShareBlocks)
        let fallback = isShared ? 0 : node.sizes.allocated
        self.init(
            file: FileID(device: node.device, inode: node.inode), linkCount: node.linkCount,
            allocated: node.sizes.allocated,
            privateSize: entry.privateSize.map { UInt64(max($0, 0)) } ?? fallback,
            cloneID: entry.cloneID)
    }

    /// Açık klasörün dosya sistemi klon ve anlık görüntü tutamıyor mu
    /// Whether the file system of the open folder holds neither clones nor snapshots
    static func ownsItsBlocks(_ descriptor: Int32) -> Bool {
        var status = statfs()
        guard fstatfs(descriptor, &status) == 0 else {
            return false
        }
        let type = withUnsafeBytes(of: status.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return ["hfs", "msdos", "exfat"].contains(type)
    }

    /// Bu dosyalar birlikte gidince en az boşalacak alan. Birden çok bağlı dosya yalnızca bütün
    /// bağları listedeyse sayılır.
    /// The least that is freed when these files go together. A file with several links counts
    /// only if all of its links are in the list.
    static func freedLowerBound(_ files: [FileDetail]) -> UInt64 {
        var seenLinks: [FileID: UInt32] = [:]
        var total: UInt64 = 0
        for file in files {
            if file.linkCount > 1 {
                seenLinks[file.file, default: 0] += 1
                guard seenLinks[file.file] == file.linkCount else {
                    continue
                }
            }
            total = saturatingSum(total, file.privateSize)
        }
        return total
    }
}

extension TreeScanner {
    /// Seçilen öğe (klasörse altıyla birlikte) kaldırılınca gerçekten en az ne kadar yer
    /// boşalacağını diskten okur. Klonların ve anlık görüntülerin tuttuğu bloklar, başka yerde
    /// bağı kalan dosyalar, okunamayan klasörler ve klasörlerin kendi blokları sayılmaz. Özel
    /// boyut yalnızca veri çatalını kapsadığı için sıkıştırılmış ve kaynak çatallı dosyalar eksik
    /// sayılır. Bağlama noktası, yerelde olmayan klasör, başka yerde sayılan klasör ve sabit
    /// bağlı klasör 0 verir. `lease` ağacın taradığı konum olmalıdır.
    ///
    /// Reads from disk the least space really freed when the chosen item (with what is below it)
    /// is removed. Blocks held by clones or snapshots, files with a link left elsewhere,
    /// unreadable folders and the own blocks of folders do not count. The private size covers
    /// the data fork only, so compressed files and resource forks are under-counted. A mount
    /// point, a folder that is not local, a folder counted elsewhere and a folder with hard
    /// links give 0. `lease` must be the location the tree was scanned from.
    public func freedSpaceLowerBound(
        of node: NodeID, in tree: ScanTree, lease: AccessLease
    ) throws(ScanError) -> UInt64 {
        guard downloadsAreDisabled() else {
            throw .downloadPolicyNotInEffect
        }
        guard try Self.path(of: lease) == tree.rootPath else {
            throw .itemChanged
        }
        var chain = [node]
        while let parent = tree.parent(of: chain[chain.count - 1]) {
            chain.append(parent)
        }
        chain.reverse()
        let flags = tree.flags(of: node)
        // Bağlama noktası geçilmez, yerelde olmayan klasör açılmaz. Ağaçta 0 görünen klasör ve
        // başka yolu olan klasör kaldırılınca bir şey boşalacağı söylenemez.
        // A mount point is not crossed, a folder that is not local is not opened. Nothing can be
        // promised for a folder shown as 0 or one that has another path.
        let isSkippedFolder =
            flags.contains(.directory)
            && !flags.isDisjoint(with: [.notLocal, .countedElsewhere, .hardLink])
        if flags.contains(.mountPoint) || isSkippedFolder {
            return 0
        }
        // Verisi olmayan dosyanın özel bloğu yoktur. exFAT ve FAT'te numarası kalıcı olmadığı
        // için kimlik denetimi onu "değişti" sayardı.
        // A file without data has no private blocks. On exFAT and FAT its number is not
        // persistent, so the identity check would take it as changed.
        if !flags.contains(.directory), tree.identity(of: node).dataLength == 0 {
            return 0
        }

        var descriptor = Self.retryingInterrupted {
            open(tree.rootPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            throw .locationUnavailable(code: errno)
        }
        defer { close(descriptor) }
        try Self.check(descriptor, is: tree.identity(of: chain[0]))

        let folders = flags.contains(.directory) ? chain.dropFirst() : chain.dropFirst().dropLast()
        for folder in folders {
            let name = tree.nameBytes(of: folder)
            let next = Self.retryingInterrupted {
                openat(
                    descriptor, name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            }
            guard next >= 0 else {
                switch errno {
                // Okunamayan klasör için hiçbir şey söylenemez
                // Nothing can be promised for a folder that cannot be read
                case EACCES, EPERM, EDEADLK:
                    return 0
                case EMFILE, ENFILE, ENOMEM:
                    throw .systemFailure(code: errno)
                default:
                    throw .itemChanged
                }
            }
            close(descriptor)
            descriptor = next
            try Self.check(descriptor, is: tree.identity(of: folder))
        }
        guard flags.contains(.directory) else {
            return try freedByFile(node, in: tree, folder: descriptor)
        }

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            throw .systemFailure(code: errno)
        }
        var walk = Walk(
            scanner: self, lease: lease, buffer: buffer,
            builder: try builder(
                path: tree.path(of: node), name: tree.name(of: node),
                root: Self.rootNode(status)),
            details: .all)
        walk.ownsItsBlocks = FileDetail.ownsItsBlocks(descriptor)
        // Data altında firmlink ile sayılmış klasör, seçilenin altında da sayılmaz
        // Below Data, a folder counted through a firmlink does not count inside the chosen one
        if chain.contains(where: { tree.flags(of: $0).contains(.otherSystemData) }) {
            walk.countedElsewhere = tree.foldersCountedThroughFirmlinks
        }
        try walk.run(from: descriptor)
        return FileDetail.freedLowerBound(walk.details)
    }

    private static func check(
        _ descriptor: Int32, is identity: NodeIdentity
    ) throws(ScanError) {
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_dev == identity.device,
            status.st_ino == identity.inode
        else {
            throw .itemChanged
        }
    }

    private func freedByFile(
        _ node: NodeID, in tree: ScanTree, folder: Int32
    ) throws(ScanError) -> UInt64 {
        var request = BulkAttributes.request(detail: true)
        // Hata ve bağlama durumu yalnızca toplu çağrıda ve klasörde anlamlıdır
        // The error and mount status make sense only for the bulk call and for folders
        request.commonattr &= ~attrgroup_t(truncatingIfNeeded: ATTR_CMN_ERROR)
        request.dirattr = 0
        var bytes = [UInt8](repeating: 0, count: 2048)
        let name = tree.nameBytes(of: node)
        var entry: BulkEntry? = bytes.withUnsafeMutableBytes { raw in
            let result = getattrlistat(
                folder, name, &request, raw.baseAddress!, raw.count,
                UInt(BulkAttributes.options) | UInt(FSOPT_NOFOLLOW))
            guard result == 0 else {
                return nil
            }
            var reader = AttributeBufferReader(
                UnsafeRawBufferPointer(raw), entryCount: 1, detail: true)
            var entry = try? reader.next()
            // Ad tamponu gösterir ve burada gerekmez / The name points into the buffer
            entry?.name = nil
            return entry
        }
        if entry != nil, entry?.allocatedSize == nil {
            entry?.allocatedSize = Self.allocatedSize(of: name, in: folder)
        }
        let identity = tree.identity(of: node)
        guard let entry, entry.inode == identity.inode, entry.device == identity.device else {
            throw .itemChanged
        }
        return FileDetail.freedLowerBound([
            FileDetail(
                entry, node: Self.node(for: entry, parentDevice: identity.device),
                ownsItsBlocks: FileDetail.ownsItsBlocks(folder))
        ])
    }
}

func saturatingSum(_ left: UInt64, _ right: UInt64) -> UInt64 {
    let (sum, overflow) = left.addingReportingOverflow(right)
    return overflow ? .max : sum
}
