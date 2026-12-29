import Darwin
import FileAccess
import Foundation

/// Bir konumu `getattrlistbulk` ile tek iş parçacığında tarar. Çağıran iş parçacığını engeller.
/// Yalnızca klasörleri açar, dosya içeriği açmaz; sembolik bağları izlemez ve bağlama
/// noktalarını geçmez. Konum başlangıç diskinin köküyse Data birimini ikinci geçişte okur.
///
/// Scans a location with `getattrlistbulk` on one thread. It blocks the calling thread. Only
/// folders are opened, never file contents; symbolic links are not followed and mount points are
/// not crossed. If the location is the root of the start-up disk, the Data volume is read in a
/// second pass.
public struct TreeScanner: Sendable {
    /// Aynı anda açık tutulan alt klasör sayısı; kök buna ek olarak açık kalır
    /// Subfolders held open at once; the root stays open on top of these
    var openDirectoryLimit = 32
    var bufferSize = 128 * 1024
    var nameStoreLimit = ScanTreeBuilder.maximumNameStore
    var downloadsAreDisabled: @Sendable () -> Bool = { DatalessPolicy.downloadsAreDisabled }
    var startupDisk = StartupDiskLayout()
    /// Testler çağrının desteklenmediği bir dosya sistemini taklit edebilsin diye
    /// So that tests can stand in for a file system that does not support the call
    var bulkList: @Sendable (Int32, inout attrlist, UnsafeMutableRawBufferPointer) -> Int32 = {
        getattrlistbulk($0, &$1, $2.baseAddress!, $2.count, BulkAttributes.options)
    }
    /// Testler bir girdinin gerçekte kuramayacakları bir özniteliğini (firmlink, dataless,
    /// bağlama noktası) verebilsin diye
    /// So that tests can give an entry an attribute they cannot set up for real (firmlink,
    /// dataless, mount point)
    var adjustEntry: (@Sendable (String, inout BulkEntry) -> Void)?
    /// Testler taramanın ortasında dosya sistemini değiştirebilsin diye, listelenen her
    /// klasörün adıyla çağrılır.
    /// Called with the name of each listed folder, so tests can change the file system mid-scan.
    var didList: @Sendable (String) -> Void = { _ in }
    /// Başlangıç diskinde her geçiş bitince numarasıyla çağrılır
    /// Called with its number as each pass over the start-up disk ends
    var didFinishPass: @Sendable (Int) -> Void = { _ in }
    /// Geliştirme derlemesinde klonların açıklayamadığı fazlalık bulununca
    /// When a development build finds an excess that clones do not explain
    var didFindDoubleCount: @Sendable (UInt64) -> Void = { _ in }

    public init() {}

    public func scan(_ lease: AccessLease) throws(ScanError) -> ScanTree {
        try walk(lease, details: .none).tree
    }

    /// `scan` ile aynı kurallar; `details` istenirse dosyaların paylaşım bilgisi de okunur
    /// The rules of `scan`; with `details` the sharing information of files is read too
    func walk(
        _ lease: AccessLease, details: DetailScope
    ) throws(ScanError) -> (tree: ScanTree, details: [FileDetail]) {
        guard downloadsAreDisabled() else {
            throw .downloadPolicyNotInEffect
        }
        let path = try Self.path(of: lease)
        // Bayt üzerinde bölünür: birleştirici işaretle başlayan ad `/` ile tek harf sayılır
        // Split on bytes: a name starting with a combining mark merges with `/` as a character
        let name =
            path.utf8.split(separator: UInt8(ascii: "/")).last.map {
                String(decoding: $0, as: UTF8.self)
            } ?? path

        var status = stat()
        let descriptor = Self.retryingInterrupted {
            open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK)
        }
        if descriptor < 0 {
            // Kök okunamıyorsa sonuç tek düğümlü, işaretli bir ağaçtır
            // An unreadable root gives a marked tree of one node
            let code = errno
            guard code == EACCES || code == EPERM || code == EDEADLK,
                stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR
            else {
                throw .locationUnavailable(code: code)
            }
            var root = Self.rootNode(status)
            root.flags.formUnion(Self.flags(forError: code))
            return (try builder(path: path, name: name, root: root).finish(), [])
        }
        defer { close(descriptor) }
        guard fstat(descriptor, &status) == 0 else {
            throw .systemFailure(code: errno)
        }

