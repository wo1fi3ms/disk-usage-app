import Darwin
import Foundation
import LeasedAccess
import Synchronization
import VolumeInfo

/// Açık bir klasör tanıtıcısı; son sahibi bırakınca kapanır. Yalnızca `openat` için kullanılır.
/// An open folder descriptor, closed when its last owner lets go. Used for `openat` only.
final class DirectoryHandle: Sendable {
    let descriptor: Int32

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// Tanıtıcı kalmadıysa `nil` / `nil` when there is no descriptor left
    init?(duplicating descriptor: Int32) {
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else {
            return nil
        }
        self.descriptor = copy
    }

    deinit {
        close(descriptor)
    }
}

/// Okunacak bir klasör ve altı / A folder to read, with what is below it
struct FolderTask: Sendable {
    /// Sonucun ekleneceği düğüm / The node the result is added to
    let target: NodeRef
    /// O düğümün listelemede görülen hâli / That node as the listing saw it
    let node: NewNode
    let name: [UInt8]
    /// Üst klasör; `isOpen` ise klasörün kendisi / The parent; the folder itself when `isOpen`
    let handle: DirectoryHandle
    let isOpen: Bool
    /// Geçişin kökü: yedek okuyucuya burada karar verilir
    /// The root of a pass: the fallback reader is decided here
    let isPassRoot: Bool
    /// İlerleme için klasörün tam yolu / The full path of the folder, for progress
    let path: [UInt8]
    let usesFallback: Bool
    /// Başka yerde sayıldığı için girilmeyen klasörler
    /// Folders not entered because they are counted elsewhere
    let skipped: Set<FileID>
}

enum ScanJob: Sendable {
    /// Konumu aç / Open the location
    case start
    case folder(FolderTask)
}

/// Tek bir tarama: işçiler, kuyruk ve sonuç. Her dosya sistemi çağrısı işçilerdedir, böylece
/// başlatan ve iptal eden hiçbir şeyi beklemez.
///
/// One scan: its workers, queue and result. Every call into the file system is made by the
/// workers, so whoever starts or cancels it waits for nothing.
final class ScanRun: Sendable {
    let scanner: TreeScanner
    let source: Source
    let details: DetailScope
    let queue: FolderQueue<ScanJob, Fragment>
    let meter: ProgressMeter?
    let completion = ScanCompletion()
    private let fragments = Atomic<Int>(1)
    private let bytesRead = Atomic<Int>(0)

    enum Source {
        case location(AccessLease)
        /// Çağıranın açıp denetlediği klasör / A folder the caller has opened and checked
        case folder(DirectoryHandle)
    }

    private var lease: AccessLease? {
        if case .location(let lease) = source { lease } else { nil }
    }

    init(
        scanner: TreeScanner, source: Source, details: DetailScope, meter: ProgressMeter?
    ) {
        self.scanner = scanner
        self.source = source
        self.details = details
        self.meter = meter
        queue = FolderQueue(workers: scanner.workerCount, stuck: scanner.stuckWorkers)
    }

