import BrowseCore
import Foundation
import ScanCore
import VolumeInfo

/// Resimler ve ölçüm için uydurma ağaç; adların hepsi uydurmadır
/// A made-up tree for the pictures and timings; every name is invented
struct SampleTree: TreeReading {
    struct Item {
        var name: String
        var size: UInt64
        var flags: NodeFlags
        var children: [Item]

        static func file(_ name: String, _ size: UInt64, _ flags: NodeFlags = []) -> Item {
            Item(name: name, size: size, flags: flags, children: [])
        }

        static func folder(_ name: String, _ flags: NodeFlags = [], _ children: [Item] = []) -> Item
        {
            Item(name: name, size: 0, flags: flags.union(.directory), children: children)
        }
    }

    private var names: [String] = []
    private var bytes: [UInt64] = []
    private var bits: [NodeFlags] = []
    private var parents: [Int] = []
    /// Çocuklar art arda durur, `ScanTree`'deki gibi / Children sit together, as in `ScanTree`
    private var ranges: [Range<Int>] = []
    private var indices: [NodeID: Int] = [:]
    private var ids: [NodeID] = []

    private var removed: Set<NodeID> = []

    let rootPath: String
    var root: NodeID { ids[0] }

    init(_ children: [Item], flags: NodeFlags = [], rootPath: String = "/Made Up") {
        self.rootPath = rootPath
        append(.folder("Made Up", flags, children), parent: 0)
        var pending = [(0, Item.folder("Made Up", flags, children))]
        var next = 0
        while next < pending.count {
            let (index, item) = pending[next]
            next += 1
            let start = names.count
            for child in item.children {
                if !child.children.isEmpty {
                    pending.append((names.count, child))
                }
                append(child, parent: index)
            }
            ranges[index] = start..<names.count
        }
        for index in (1..<names.count).reversed() {
            bytes[parents[index]] += bytes[index]
        }
    }

    private mutating func append(_ item: Item, parent: Int) {
        let id = NodeID(index: UInt32(names.count))
        indices[id] = names.count
        ids.append(id)
        names.append(item.name)
        bytes.append(item.size)
        bits.append(item.flags)
        parents.append(parent)
        ranges.append(0..<0)
    }

    private func index(_ node: NodeID) -> Int { indices[node]! }

    func node(_ path: String...) -> NodeID {
        var current = 0
        for name in path {
            current = ranges[current].first { names[$0] == name }!
        }
        return ids[current]
    }

    func parent(of node: NodeID) -> NodeID? {
        index(node) == 0 ? nil : ids[parents[index(node)]]
    }

    func children(of node: NodeID) -> [NodeID] {
        ids[ranges[index(node)]].filter { !removed.contains($0) }
    }

    func name(of node: NodeID) -> String { names[index(node)] }

    func sizes(of node: NodeID) -> NodeSizes {
        let allocated = bytes[index(node)]
        // Seyrek dosyanın uzunluğu yerinden büyüktür / A sparse file is longer than its space
        return NodeSizes(
            allocated: allocated,
            logical: bits[index(node)].contains(.sparse) ? 500 * gigabyte : allocated)
    }

    func flags(of node: NodeID) -> NodeFlags { bits[index(node)] }

    func volumeID(of node: NodeID) -> UUID? { nil }

    func identity(of node: NodeID) -> NodeIdentity {
        NodeIdentity(
            device: 1, inode: UInt64(index(node)),
            modificationTime: FileTime(seconds: 0, nanoseconds: 0),
            kind: bits[index(node)].contains(.directory) ? .folder : .file,
            // Başka yerde sayılanın uzunluğu panelde kimlikten gelir
            // The length of what is counted elsewhere comes from the identity in the panel
            dataLength: bits[index(node)].contains(.countedAsCopy)
                ? 23 * gigabyte : bits[index(node)].contains(.hardLink) ? 6 * gigabyte : 0)
    }
}

private let gigabyte: UInt64 = 1_000_000_000

private func clips(_ count: Int, _ size: UInt64) -> [SampleTree.Item] {
    (0..<count).map { .file("clip \(String(format: "%06d", $0)).bin", size) }
}