        var root = Self.rootNode(status)
        // Yerelde olmayan klasör listelenmez / A folder that is not local is not listed
        if status.st_flags & UInt32(SF_DATALESS) != 0 {
            root.flags.insert(.notLocal)
            return (try builder(path: path, name: name, root: root).finish(), [])
        }
        root.sizes.allocated = Self.allocatedSize(status)

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        var walk = Walk(
            scanner: self, lease: lease, buffer: buffer,
            builder: try builder(path: path, name: name, root: root), details: details)
        try walk.run(from: descriptor)
        if path == startupDisk.root {
            didFinishPass(1)
            try walk.runDataPass(from: descriptor, path: startupDisk.data)
            didFinishPass(2)
        }
        let found = walk.details
        return (walk.finish(), found)
    }

    func builder(
        path: String, name: String, root: NewNode
    ) throws(ScanError) -> ScanTreeBuilder {
        var root = root
        var packages = PackageTypes()
        if root.flags.contains(.directory), packages.isPackage(name: name.utf8) {
            root.flags.insert(.package)
        }
        return try ScanTreeBuilder(
            rootPath: path, rootName: Array(name.utf8), root: root,
            nameStoreLimit: nameStoreLimit)
    }

    static func retryingInterrupted(_ call: () -> Int32) -> Int32 {
        while true {
            let result = call()
            if result >= 0 || errno != EINTR {
                return result
            }
        }
    }

    /// Kiralanan konumun sembolik bağsız yolu; ağacın kimlikleri bu yolla uyuşur.
    /// The path of the leased location free of symbolic links, so the identities match it.
    static func path(of lease: AccessLease) throws(ScanError) -> String {
        let url: URL
        do {
            url = try lease.location()
        } catch {
            throw .accessReleased
        }
        var path = url.path(percentEncoded: false)
        // Başarısızsa hatayı `open` bildirir / If it fails, `open` reports the error
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func rootNode(_ status: stat) -> NewNode {
        NewNode(
            flags: .directory, device: status.st_dev, inode: status.st_ino,
            modificationTime: modificationTime(status))
    }

    /// FAT `ATTR_FILE_ALLOCSIZE` döndürmez; o zaman `st_blocks` okunur
    /// FAT does not return `ATTR_FILE_ALLOCSIZE`; `st_blocks` is read then
    static func allocatedSize(of name: UnsafePointer<CChar>, in folder: Int32) -> Int64? {
        var status = stat()
        guard fstatat(folder, name, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            return nil
        }
        return Int64(clamping: allocatedSize(status))
    }

    static func allocatedSize(_ status: stat) -> UInt64 {
        let (bytes, overflow) = UInt64(max(status.st_blocks, 0)).multipliedReportingOverflow(
            by: 512)
        return overflow ? .max : bytes
    }

    static func modificationTime(_ status: stat) -> FileTime {
        FileTime(seconds: status.st_mtimespec.tv_sec, nanoseconds: status.st_mtimespec.tv_nsec)
    }

    static func flags(forError code: Int32) -> NodeFlags {
        switch code {
        case EACCES: .permissionDenied
        case EPERM: .privacyDenied
        case EDEADLK: .notLocal
        default: .readFailed
        }
    }

    /// Bir tampon girdisinin ağaca nasıl gireceği / How a buffer entry enters the tree
    static func node(for entry: BulkEntry, parentDevice: Int32) -> NewNode {
        var node = NewNode(device: entry.device ?? parentDevice)
        node.inode = entry.inode ?? 0
        node.modificationTime = entry.modificationTime ?? node.modificationTime
        node.linkCount = entry.linkCount ?? 1
        // `sys/vnode.h`: `VREG` 1, `VDIR` 2, `VLNK` 5
        let isDirectory = entry.objectType == 2
        if isDirectory {
            node.flags.insert(.directory)
        } else if entry.objectType == 5 {
            node.flags.insert(.symbolicLink)
        } else if entry.objectType != 1 {
            node.flags.insert(.special)
        }
        if entry.errorCode != 0 {
            // Boyut okunamadı; `.notLocal` da olsa toplam eksiktir
            // The size was not read; the total is incomplete even when it is `.notLocal`
            node.flags.formUnion(flags(forError: entry.errorCode))
            node.flags.insert(.sizeIsLowerBound)
            return node
        }
        if entry.inode == nil || entry.objectType == nil {
            node.flags.insert(.readFailed)
        }
        if !isDirectory {
            if let allocated = entry.allocatedSize, let logical = entry.dataLength {
                node.sizes = NodeSizes(
                    allocated: UInt64(max(allocated, 0)), logical: UInt64(max(logical, 0)))
            } else {
                node.flags.insert(.readFailed)
            }
        }
        // Tetikleyiciyi açmak bir birim bağlatabilir / Opening a trigger could mount a volume
        let mounted = UInt32(DIR_MNTSTATUS_MNTPOINT) | UInt32(DIR_MNTSTATUS_TRIGGER)
        if let status = entry.mountStatus, status & mounted != 0 {
            node.flags.insert(.mountPoint)
        }
        let bsdFlags = entry.bsdFlags ?? 0
        if bsdFlags & UInt32(SF_FIRMLINK) != 0 {
            node.flags.insert(.firmlink)
        }
        if bsdFlags & UInt32(SF_DATALESS) != 0 {
            node.flags.insert(.notLocal)
        }
        if (entry.extendedFlags ?? 0) & UInt64(EF_MAY_SHARE_BLOCKS) != 0 {
            node.flags.insert(.mayShareBlocks)
        }
        return node
    }
}

/// Başlangıç diskinin iki geçişi: `root` taranır, sonra ona göre `data` altındaki birim
/// The two passes over the start-up disk: `root` is scanned, then the volume at `data` below it
struct StartupDiskLayout: Sendable {
    var root = "/"
    var data = ["System", "Volumes", "Data"]
}
