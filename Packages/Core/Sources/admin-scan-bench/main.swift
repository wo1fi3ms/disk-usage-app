// Yerel ölçüm aracı; uygulamanın parçası değildir ve dağıtılmaz. Bellekte uydurma bir ağaç kurar;
// diske yalnızca geçici klasörde üç boş klasör yazar. Bellek rakamları ancak `MallocLargeCache=0`
// ortam değişkeniyle doğrudur: yoksa bırakılan büyük diziler süreçte kalır.
// A local measurement tool; not part of the app and not shipped. It makes up a tree in memory; all
// it writes to disk is three empty folders in the temporary folder. The memory figures are right
// only with the environment variable `MallocLargeCache=0`: otherwise large arrays that were let
// go stay with the process.
import AdminScan
import AdminScanHelper
import Darwin
import Foundation
import LeasedAccess
import ScanCore
import Synchronization

// MARK: Ölçüm / Measuring

private func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
        MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}

private final class Sampler: Sendable {
    private let isDone = Atomic<Bool>(false)
    private let peak: Atomic<UInt64>
    private let left = DispatchSemaphore(value: 0)

    init(start: UInt64) {
        peak = Atomic(start)
        Thread.detachNewThread { [self] in
            while !isDone.load(ordering: .relaxed) {
                peak.max(footprint(), ordering: .relaxed)
                usleep(1_000)
            }
            left.signal()
        }
    }

    func end() -> UInt64 {
        isDone.store(true, ordering: .relaxed)
        left.wait()
        return peak.load(ordering: .relaxed)
    }
}

/// Süre ve çalışırken başlangıcın üstüne çıkan en yüksek bellek, milisaniyede bir örnekle
/// The time, and the peak of memory above the start, sampled every millisecond
private func measure<Result>(_ name: String, _ work: () throws -> Result) rethrows -> Result {
    // Bırakılmış bellek geri verilir; yoksa yeniden kullanılan bellek ölçülmezdi
    // Freed memory is given back; otherwise memory that is used again would not show
    malloc_zone_pressure_relief(nil, 0)
    let start = footprint()
    let sampler = Sampler(start: start)
    let clock = ContinuousClock()
    let begin = clock.now
    let result = try work()
    let time = (clock.now - begin) / .milliseconds(1)
    let peak = max(sampler.end(), footprint())
    malloc_zone_pressure_relief(nil, 0)
    let kept = Double(footprint()) - Double(start)
    print(
        name.padding(toLength: 46, withPad: " ", startingAt: 0),
        String(
            format: "%7.0f ms  %+6.0f MB peak  %+6.0f MB kept", time, Double(peak - start) / 1e6,
            kept / 1e6))
    return result
}

// MARK: Uydurma klasör / The made-up folder

/// 110.100 klasör ve 900.000 dosya, düzey düzey; dosyaların yirmide biri sabit bağ, onda biri kopya
/// 110,100 folders and 900,000 files, level by level; one file in twenty is a hard link and one
/// in ten a copy
private enum MadeUp {
    static let folders = 110_100
    static let count = folders + 900_000

    static func parent(of item: Int) -> Int {
        switch item {
        case ...100: 0
        case ...10_100: 1 + (item - 101) / 100
        case ...folders: 101 + (item - 10_101) / 10
        default: 10_101 + (item - folders - 1) / 9
        }
    }

    static func name(of item: Int) -> [UInt8] {
        Array((item <= folders ? "Folder \(item)" : "document-\(item).data").utf8)
    }

    static func node(_ item: Int, device: Int32, firstInode: UInt64) -> NewNode {
        let inode = firstInode + UInt64(item)
        let time = FileTime(seconds: 1_700_000_000 + item, nanoseconds: 0)
        guard item > folders else {
            return NewNode(
                sizes: NodeSizes(allocated: 0, logical: 0), flags: .directory, device: device,
                inode: inode, modificationTime: time, cloneID: 0)
        }
        let isLink = item % 20 < 2
        let isCopy = item % 10 == 5
        return NewNode(
            sizes: NodeSizes(allocated: 8_192, logical: 5_000),
            flags: isLink ? .hardLink : isCopy ? .mayShareBlocks : [], device: device,
            inode: isLink ? inode - UInt64(item % 20) : inode, modificationTime: time,
            cloneID: isCopy ? 1 + UInt64(item / 100) : 0)
    }
}

