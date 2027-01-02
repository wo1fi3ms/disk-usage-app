import Darwin
import Foundation
import LeasedAccess
import VolumeInfo

/// Derinlik öncelikli yürüyüş. Özyineleme yoktur ve yol kurulmaz: her klasör üst klasörünün
/// tanıtıcısından adıyla açılır, böylece `PATH_MAX`'tan derin ağaçlar da okunur. Yalnızca en
/// derindeki birkaç klasör açık tutulur; kapatılan üst klasör geri dönüşte `..` ile yeniden
/// açılır ve kimliği denetlenir.
///
/// A depth first walk. There is no recursion and no path is built: each folder is opened by name
/// from the descriptor of its parent, so trees deeper than `PATH_MAX` work too. Only the deepest
/// few folders stay open; a closed parent is reopened through `..` on the way back and its
/// identity is checked.
///
/// İşçi olarak yürürken (`crew` varken) boşta bekleyen işçilere alt klasör devreder; her devredilen
/// klasör ayrı bir parça olarak okunur.
///
/// Walking as a worker (with a `crew`), it hands subfolders to workers that wait; each one handed
/// over is read as a fragment of its own.
struct Walk {
    /// Bir işçinin yürüyüşünün paylaştığı şeyler / What the walk of a worker shares
    struct Crew {
        let run: ScanRun
        let fragment: Int
        /// İşin kök klasörünün tam yolu / The full path of the folder of the job
        let path: [UInt8]
    }

    let scanner: TreeScanner
    /// Çağıranın açıp denetlediği bir klasör okunurken `nil` (`FolderReading`)
    /// `nil` when reading a folder the caller has opened and checked (`FolderReading`)
    let lease: AccessLease?
    let buffer: UnsafeMutableRawBufferPointer
    var builder: ScanTreeBuilder
    let detailScope: DetailScope
    private(set) var details: [FileDetail] = []
    private let crew: Crew?
    var packages = PackageTypes()
    /// Birinci geçişte firmlink üzerinden girilen klasörler
    /// Folders entered through a firmlink in the first pass
    private var firmlinkTargets: Set<FileID> = []
    var firmlinkVolumeIDs: Set<UUID> = []
    /// İkinci geçişte ve Data altında boşalacak alan okunurken girilmeyen klasörler
    /// Folders not entered in the second pass, or when reading freed space below Data
    var countedElsewhere: Set<FileID> = []
    /// Sabit bağlı klasörlere yapılan ziyaretler / The visits to folders with hard links
    private var linkVisits: [LinkVisit] = []
    private var linkedContents: [(folder: FileID, node: UInt32)] = []
    /// Kök birimde klon ve anlık görüntü olamaz / The root volume holds no clones or snapshots
    var ownsItsBlocks = false
    /// Klasörler `getattrlistbulk` yerine `readdir` ile listelenir
    /// Folders are listed with `readdir` instead of `getattrlistbulk`
    var usesFallback = false
    /// Geçişin kökü okunuyor: yedek okuyucuya ancak burada geçilir. Kendi başına yürüyüş
    /// kökten başlar; devredilen iş bunu kapatır.
    /// The root of a pass is being read: only here may the fallback reader be chosen. A walk on
    /// its own starts at such a root; a handed over job turns this off.
    var isPassRoot = true
    /// Henüz bildirilmemiş ilerleme / Progress not reported yet
    private var foundItems = 0
    private var foundBytes: UInt64 = 0
    private var foundClones: [CloneStream] = []

    private struct Frame {
        let node: UInt32
        /// Kapatıldıysa -1 / -1 once closed
        var descriptor: Int32
        /// Henüz bakılmamış alt klasörler; sondan alınır
        /// Subfolders not looked at yet; taken from the end
        var pending: [UInt32] = []
    }

    private var frames: [Frame] = []
    /// Kökten sonraki en sığ açık çerçeve / The shallowest open frame after the root
    private var firstOpen = 1

