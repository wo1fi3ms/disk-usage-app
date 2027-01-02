import Darwin
import Foundation
import LeasedAccess
import Synchronization

/// Bir konumu `getattrlistbulk` ile en çok 8 işçiyle tarar; işçiler ayrılmış iş parçacıklarıdır.
/// Yalnızca klasörleri açar, dosya içeriği açmaz; sembolik bağları izlemez ve bağlama
/// noktalarını geçmez. Konum başlangıç diskinin köküyse Data birimini ikinci geçişte okur.
///
/// Scans a location with `getattrlistbulk` with at most 8 workers on threads of their own. Only
/// folders are opened, never file contents; symbolic links are not followed and mount points are
/// not crossed. If the location is the root of the start-up disk, the Data volume is read in a
/// second pass. The tree does not depend on the number of workers.
public struct TreeScanner: Sendable {
    public static let maximumWorkers = 8

    /// 1 ile 8 arasına sıkıştırılır / Clamped to 1...8
    public var workers = TreeScanner.maximumWorkers
    var workerCount: Int { min(max(workers, 1), Self.maximumWorkers) }
    /// Bütün işçilerin aynı anda açık tuttuğu alt klasör sayısı, aralarında bölünür; her işçinin
    /// kökü ve devredilen işlerin üst klasörleri buna ek olarak açık kalır
    /// Subfolders all workers hold open at once, shared among them; the root of each worker's
    /// job and the parents of jobs handed over stay open on top of these
    var openDirectoryLimit = 64
    var openDirectoryShare: Int { max(openDirectoryLimit / workerCount, 1) }
    var progressInterval = Duration.milliseconds(100)
    package var stuckWorkers = StuckWorkers.shared
    /// Testler bir işçiyi takılmış gösterebilsin diye, her işçinin başında çağrılır
    /// Called as each worker starts, so tests can make one look stuck
    var workerDidStart: @Sendable () -> Void = {}
    var bufferSize = 128 * 1024
    var nameStoreLimit = ScanTreeBuilder.maximumNameStore
    var downloadsAreDisabled: @Sendable () -> Bool = { DatalessPolicy.downloadsAreDisabled }
    var startupDisk = StartupDiskLayout()
    /// Bundan fazla okuyan tarama `.treeTooLarge` ile durur; birimi `readSize`'dır
    /// A scan that reads more stops with `.treeTooLarge`; counted in `readSize`
    package var readLimit: Int?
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

    public init() {}

    /// Taramayı başlatır ve hemen döner. Bir önceki tarama kendiliğinden iptal edilmez.
    /// Starts a scan and returns at once. An earlier scan is not cancelled by itself.
    public func start(_ lease: AccessLease) throws(ScanError) -> Scan {
        let number = Self.lastNumber.wrappingAdd(1, ordering: .relaxed).newValue
        let (stream, continuation) = AsyncStream.makeStream(
            of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1))
        let meter = ProgressMeter(
            scan: number, interval: progressInterval, continuation: continuation)
        let run = try run(.location(lease), details: .none, meter: meter)
        return Scan(number: number, progress: stream, run: run)
    }

    /// `start` ile aynı tarama; bütün işçiler çıkana kadar çağıran iş parçacığını engeller
    /// The scan of `start`; blocks the calling thread until every worker has left
    public func scan(_ lease: AccessLease) throws(ScanError) -> ScanTree {
        try walk(lease, details: .none).tree
    }

    private static let lastNumber = Atomic<Int>(0)

    /// `scan` ile aynı kurallar; `details` istenirse dosyaların paylaşım bilgisi de okunur
    /// The rules of `scan`; with `details` the sharing information of files is read too
    func walk(
        _ lease: AccessLease, details: DetailScope
    ) throws(ScanError) -> (tree: ScanTree, details: [FileDetail]) {
        try run(.location(lease), details: details, meter: nil).completion.wait().get()
    }

    /// Her okumanın başladığı yer; indirme kuralı burada denetlenir
    /// Where every reading starts; the download rule is checked here
    func run(
        _ source: ScanRun.Source, details: DetailScope, meter: ProgressMeter?
    ) throws(ScanError) -> ScanRun {
        guard downloadsAreDisabled() else {
            throw .downloadPolicyNotInEffect
        }
        guard !stuckWorkers.isOverLimit else {
            throw .tooManyStuckWorkers
        }
        let run = ScanRun(scanner: self, source: source, details: details, meter: meter)
        try run.start()
        return run
    }

    /// Okunan bir öğenin sınırdan yediği pay: düğümü ve adı
    /// What an item read takes of the limit: its node and its name
    package static func readSize(nameLength: Int) -> Int {
        MemoryLayout<ScanTree.Node>.stride + nameLength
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
        if !isDirectory, bsdFlags & UInt32(UF_COMPRESSED) != 0 {
            node.flags.insert(.compressed)
        }
        if !isDirectory, (entry.extendedFlags ?? 0) & UInt64(EF_IS_SPARSE) != 0 {
            node.flags.insert(.sparse)
        }
        if (entry.extendedFlags ?? 0) & UInt64(EF_MAY_SHARE_BLOCKS) != 0 {
            node.flags.insert(.mayShareBlocks)
            // Yer tutmayan dosyada bir kez sayılacak bir şey yoktur
            // A file that takes no space has nothing to count once
            if !isDirectory, node.sizes.allocated > 0 {
                node.cloneID = entry.cloneID ?? 0
            }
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
