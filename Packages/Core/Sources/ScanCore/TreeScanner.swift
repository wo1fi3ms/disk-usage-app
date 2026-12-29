import Darwin
import FileAccess
import Foundation

/// Bir konumu `getattrlistbulk` ile tek iş parçacığında tarar. Çağıran iş parçacığını engeller.
/// Yalnızca klasörleri açar, dosya içeriği açmaz; sembolik bağları izlemez ve bağlama
/// noktalarını geçmez.
///
/// Scans a location with `getattrlistbulk` on one thread. It blocks the calling thread. Only
/// folders are opened, never file contents; symbolic links are not followed and mount points are
/// not crossed.
public struct TreeScanner: Sendable {
    /// Aynı anda açık tutulan alt klasör sayısı; kök buna ek olarak açık kalır
    /// Subfolders held open at once; the root stays open on top of these
    var openDirectoryLimit = 32
    var bufferSize = 128 * 1024
    var nameStoreLimit = ScanTreeBuilder.maximumNameStore
    var downloadsAreDisabled: @Sendable () -> Bool = { DatalessPolicy.downloadsAreDisabled }
    /// Testler taramanın ortasında dosya sistemini değiştirebilsin diye, listelenen her
    /// klasörün adıyla çağrılır.
    /// Called with the name of each listed folder, so tests can change the file system mid-scan.
    var didList: @Sendable (String) -> Void = { _ in }

    public init() {}