    init(
        scanner: TreeScanner, lease: AccessLease?, buffer: UnsafeMutableRawBufferPointer,
        builder: ScanTreeBuilder, details: DetailScope, crew: Crew? = nil
    ) {
        self.scanner = scanner
        self.lease = lease
        self.buffer = buffer
        self.builder = builder
        detailScope = details
        self.crew = crew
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
            try checkStop()
            shareWork()
            guard let child = nextFolder(in: top) else {
                try leave()
                continue
            }
            if let (folder, descriptor) = try visit(child, in: frames[top].descriptor) {
                try enter(folder, descriptor: descriptor)
            }
        }
    }

    /// Kök düğümü üst klasöründen açıp okur / Opens the root node from its parent and reads it
    mutating func runFolder(in parent: Int32) throws(ScanError) {
        try checkStop()
        guard let (folder, descriptor) = try visit(0, in: parent) else {
            return
        }
        defer { close(descriptor) }
        try run(from: descriptor, at: folder)
    }

    /// Yürüyüşün okuduğu parça / The fragment the walk has read
    consuming func fragment(id: Int) -> Fragment {
        var fragment = Fragment(id: id, builder: builder)
        fragment.linkVisits = linkVisits
        fragment.linkedContents = linkedContents
        fragment.firmlinkTargets = firmlinkTargets
        fragment.firmlinkVolumeIDs = firmlinkVolumeIDs
        fragment.details = details
        return fragment
    }

    private func checkStop() throws(ScanError) {
        if crew?.run.queue.isStopped == true {
            throw .cancelled
        }
        if lease?.isReleased == true {
            throw .accessReleased
        }
    }

    private func isFolderToRead(_ node: UInt32) -> Bool {
        let flags = builder.flags(of: node)
        return flags.contains(.directory)
            && flags.isDisjoint(
                with: [.mountPoint, .notLocal, .symbolicLink, .countedElsewhere, .unreadable])
            // Boşalacak alan okunurken sabit bağlı klasöre girilmez: öteki yol içeriği tutar
            // Not entered when reading freed space: the other path keeps the contents
            && !(flags.contains(.hardLink) && (detailScope == .all || crew == nil))
    }

    private mutating func nextFolder(in index: Int) -> UInt32? {
        while let child = frames[index].pending.popLast() {
            if isFolderToRead(child) {
                return child
            }
        }
        return nil
    }

    /// Bekleyen işçi varsa en sığ açık çerçeveden alt klasör devreder; en derindeki çerçevede
    /// bir klasör kendine kalır.
    /// Hands subfolders of the shallowest open frames to workers that wait; one folder of the
    /// deepest frame stays here.
    private mutating func shareWork() {
        guard let crew, crew.run.queue.isHungry else {
            return
        }
        var level = 0
        while level < frames.count {
            let kept = level == frames.count - 1 ? 1 : 0
            while frames[level].pending.count > kept {
                guard crew.run.queue.isHungry else {
                    return
                }
                let child = frames[level].pending[frames[level].pending.count - 1]
                guard isFolderToRead(child) else {
                    frames[level].pending.removeLast()
                    continue
                }
                // Tanıtıcı kalmadıysa iş burada kalır / Without a descriptor the work stays
                guard let handle = DirectoryHandle(duplicating: frames[level].descriptor) else {
                    return
                }
                frames[level].pending.removeLast()
                let name = Array(builder.nameBytes(of: child))
                crew.run.queue.push(
                    .folder(
                        FolderTask(
                            target: NodeRef(fragment: crew.fragment, index: child),
                            node: builder.newNode(at: child), name: name, handle: handle,
                            isOpen: false, isPassRoot: false,
                            path: path(of: level, in: crew, adding: name),
                            usesFallback: usesFallback, skipped: countedElsewhere)))
            }
            // Kapalı çerçeveler atlanır / Closed frames are passed over
            level = max(level + 1, firstOpen)
        }
    }

    private func path(of level: Int, in crew: Crew, adding name: [UInt8]? = nil) -> [UInt8] {
        var path = crew.path
        func add(_ component: some Sequence<UInt8>) {
            if path.last != UInt8(ascii: "/") {
                path.append(UInt8(ascii: "/"))
            }
            path.append(contentsOf: component)
        }
        for frame in frames.prefix(level + 1).dropFirst() {
            add(builder.nameBytes(of: frame.node))
        }
        if let name {
            add(name)
        }
        return path
    }

    /// Listede görülen alt klasörü açar; okunacak düğümü ve tanıtıcıyı verir.
    ///
    /// Sabit bağlı klasörün içeriği taramada bir kez listelenir: her yol açılmayı dener, ilk
    /// açabilen içeriği ayrı bir düğüme okur. İçeriğin hangi yolda duracağına birleştirme karar
    /// verir; böylece sonuç okuma sırasına bağlı değildir. Kimlik açtıktan sonra istenir,
    /// yani açılamayan yol klasörü tutmaz.
    ///
    /// Opens a subfolder seen in a listing; gives the node to read into and the descriptor.
    ///
    /// The contents of a linked folder are listed once per scan: every path tries to open it, the
    /// first that can reads the contents into a node apart. Merging decides which path they go
    /// under, so the result does not depend on the order of reading. The identity is claimed
    /// after opening, so a path that cannot be opened does not hold the folder.
    private mutating func visit(
        _ node: UInt32, in parent: Int32
    ) throws(ScanError) -> (node: UInt32, descriptor: Int32)? {
        let isLinked = builder.flags(of: node).contains(.hardLink)
        let descriptor = try openFolder(node, in: parent, firstVisit: true)
        guard isLinked, let crew else {
            return descriptor.map { (node, $0) }
        }
        let folder = FileID(device: builder.device(of: node), inode: builder.inode(of: node))
        linkVisits.append(LinkVisit(node: node, folder: folder, opened: descriptor != nil))
        guard let descriptor else {
            return nil
        }
        guard crew.run.queue.claim(folder) else {
            close(descriptor)
            return nil
        }
        var listed = builder.newNode(at: node)
        listed.sizes = NodeSizes(allocated: 0, logical: 0)
        let content: UInt32
        do {
            content = try builder.addDetached(listed, name: Array(builder.nameBytes(of: node)))
        } catch {
            close(descriptor)
            throw error
        }
        linkedContents.append((folder, content))
        return (content, descriptor)
    }

    private mutating func enter(_ node: UInt32, descriptor: Int32) throws(ScanError) {
        // Listeleme hata verirse tanıtıcı kapansın diye önce çerçeve eklenir
        // The frame goes in first, so the descriptor is closed if listing throws
        frames.append(Frame(node: node, descriptor: descriptor))
        // Tek başına yürüyen pay değil bütün sınırı kullanır
        // A walk on its own uses the whole limit, not a share of it
        let limit = crew == nil ? scanner.openDirectoryLimit : scanner.openDirectoryShare
        if frames.count - firstOpen > limit {
            close(frames[firstOpen].descriptor)
            frames[firstOpen].descriptor = -1
            firstOpen += 1
        }
        try list(node, descriptor: descriptor)
        isPassRoot = false
        report()
        frames[frames.count - 1].pending = builder.children(of: node)
            .filter { builder.flags(of: $0).contains(.directory) }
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
            try Self.checkResources(code)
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
            if let id = Volumes.id(ofOpenFolder: descriptor) {
                firmlinkVolumeIDs.insert(id)
            }
            builder.setIdentity(
                inode: status.st_ino, modificationTime: TreeScanner.modificationTime(status),
                of: node)
        }
        return descriptor
    }

    static func checkResources(_ code: Int32) throws(ScanError) {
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
            try checkStop()
            let count = scanner.bulkList(descriptor, &request, buffer)
            // Çağrı uzun sürmüş olabilir; iptalden sonra dilim işlenmez
            // The call may have taken long; after a cancel the batch is not processed
            let code = errno
            try checkStop()
            if count == 0 {
                return
            }
            if count < 0 {
                if code == EINTR {
                    continue
                }
                // Dosya sistemi çağrıyı desteklemiyor; bütün birim `readdir` ile okunur
                // The file system lacks the call; the whole volume is read with `readdir`
                if isPassRoot, isFirstCall, code == ENOTSUP || code == EINVAL {
                    usesFallback = true
                    return try listWithoutBulk(node, descriptor: descriptor)
                }
                try Self.checkResources(code)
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
            report()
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
            try Self.checkResources(error.code)
            builder.add(flags: TreeScanner.flags(forError: error.code), to: node)
            return
        }
        defer { stream.close() }
        while true {
            try checkStop()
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
            if foundItems >= 1_024 {
                report()
            }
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
            if lease == nil {
                // Hedefi asıl tarama başka yoldan okur; girilirse iki kez sayılırdı. Paket olup
                // olmadığını da sonucu alan taraf söyler.
                // The scan itself reads the target by another path; entering it here would count
                // it twice. Whether it is a package is for the receiving side to say, too.
                if node.flags.contains(.firmlink) {
                    node.flags.insert(.readFailed)
                }
            } else if packages.isPackage(name: name) {
                node.flags.insert(.package)
            }
            if countedElsewhere.contains(FileID(device: node.device, inode: node.inode)) {
                node.flags.insert(.countedElsewhere)
            }
        } else if detailScope == .all {
            details.append(FileDetail(complete, node: node, ownsItsBlocks: ownsItsBlocks))
        }
        try crew?.run.countTowardsLimit(nameLength: name.count)
        try builder.append(node, name: name, to: parent)
        if crew?.run.meter != nil {
            foundItems += 1
            // Sabit bağlı dosya her bağında payıyla sayılır; aynı klon yalnızca bir kez
            // A file with hard links counts by its share at each link; a clone only once
            if node.cloneID != 0 {
                foundClones.append(
                    CloneStream(cloneID: node.cloneID, bytes: node.sizes.allocated))
            } else if !node.flags.contains(.directory) {
                foundBytes = saturatingSum(
                    foundBytes, node.sizes.allocated / UInt64(max(node.linkCount, 1)))
            }
        }
    }

    private mutating func report() {
        guard let crew, let meter = crew.run.meter, foundItems > 0 else {
            return
        }
        meter.add(items: foundItems, bytes: foundBytes, clones: foundClones) {
            String(decoding: path(of: frames.count - 1, in: crew), as: UTF8.self)
        }
        foundItems = 0
        foundBytes = 0
        foundClones.removeAll(keepingCapacity: true)
    }
}