// MARK: Koşu / The run

private func message(_ error: any Error) -> Never {
    FileHandle.standardError.write(Data("failed: \(error)\n".utf8))
    exit(1)
}

do {
    guard HelperService.prepareProcess() else {
        message(ScanError.downloadPolicyNotInEffect)
    }
    let root = NSTemporaryDirectory() + "admin-scan-bench-\(getpid())"
    let closed = ["read-by-helper", "read-by-the-user"].map { root + "/" + $0 }
    for folder in [root] + closed {
        mkdir(folder, 0o700)
    }
    for folder in closed {
        chmod(folder, 0)
    }
    defer {
        for folder in closed + [root] {
            rmdir(folder)
        }
    }
    let empty = try TreeScanner().scan(
        .forTesting(directory: URL(filePath: root, directoryHint: .isDirectory)))
    let folders = empty.closedFolders()
    print("\(MadeUp.count) entries in the folder that was read")

    // Uygulamanın kendi ağacı da bir milyon öğeli / The app's own tree has a million entries too
    var own = FolderReadings()
    try own.addRead(folders[1], flags: [], allocatedSize: 0)
    for item in 1...MadeUp.count {
        try MadeUp.name(of: item).withUnsafeBytes {
            try own.add(
                MadeUp.node(item, device: folders[1].device, firstInode: 1 << 40), name: $0,
                parent: UInt32(MadeUp.parent(of: item)))
        }
    }
    let large = try empty.adding(own)
    own = FolderReadings()

    for run in 1...3 {
        print("run \(run), \(footprint() / 1_000_000) MB in use")
        var bytes = 0
        try measure("helper: write all chunks of a tree") {
            var answer = AnswerChunks(scan: 1)
            _ = try answer.add(folder: 0, tree: large) { bytes += $0.count }
        }
        for (name, tree) in [("small", empty), ("large", large)] {
            guard let request = AdminScanRequest(for: tree, scan: 1) else {
                message(ScanError.itemChanged)
            }
            var chunks = try madeUpAnswer(folders: request.folderCount)
            let size = chunks.reduce(0) { $0 + $1.count }
            var answer = AdminScanAnswer(to: request)
            try measure("app: check \(size / 1_000_000) MB in \(chunks.count) chunks") {
                for chunk in chunks {
                    try answer.add(chunk)
                }
            }
            chunks = []
            let merged = try measure("app: merge into a \(name) tree") { try answer.merged() }
            print("  \(merged.nodeCount) nodes")
        }
    }

    func madeUpAnswer(folders count: Int) throws -> [Data] {
        var chunks: [Data] = []
        var writer = MessageWriter()
        func begin() {
            writer.add(AdminScanFormat.version)
            writer.add(UInt64(1))
            writer.add(UInt32(chunks.count))
        }
        func addFolder(_ index: Int, items: Int) {
            writer.add(RecordKind.folder.rawValue)
            writer.add(UInt32(index))
            writer.add(FolderOutcome.read.rawValue)
            writer.add(UInt32(0))
            writer.add(UInt64(0))
            writer.add(UInt32(items))
        }
        begin()
        addFolder(0, items: MadeUp.count)
        for item in 1...MadeUp.count {
            if writer.bytes.count > AdminScanFormat.maximumChunkSize - 200 {
                chunks.append(Data(writer.bytes))
                writer.removeAll()
                begin()
            }
            writer.addItem(
                MadeUp.node(item, device: folders[0].device, firstInode: 1 << 50),
                name: MadeUp.name(of: item), parent: UInt32(MadeUp.parent(of: item)))
        }
        for folder in 1..<max(count, 1) {
            addFolder(folder, items: 0)
        }
        writer.add(RecordKind.end.rawValue)
        writer.add(AnswerEnding.complete.rawValue)
        writer.add(Int32(0))
        chunks.append(Data(writer.bytes))
        return chunks
    }
} catch {
    message(error)
}