    /// Kirayı her işçi için ayrı tutar; son işçi çıkana dek erişim bitmez
    /// Holds the lease once per worker; the access does not end until the last one has left
    func start() throws(ScanError) {
        var holds: [AccessHold?] = []
        for _ in 0..<scanner.workerCount {
            do {
                holds.append(try lease?.hold())
            } catch {
                throw .accessReleased
            }
        }
        queue.push(.start)
        for (index, hold) in holds.enumerated() {
            let thread = Thread { [self] in
                withExtendedLifetime(hold) { work() }
            }
            thread.name = "scan-worker-\(index)"
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    /// Okunan her öğede çağrılır; sınır bütün işçilerindir
    /// Called for every item read; the limit is that of all workers together
    func countTowardsLimit(nameLength: Int) throws(ScanError) {
        guard let limit = scanner.readLimit else {
            return
        }
        let size = TreeScanner.readSize(nameLength: nameLength)
        if bytesRead.wrappingAdd(size, ordering: .relaxed).newValue > limit {
            throw .treeTooLarge
        }
    }

    /// Önce takılı işçiler sayılır, sonra bekleyen uyandırılır. Sonuç verilmişse bütün işçiler
    /// çıkmıştır, yani sayılan olmaz.
    /// The stuck workers are counted before the waiter is woken. If the result has been given,
    /// every worker has left, so none is counted.
    func cancel() {
        queue.cancel()
        if completion.finish(.failure(.cancelled)) {
            meter?.finish()
        }
    }

    private func work() {
        defer { leave() }
        scanner.workerDidStart()
        guard !queue.isStopped else {
            return
        }
        // Kural iş parçacığı başına da değişebilir / The policy can also differ per thread
        guard scanner.downloadsAreDisabled() else {
            queue.fail(.downloadPolicyNotInEffect)
            return
        }
        let buffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: scanner.bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        var packages = PackageTypes()

        while true {
            var output: Fragment?
            do throws(ScanError) {
                switch queue.take() {
                case .stopped:
                    return
                case .job(.start):
                    output = try begin()
                case .job(.folder(let task)):
                    output = try read(task, buffer: buffer, packages: &packages)
                case .drained(let round, let outputs):
                    output = try end(round: round, of: outputs)
                }
            } catch {
                // `.cancelled` yalnızca durma işaretidir / Only the signal to stop
                if error != .cancelled {
                    queue.fail(error)
                }
            }
            queue.done(output)
        }
    }

    /// Son çıkan işçi ağacı kurar. Sonuç, parçalar ve tuttukları tanıtıcılar bırakıldıktan sonra
    /// verilir.
    /// The last worker to leave builds the tree. The result is delivered after the fragments, and
    /// the descriptors they hold, have been let go.
    private func leave() {
        guard let value = result() else {
            return
        }
        completion.finish(value)
        meter?.finish()
    }

    private func result() -> ScanCompletion.Value? {
        guard let outcome = queue.leave(), !completion.isFinished else {
            return nil
        }
        switch outcome {
        case .failed(let error):
            return .failure(error)
        case .finished(let outputs):
            meter?.merging()
            do throws(ScanError) {
                return .success(
                    try Fragment.merged(
                        outputs, nameStoreLimit: scanner.nameStoreLimit,
                        isCancelled: { completion.isFinished }))
            } catch {
                return .failure(error)
            }
        }
    }

    /// Konumu çözer, açar ve kök klasörü kuyruğa koyar
    /// Resolves and opens the location and queues the root folder
    private func begin() throws(ScanError) -> Fragment {
        let lease: AccessLease
        switch source {
        case .folder(let handle): return try begin(at: handle, path: "", name: "")
        case .location(let location): lease = location
        }
        let path = try TreeScanner.path(of: lease)
        // Bayt üzerinde bölünür: birleştirici işaretle başlayan ad `/` ile tek harf sayılır
        // Split on bytes: a name starting with a combining mark merges with `/` as a character
        let name =
            path.utf8.split(separator: UInt8(ascii: "/")).last.map {
                String(decoding: $0, as: UTF8.self)
            } ?? path

        var status = stat()
        let descriptor = TreeScanner.retryingInterrupted {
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
            var root = TreeScanner.rootNode(status)
            root.flags.formUnion(TreeScanner.flags(forError: code))
            return Fragment(root: try scanner.builder(path: path, name: name, root: root))
        }
        return try begin(at: DirectoryHandle(descriptor), path: path, name: name)
    }

    /// Açık kök klasörü kuyruğa koyar / Queues the open root folder
    private func begin(
        at handle: DirectoryHandle, path: String, name: String
    ) throws(ScanError) -> Fragment {
        var status = stat()
        guard fstat(handle.descriptor, &status) == 0 else {
            throw .systemFailure(code: errno)
        }

        var root = TreeScanner.rootNode(status)
        // Yerelde olmayan klasör listelenmez / A folder that is not local is not listed
        if status.st_flags & UInt32(SF_DATALESS) != 0 {
            root.flags.insert(.notLocal)
            return Fragment(root: try scanner.builder(path: path, name: name, root: root))
        }
        root.sizes.allocated = TreeScanner.allocatedSize(status)
        if let meter, let lease {
            meter.setVolumeUsed(VolumeMeasurement(lease, scanner: scanner)?.usedBefore)
        }

        var fragment = Fragment(root: try scanner.builder(path: path, name: name, root: root))
        fragment.volumeID = Volumes.id(ofOpenFolder: handle.descriptor)
        fragment.needsDataPass = path == scanner.startupDisk.root
        // Kendi blokları köke zaten yazıldı / The root already has its own blocks
        var listed = TreeScanner.rootNode(status)
        listed.flags = fragment.builder.flags(of: 0)
        queue.push(
            .folder(
                FolderTask(
                    target: NodeRef(fragment: 0, index: 0), node: listed,
                    name: Array(name.utf8), handle: handle, isOpen: true, isPassRoot: true,
                    path: Array(path.utf8), usesFallback: false, skipped: [])))
        // İkinci geçiş kökün tanıtıcısından açar / The second pass opens from the root
        fragment.rootHandle = handle
        return fragment
    }

    private func read(
        _ task: FolderTask, buffer: UnsafeMutableRawBufferPointer, packages: inout PackageTypes
    ) throws(ScanError) -> Fragment {
        let id = fragments.wrappingAdd(1, ordering: .relaxed).oldValue
        var walk = Walk(
            scanner: scanner, lease: lease, buffer: buffer,
            builder: try ScanTreeBuilder(
                rootPath: "", rootName: task.name, root: task.node,
                nameStoreLimit: scanner.nameStoreLimit),
            details: details, crew: Walk.Crew(run: self, fragment: id, path: task.path))
        walk.countedElsewhere = task.skipped
        walk.usesFallback = task.usesFallback
        walk.isPassRoot = task.isPassRoot
        walk.packages = packages
        if task.node.flags.contains(.otherSystemData),
            let id = Volumes.id(ofOpenFolder: task.handle.descriptor)
        {
            walk.firmlinkVolumeIDs.insert(id)
        }
        defer { packages = walk.packages }
        // Yürüyüş yalnızca tanıtıcının numarasını alır / The walk is given only the number
        defer { withExtendedLifetime(task.handle) {} }
        if task.isOpen {
            try walk.run(from: task.handle.descriptor)
        } else {
            try walk.runFolder(in: task.handle.descriptor)
        }
        var fragment = walk.fragment(id: id)
        fragment.target = task.target
        return fragment
    }

    /// Bütün klasörler okundu. Başlangıç diskinin ilk turundan sonra Data birimine geçilir,
    /// ötekilerde tarama biter.
    /// Every folder has been read. After the first round of the start-up disk the Data volume is
    /// next; otherwise the scan ends.
    private func end(round: Int, of outputs: [Fragment]) throws(ScanError) -> Fragment? {
        guard let start = outputs.first(where: { $0.id == 0 }), start.needsDataPass,
            let root = start.rootHandle
        else {
            queue.finish()
            return nil
        }
        if round == 1 {
            scanner.didFinishPass(1)
            var forest = Forest(outputs)
            let data = scanner.startupDisk.data
            if let node = forest.node(at: data.map { Array($0.utf8) }),
                forest.flags(of: node).contains(.mountPoint)
            {
                return try queueDataPass(
                    node, below: root, path: data, in: forest,
                    skipping: outputs.reduce(into: []) { $0.formUnion($1.firmlinkTargets) })
            }
        }
        scanner.didFinishPass(2)
        queue.finish()
        return nil
    }

    /// Data birimini, birinci geçişte bağlama noktası olarak görülen düğümün altına okutur.
    /// Firmlink ile girilmiş klasörlere girilmez. Açılamazsa düğümü işaretleyen parçayı verir.
    ///
    /// Has the Data volume read below the node where the first pass saw it as a mount point.
    /// Folders already entered through a firmlink are not entered. If it cannot be opened, the
    /// fragment that marks the node is returned.
    private func queueDataPass(
        _ target: NodeRef, below root: DirectoryHandle, path: [String], in forest: Forest,
        skipping: Set<FileID>
    ) throws(ScanError) -> Fragment? {
        let relative = path.joined(separator: "/")
        let descriptor = TreeScanner.retryingInterrupted {
            openat(
                root.descriptor, relative,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        }
        var listed = forest.newNode(at: target)
        let name = Array(path[path.count - 1].utf8)
        func mark(_ flags: NodeFlags) throws(ScanError) -> Fragment {
            listed.flags.formUnion(flags)
            listed.sizes = NodeSizes(allocated: 0, logical: 0)
            var fragment = Fragment(
                id: fragments.wrappingAdd(1, ordering: .relaxed).oldValue,
                builder: try ScanTreeBuilder(rootPath: "", rootName: name, root: listed))
            fragment.target = target
            return fragment
        }
        guard descriptor >= 0 else {
            let code = errno
            try Walk.checkResources(code)
            return try mark(TreeScanner.flags(forError: code))
        }
        let handle = DirectoryHandle(descriptor)
        var status = stat()
        guard fstat(descriptor, &status) == 0 else {
            return try mark(.readFailed)
        }
        // Düğüm artık örttüğü klasör değil, bağlı birimin köküdür. Ancak açılabilen birim
        // girilmiş sayılır.
        // The node now stands for the root of the mounted volume, not the folder it covers. Only
        // a volume that opened counts as entered.
        let node = NewNode(
            sizes: NodeSizes(allocated: TreeScanner.allocatedSize(status), logical: 0),
            flags: [.directory, .otherSystemData], device: status.st_dev, inode: status.st_ino,
            modificationTime: TreeScanner.modificationTime(status))
        var full = forest.rootPath
        if !full.hasSuffix("/") {
            full += "/"
        }
        queue.push(
            .folder(
                FolderTask(
                    target: target, node: node, name: name, handle: handle, isOpen: true,
                    isPassRoot: true, path: Array((full + relative).utf8), usesFallback: false,
                    skipped: skipping)))
        return nil
    }
}