enum Sample {
    static let tree = SampleTree(
        [
            .folder(
                "Film Archive", [],
                [
                    .folder(
                        "Projects", [],
                        [.file("Harbour.mov", 38 * gigabyte), .file("Orchard.mov", 23 * gigabyte)]),
                    .file("Screen recordings.zip", 35 * gigabyte, .mayShareBlocks),
                    .file(
                        "Orchard copy.mov", 0,
                        [.mayShareBlocks, .countedElsewhere, .countedAsCopy]),
                ]),
            .folder(
                "Workshop", [.sizeIsLowerBound],
                [
                    .folder(
                        "Build caches", [.sizeIsLowerBound],
                        [
                            .file("index.db", 11 * gigabyte),
                            .folder("private cache", [.privacyDenied, .sizeIsLowerBound]),
                        ] + clips(148_320, 74_000)),
                    .folder("Locked notes", [.privacyDenied, .sizeIsLowerBound]),
                    .folder(
                        "Mail export", [.sizeIsLowerBound],
                        [
                            .file("2025.mbox", 8 * gigabyte),
                            .folder("Attachments", [.permissionDenied, .sizeIsLowerBound]),
                        ]),
                    .folder("Sketchpad.app", [.package], [.file("binary", 3 * gigabyte)]),
                    .folder("Backup drive", [.mountPoint]),
                    .folder("Cloud papers", [.notLocal, .sizeIsLowerBound]),
                    .file("disk image (linked).dmg", 6 * gigabyte, .hardLink),
                    .file("second name.dmg", 0, [.hardLink, .countedElsewhere]),
                    .file("shortcut", 4_096, .symbolicLink),
                    .file("virtual machine.img", 2 * gigabyte, .sparse),
                ]),
            .folder(
                "Data", [.mountPoint, .otherSystemData], [.file("swap", 12 * gigabyte)]),
            .file(
                "A very long file name that goes on and on to show how it is shortened in the middle of the row.bin",
                21 * gigabyte),
            // Altında okunamayan klasör olduğundan kök de alt sınırdır, gerçek taramadaki gibi
            // The root is a lower bound too, having unreadable folders below, as after a real scan
        ], flags: [.sizeIsLowerBound])

    private static let capacity = VolumeCapacity(
        total: 994_700_000_000, free: 9_200_000_000)

    /// Yüzde 99 dolu bir diskin rakamları; bulunan, uydurma ağacın toplamıdır
    /// The figures of a disk that is 99 % full; what was found is the total of the made-up tree
    static func diskUse(_ unseen: DiskUse.Unseen? = nil) -> DiskUse {
        let found = tree.sizes(of: tree.root).allocated
        let other = 11_200_000_000 as UInt64
        return DiskUse(
            capacity: capacity, used: capacity.used, found: found,
            unseen: unseen ?? .notSeen(bytes: capacity.used - found - other, isAtLeast: true),
            other: other, purgeable: 3 * gigabyte)
    }

    static let disks: [Disk] = [
        Disk(
            mountPoint: "/", name: "Made-up HD", total: capacity.total, free: capacity.free,
            purgeable: 3 * gigabyte, viewOnly: nil, isStartupDisk: true),
        Disk(
            mountPoint: "/Volumes/Spare", name: "Spare disk", total: 2_000 * gigabyte,
            free: 700 * gigabyte, purgeable: 0, viewOnly: .format("exFAT"), isStartupDisk: false),
        Disk(
            mountPoint: "/Volumes/Installer", name: "Sketchpad installer", total: 2 * gigabyte,
            free: 0, purgeable: nil, viewOnly: .readOnly, isStartupDisk: false),
    ]
}

/// Taşımadan sonraki liste için: düğümler çıkar, üst klasörler küçülür
/// For the list after a move: the nodes leave and the folders above shrink
extension SampleTree: RemovableTree {
    func contains(_ node: NodeID) -> Bool {
        var current = node
        while !removed.contains(current) {
            guard let parent = parent(of: current) else {
                return true
            }
            current = parent
        }
        return false
    }

    func removing(_ nodes: [NodeID]) -> any RemovableTree {
        var tree = self
        for node in nodes where tree.contains(node) {
            tree.shrink(node)
        }
        return tree
    }

    private mutating func shrink(_ node: NodeID) {
        removed.insert(node)
        let size = bytes[index(node)]
        var current = node
        while let parent = parent(of: current) {
            bytes[index(parent)] -= size
            current = parent
        }
    }
}