    public func scan(_ lease: AccessLease) throws(ScanError) -> ScanTree {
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
            let builder = try ScanTreeBuilder(
                rootPath: path, rootName: Array(name.utf8), root: root,
                nameStoreLimit: nameStoreLimit)
            return builder.finish()
        }
        defer { close(descriptor) }
        guard fstat(descriptor, &status) == 0 else {
            throw .systemFailure(code: errno)
        }

        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        var root = Self.rootNode(status)
        root.sizes.allocated = Self.allocatedSize(status)
        var walk = Walk(
            scanner: self, lease: lease, buffer: buffer,
            builder: try ScanTreeBuilder(
                rootPath: path, rootName: Array(name.utf8), root: root,
                nameStoreLimit: nameStoreLimit))
        try walk.run(from: descriptor)
        return walk.finish()
    }

    fileprivate static func retryingInterrupted(_ call: () -> Int32) -> Int32 {
        while true {
            let result = call()
            if result >= 0 || errno != EINTR {
                return result
            }
        }
    }

    /// Kiralanan konumun sembolik bağsız yolu; ağacın kimlikleri bu yolla uyuşur.
    /// The path of the leased location free of symbolic links, so the identities match it.
    private static func path(of lease: AccessLease) throws(ScanError) -> String {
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

    private static func rootNode(_ status: stat) -> NewNode {
        NewNode(
            flags: .directory, device: status.st_dev, inode: status.st_ino,
            modificationTime: modificationTime(status))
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

/// Derinlik öncelikli yürüyüş. Özyineleme yoktur ve yol kurulmaz: her klasör üst klasörünün
/// tanıtıcısından adıyla açılır, böylece `PATH_MAX`'tan derin ağaçlar da okunur. Yalnızca en
/// derindeki birkaç klasör açık tutulur; kapatılan üst klasör geri dönüşte `..` ile yeniden
/// açılır ve kimliği denetlenir.
///
/// A depth first walk. There is no recursion and no path is built: each folder is opened by name
/// from the descriptor of its parent, so trees deeper than `PATH_MAX` work too. Only the deepest
/// few folders stay open; a closed parent is reopened through `..` on the way back and its
/// identity is checked.
private struct Walk {
    let scanner: TreeScanner
    let lease: AccessLease
    let buffer: UnsafeMutableRawBufferPointer
    var builder: ScanTreeBuilder

    private struct Frame {
        let node: UInt32
        /// Kapatıldıysa -1 / -1 once closed
        var descriptor: Int32
        /// Henüz bakılmamış çocuklar / Children not looked at yet
        var pending: Range<UInt32> = 0..<0
    }

    private var frames: [Frame] = []
    /// Kökten sonraki en sığ açık çerçeve / The shallowest open frame after the root
    private var firstOpen = 1

    init(
        scanner: TreeScanner, lease: AccessLease, buffer: UnsafeMutableRawBufferPointer,
        builder: ScanTreeBuilder
    ) {
        self.scanner = scanner
        self.lease = lease
        self.buffer = buffer
        self.builder = builder
    }

    /// Kök tanıtıcısını çağıran kapatır / The caller closes the root descriptor
    mutating func run(from root: Int32) throws(ScanError) {
        defer {
            for frame in frames.dropFirst() where frame.descriptor >= 0 {
                close(frame.descriptor)
            }
        }
        try enter(0, descriptor: root)
        while let top = frames.indices.last {
            try checkLease()
            guard let child = nextFolder(in: top) else {
                try leave()
                continue
            }
            if let descriptor = try openFolder(child, in: frames[top].descriptor, firstVisit: true)
            {
                try enter(child, descriptor: descriptor)
            }
        }
    }

    private func checkLease() throws(ScanError) {
        if lease.isReleased {
            throw .accessReleased
        }
    }

    consuming func finish() -> ScanTree {
        builder.finish()
    }

    private func isFolderToRead(_ node: UInt32) -> Bool {
        let flags = builder.flags(of: node)
        return flags.contains(.directory)
            && flags.isDisjoint(with: [.mountPoint, .notLocal, .symbolicLink, .unreadable])
    }

    private mutating func nextFolder(in index: Int) -> UInt32? {
        while let child = frames[index].pending.first {
            frames[index].pending.removeFirst()
            if isFolderToRead(child) {
                return child
            }
        }
        return nil
    }

    private mutating func enter(_ node: UInt32, descriptor: Int32) throws(ScanError) {
        // Listeleme hata verirse tanıtıcı kapansın diye önce çerçeve eklenir
        // The frame goes in first, so the descriptor is closed if listing throws
        frames.append(Frame(node: node, descriptor: descriptor))
        if frames.count - firstOpen > scanner.openDirectoryLimit {
            close(frames[firstOpen].descriptor)
            frames[firstOpen].descriptor = -1
            firstOpen += 1
        }
        try list(node, descriptor: descriptor)
        frames[frames.count - 1].pending = builder.children(of: node)
        let name = String(decoding: builder.nameBytes(of: node), as: UTF8.self)
        scanner.didList(name)
    }

    private mutating func leave() throws(ScanError) {
        let finished = frames.removeLast()
        defer {
            if frames.count > 0, finished.descriptor >= 0 {
                close(finished.descriptor)
            }
        }
        let parent = frames.count - 1
        guard parent > 0, frames[parent].descriptor < 0 else {
            return
        }
        firstOpen = parent
        let unvisited = frames[parent].pending.filter(isFolderToRead)
        if let descriptor = try reopen(
            parent, child: finished.descriptor, fromRoot: !unvisited.isEmpty)
        {
            frames[parent].descriptor = descriptor
        } else if !unvisited.isEmpty {
            // Girilemeyen alt klasörler boş görünmesin
            // The folders that will not be entered must not look empty
            builder.add(flags: .readFailed, to: frames[parent].node)
            for folder in unvisited {
                builder.add(flags: .readFailed, to: folder)
            }
            frames[parent].pending = 0..<0
        }
    }

    /// Önce `..`; tutmazsa (klasör taşınmışsa) ve okunacak klasör kaldıysa kökten adlarla
    /// yeniden yürünür.
    /// `..` first; if that does not match (the folder moved) and folders are left to read, walk
    /// down again from the root.
    private mutating func reopen(
        _ depth: Int, child: Int32, fromRoot: Bool
    ) throws(ScanError) -> Int32? {
        if child >= 0,
            let descriptor = try openFolder(
                frames[depth].node, in: child, name: [UInt8(ascii: "."), UInt8(ascii: ".")])
        {
            return descriptor
        }
        guard fromRoot else {
            return nil
        }
        var current = frames[0].descriptor
        for level in 1...depth {
            let previous = current
            defer {
                if level > 1 {
                    close(previous)
                }
            }
            guard let next = try openFolder(frames[level].node, in: previous, firstVisit: false)
            else {
                return nil
            }
            current = next
        }
        return current
    }

    /// İlk ziyarette hata düğüme yazılır / On a first visit the error is written to the node
    private mutating func openFolder(
        _ node: UInt32, in parent: Int32, firstVisit: Bool
    ) throws(ScanError) -> Int32? {
        try openFolder(
            node, in: parent, name: Array(builder.nameBytes(of: node)), firstVisit: firstVisit)
    }

    /// Klasörü açar ve listede görülen klasör olduğunu denetler.
    /// Opens a folder and checks that it is the one seen in the listing.
    private mutating func openFolder(
        _ node: UInt32, in parent: Int32, name: [UInt8], firstVisit: Bool = false
    ) throws(ScanError) -> Int32? {
        let terminated = name.map { CChar(bitPattern: $0) } + [0]
        let descriptor = TreeScanner.retryingInterrupted {
            openat(parent, terminated, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            let code = errno
            try checkResources(code)
            if firstVisit {
                builder.add(flags: TreeScanner.flags(forError: code), to: node)
            }
            return nil
        }
        var status = stat()
        let found = fstat(descriptor, &status) == 0
        // Firmlink girdisinin numarası hedefinkinden farklıdır; `lstat` hedefi verir
        // A firmlink entry has another number than its target, which is what `lstat` gives
        let isNewFirmlink = firstVisit && builder.flags(of: node).contains(.firmlink)
        let sameDevice = found && status.st_dev == builder.device(of: node)
        guard sameDevice, isNewFirmlink || status.st_ino == builder.inode(of: node) else {
            close(descriptor)
            if firstVisit {
                // Listelemeden sonra üstüne birim bağlanmış olabilir
                // A volume may have been mounted on it after the listing
                builder.add(flags: found && !sameDevice ? .mountPoint : .readFailed, to: node)
            }
            return nil
        }
        if firstVisit {
            // Klasörün kendi blokları: APFS ve HFS+'ta sıfır, exFAT ve FAT'te değil
            // The folder's own blocks: none on APFS and HFS+, some on exFAT and FAT
            builder.add(allocatedSize: TreeScanner.allocatedSize(status), to: node)
        }
        if isNewFirmlink {
            builder.setIdentity(
                inode: status.st_ino, modificationTime: TreeScanner.modificationTime(status),
                of: node)
        }
        return descriptor
    }

    private func checkResources(_ code: Int32) throws(ScanError) {
        if code == EMFILE || code == ENFILE || code == ENOMEM {
            throw .systemFailure(code: code)
        }
    }

    private mutating func list(_ node: UInt32, descriptor: Int32) throws(ScanError) {
        var request = BulkAttributes.request()
        let device = builder.device(of: node)
        while true {
            try checkLease()
            let count = getattrlistbulk(
                descriptor, &request, buffer.baseAddress!, buffer.count, BulkAttributes.options)
            if count == 0 {
                return
            }
            if count < 0 {
                let code = errno
                if code == EINTR {
                    continue
                }
                if node == 0, code == ENOTSUP || code == EINVAL {
                    throw .unsupportedFileSystem
                }
                try checkResources(code)
                builder.add(flags: TreeScanner.flags(forError: code), to: node)
                return
            }
            var reader = AttributeBufferReader(
                UnsafeRawBufferPointer(buffer), entryCount: Int(count))
            while true {
                let entry: BulkEntry?
                do {
                    entry = try reader.next()
                } catch {
                    builder.add(flags: .readFailed, to: node)
                    return
                }
                guard let entry else {
                    break
                }
                guard let name = entry.name else {
                    builder.add(flags: .readFailed, to: node)
                    continue
                }
                var complete = entry
                if complete.errorCode == 0, complete.objectType != 2, complete.allocatedSize == nil
                {
                    complete.allocatedSize = allocatedSize(of: name, in: descriptor)
                }
                try builder.append(
                    TreeScanner.node(for: complete, parentDevice: device), name: name, to: node)
            }
        }
    }

    /// FAT `ATTR_FILE_ALLOCSIZE` döndürmez; o zaman `st_blocks` okunur. Ayrıştırıcı adın
    /// ardında NUL olduğunu denetlemiştir.
    /// FAT does not return `ATTR_FILE_ALLOCSIZE`; `st_blocks` is read then. The parser has
    /// checked that a NUL follows the name.
    private func allocatedSize(of name: UnsafeRawBufferPointer, in descriptor: Int32) -> Int64? {
        var status = stat()
        let terminated = name.baseAddress!.assumingMemoryBound(to: CChar.self)
        guard fstatat(descriptor, terminated, &status, AT_SYMLINK_NOFOLLOW) == 0 else {
            return nil
        }
        return Int64(clamping: TreeScanner.allocatedSize(status))
    }
}
