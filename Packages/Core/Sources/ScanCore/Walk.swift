import Darwin
import FileAccess

/// Derinlik öncelikli yürüyüş. Özyineleme yoktur ve yol kurulmaz: her klasör üst klasörünün
/// tanıtıcısından adıyla açılır, böylece `PATH_MAX`'tan derin ağaçlar da okunur. Yalnızca en
/// derindeki birkaç klasör açık tutulur; kapatılan üst klasör geri dönüşte `..` ile yeniden
/// açılır ve kimliği denetlenir.
///
/// A depth first walk. There is no recursion and no path is built: each folder is opened by name
/// from the descriptor of its parent, so trees deeper than `PATH_MAX` work too. Only the deepest
/// few folders stay open; a closed parent is reopened through `..` on the way back and its
/// identity is checked.
struct Walk {
    let scanner: TreeScanner
    let lease: AccessLease
    let buffer: UnsafeMutableRawBufferPointer
    var builder: ScanTreeBuilder
    let detailScope: DetailScope
    private(set) var details: [FileDetail] = []
    private var packages = PackageTypes()
    /// Birinci geçişte firmlink üzerinden girilen klasörler
    /// Folders entered through a firmlink in the first pass
    private var firmlinkTargets: Set<FileID> = []
    /// İkinci geçişte ve Data altında boşalacak alan okunurken girilmeyen klasörler
    /// Folders not entered in the second pass, or when reading freed space below Data
    var countedElsewhere: Set<FileID> = []
    /// Sabit bağlı klasörlerden girilenler / Folders with hard links that have been entered
    private var enteredLinks: Set<FileID> = []
    /// Kök birimde klon ve anlık görüntü olamaz / The root volume holds no clones or snapshots
    var ownsItsBlocks = false
    /// Klasörler `getattrlistbulk` yerine `readdir` ile listelenir
    /// Folders are listed with `readdir` instead of `getattrlistbulk`
    private var usesFallback = false

    private struct Frame {
        let node: UInt32
        /// Kapatıldıysa -1 / -1 once closed
        var descriptor: Int32
        /// Henüz bakılmamış alt klasörler, ada göre tersten; sondan alınır
        /// Subfolders not looked at yet, by name in reverse; taken from the end
        var pending: [UInt32] = []
    }

    private var frames: [Frame] = []
    /// Kökten sonraki en sığ açık çerçeve / The shallowest open frame after the root
    private var firstOpen = 1

    init(
        scanner: TreeScanner, lease: AccessLease, buffer: UnsafeMutableRawBufferPointer,
        builder: ScanTreeBuilder, details: DetailScope
    ) {
        self.scanner = scanner
        self.lease = lease
        self.buffer = buffer
        self.builder = builder
        detailScope = details
    }

    /// `node` ve altını okur. Kök tanıtıcısını çağıran kapatır.
    /// Reads `node` and what is below it. The caller closes the root descriptor.
    mutating func run(from root: Int32, at node: UInt32 = 0) throws(ScanError) {
        firstOpen = 1
        defer {
            for frame in frames.dropFirst() where frame.descriptor >= 0 {
                close(frame.descriptor)
            }
            frames.removeAll()
        }
        try enter(node, descriptor: root)
        while let top = frames.indices.last {
            try checkLease()
            guard let child = nextFolder(in: top) else {
                try leave()
                continue
            }
            if let descriptor = try openFolder(child, in: frames[top].descriptor, firstVisit: true)
            {
                try enter(child, descriptor: descriptor)
            } else {
                release(child)
            }
        }
    }

    /// İkinci geçiş: birinci geçiş bittikten sonra Data birimini, orada bağlama noktası olarak
    /// görülen düğümün altına okur. Firmlink ile girilmiş klasörlere girilmez.
    ///
    /// The second pass: after the first has ended, reads the Data volume below the node where it
    /// was seen as a mount point. Folders already entered through a firmlink are not entered.
    mutating func runDataPass(from root: Int32, path: [String]) throws(ScanError) {
        guard let node = builder.node(at: path.map { Array($0.utf8) }),
            builder.flags(of: node).contains(.mountPoint)
        else {
            return
        }
        countedElsewhere = firmlinkTargets
        let relative = path.joined(separator: "/")
        let descriptor = TreeScanner.retryingInterrupted {
            openat(
                root, relative,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        }
        guard descriptor >= 0 else {
            let code = errno
            try checkResources(code)
            builder.add(flags: TreeScanner.flags(forError: code), to: node)
            return
        }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            builder.add(flags: .readFailed, to: node)
            return
        }
        // Düğüm artık örttüğü klasör değil, bağlı birimin köküdür
        // The node now stands for the root of the mounted volume, not the folder it covers
        try builder.setDevice(status.st_dev, of: node)
        builder.setIdentity(
            inode: status.st_ino, modificationTime: TreeScanner.modificationTime(status), of: node)
        builder.add(allocatedSize: TreeScanner.allocatedSize(status), to: node)
        // Ancak açılabilen birim girilmiş sayılır / Only a volume that opened counts as entered
        builder.add(flags: .otherSystemData, to: node)
        try run(from: descriptor, at: node)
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
            && flags.isDisjoint(
                with: [.mountPoint, .notLocal, .symbolicLink, .countedElsewhere, .unreadable])
    }

    private mutating func nextFolder(in index: Int) -> UInt32? {
        while let child = frames[index].pending.popLast() {
            if isFolderToRead(child), claim(child) {
                return child
            }
        }
        return nil
    }

    /// Sabit bağlı klasöre tek yoldan girilir. Klasörler ad sırasında gezildiği için bu, yolu
    /// ilk sırada olandır. Boşalacak alan okunurken hiç girilmez: öteki yol içeriği tutar.
    /// A folder with hard links is entered by one path only. Folders are walked in name order, so
    /// it is the path that sorts first. When reading freed space it is not entered at all: the
    /// other path keeps the contents.
    private mutating func claim(_ node: UInt32) -> Bool {
        guard builder.flags(of: node).contains(.hardLink) else {
            return true
        }
        if detailScope == .all {
            return false
        }
        if enteredLinks.insert(folderID(of: node)).inserted {
            return true
        }
        builder.add(flags: .countedElsewhere, to: node)
        return false
    }

    /// Açılamayan yol klasörü tutmaz; sıradaki yol dener
    /// A path that could not be opened does not hold the folder; the next one may try
    private mutating func release(_ node: UInt32) {
        if builder.flags(of: node).contains(.hardLink) {
            enteredLinks.remove(folderID(of: node))
        }
    }

    private func folderID(of node: UInt32) -> FileID {
        FileID(device: builder.device(of: node), inode: builder.inode(of: node))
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
            .filter { builder.flags(of: $0).contains(.directory) }
            .sorted {
                builder.nameBytes(of: $1).lexicographicallyPrecedes(builder.nameBytes(of: $0))
            }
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
            frames[parent].pending = []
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
            firmlinkTargets.insert(FileID(device: status.st_dev, inode: status.st_ino))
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
        if usesFallback {
            return try listWithoutBulk(node, descriptor: descriptor)
        }
        let isDetailed = detailScope != .none
        var request = BulkAttributes.request(detail: isDetailed)
        let device = builder.device(of: node)
        var isFirstCall = true
        while true {
            try checkLease()
            let count = scanner.bulkList(descriptor, &request, buffer)
            if count == 0 {
                return
            }
            if count < 0 {
                let code = errno
                if code == EINTR {
                    continue
                }
                // Dosya sistemi çağrıyı desteklemiyor; bütün birim `readdir` ile okunur
                // The file system lacks the call; the whole volume is read with `readdir`
                if node == frames.first?.node, isFirstCall, code == ENOTSUP || code == EINVAL {
                    usesFallback = true
                    return try listWithoutBulk(node, descriptor: descriptor)
                }
                try checkResources(code)
                builder.add(flags: TreeScanner.flags(forError: code), to: node)
                return
            }
            isFirstCall = false
            var reader = AttributeBufferReader(
                UnsafeRawBufferPointer(buffer), entryCount: Int(count), detail: isDetailed)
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
                try add(entry, to: node, device: device, in: descriptor)
            }
        }
    }

    private mutating func listWithoutBulk(
        _ node: UInt32, descriptor: Int32
    ) throws(ScanError) {
        let device = builder.device(of: node)
        var stream: DirectoryStream
        do {
            stream = try DirectoryStream(descriptor)
        } catch {
            try checkResources(error.code)
            builder.add(flags: TreeScanner.flags(forError: error.code), to: node)
            return
        }
        defer { stream.close() }
        while true {
            try checkLease()
            let entry: BulkEntry?
            do {
                entry = try stream.next(parentDevice: device)
            } catch {
                builder.add(flags: TreeScanner.flags(forError: error.code), to: node)
                return
            }
            guard let entry else {
                return
            }
            try add(entry, to: node, device: device, in: descriptor)
        }
    }

    /// İki listeleme yolunun da girdisi ağaca buradan girer
    /// The entries of both ways of listing enter the tree here
    private mutating func add(
        _ entry: BulkEntry, to parent: UInt32, device: Int32, in descriptor: Int32
    ) throws(ScanError) {
        guard let name = entry.name else {
            builder.add(flags: .readFailed, to: parent)
            return
        }
        var complete = entry
        if let adjust = scanner.adjustEntry {
            adjust(String(decoding: name, as: UTF8.self), &complete)
        }
        if complete.errorCode == 0, complete.objectType != 2, complete.allocatedSize == nil {
            // Ayrıştırıcı adın ardında NUL olduğunu denetlemiştir
            // The parser has checked that a NUL follows the name
            complete.allocatedSize = TreeScanner.allocatedSize(
                of: name.baseAddress!.assumingMemoryBound(to: CChar.self), in: descriptor)
        }
        var node = TreeScanner.node(for: complete, parentDevice: device)
        if node.flags.contains(.directory) {
            if complete.folderLinkCount ?? 1 > 1 {
                node.flags.insert(.hardLink)
            }
            if packages.isPackage(name: name) {
                node.flags.insert(.package)
            }
            if countedElsewhere.contains(FileID(device: node.device, inode: node.inode)) {
                node.flags.insert(.countedElsewhere)
            }
        } else if detailScope == .all
            || (detailScope == .sharing && node.flags.contains(.mayShareBlocks))
        {
            details.append(FileDetail(complete, node: node, ownsItsBlocks: ownsItsBlocks))
        }
        try builder.append(node, name: name, to: parent)
    }
}
