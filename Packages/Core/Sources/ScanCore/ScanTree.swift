import Foundation

/// Değişmez tarama sonucu. Düğümler tek dizide, bir klasörün çocukları art arda durur; adlar
/// tek bir UTF-8 bellektedir.
///
/// The immutable result of a scan. Nodes sit in one array with the children of a folder next to
/// each other; names share one UTF-8 store.
public struct ScanTree: TreeReading {
    /// Sabit 56 bayt / A fixed 56 bytes
    struct Node: Sendable {
        var allocatedSize: UInt64
        /// Klasör olmayanda `identity.dataLength` de budur; boyut kuralları üzerine yazmaz.
        /// Başka yerde sayılan dosyada da gerçek boyutlar burada kalır.
        /// For a non-folder this is also `identity.dataLength`; size rules do not overwrite it.
        /// A file counted elsewhere keeps its real sizes here too.
        var logicalSize: UInt64
        /// Kökte kendisi / The root points to itself
        var parent: UInt32
        var firstChild: UInt32
        var childCount: UInt32
        var nameOffset: UInt32
        var flags: UInt32
        var nameLength: UInt16
        var volumeIndex: UInt16
        var inode: UInt64
        var modificationTime: Int64
    }

    public let rootPath: String
    let nodes: [Node]
    let names: [UInt8]
    /// Birim tablosu: `volumeIndex` -> `st_dev` / Volume table: `volumeIndex` -> `st_dev`
    let devices: [Int32]
    /// Sabit bağ grupları, her biri yol sırasında / Hard link groups, each in path order
    let linkGroups: [[UInt32]]
    let linkGroupOfNode: [UInt32: Int]
    /// Taranan konumun içinde geçilmeyen bağlama noktaları; başlangıç diskinin Data düğümü
    /// sayıldığı için burada yoktur.
    /// Mount points inside the scanned location that were not crossed; the Data node of the
    /// start-up disk is counted, so it is not among them.
    public let mountPoints: [NodeID]
    /// Taranan konumun birimi / The volume of the scanned location
    let rootVolumeID: UUID?
    /// Firmlink'lerin götürdüğü birim: Data. Aygıt numarası System'inkiyle aynıdır, o yüzden
    /// `devices` ikisini ayıramaz.
    /// The volume firmlinks lead to: Data. Its device number is that of System, so `devices`
    /// cannot tell the two apart.
    let firmlinkVolumeID: UUID?

    public var root: NodeID { NodeID(index: 0) }

    public func parent(of node: NodeID) -> NodeID? {
        node.index == 0 ? nil : NodeID(index: self[node].parent)
    }

    public func children(of node: NodeID) -> [NodeID] {
        let entry = self[node]
        return (entry.firstChild..<entry.firstChild + entry.childCount).map(NodeID.init(index:))
    }

    public func name(of node: NodeID) -> String {
        String(decoding: bytes(of: node), as: UTF8.self)
    }

    private func bytes(of node: NodeID) -> ArraySlice<UInt8> {
        let entry = self[node]
        let start = Int(entry.nameOffset)
        return names[start..<start + Int(entry.nameLength)]
    }

    /// Dosya sistemine verilecek, NUL ile biten ad; `name(of:)` geçersiz UTF-8'i değiştirir
    /// The name to hand to the file system, NUL terminated; `name(of:)` rewrites invalid UTF-8
    func nameBytes(of node: NodeID) -> [CChar] {
        bytes(of: node).map { CChar(bitPattern: $0) } + [0]
    }

    public func sizes(of node: NodeID) -> NodeSizes {
        let entry = self[node]
        if NodeFlags(rawValue: entry.flags).contains(.countedElsewhere) {
            return NodeSizes(allocated: 0, logical: 0)
        }
        return NodeSizes(allocated: entry.allocatedSize, logical: entry.logicalSize)
    }

    /// `hardLink` bayraklı bir dosyanın taramada görülen bağları; başka düğümde `nil`. Sabit
    /// bağlı klasörün grubu tutulmaz: boyutu öteki yola aktarılamaz.
    /// The links the scan saw of a file flagged `hardLink`; `nil` for any other node. A folder
    /// with hard links has no group: its size cannot be passed on to the other path.
    public func hardLinkGroup(of node: NodeID) -> HardLinkGroup? {
        guard let index = linkGroupOfNode[node.index] else {
            return nil
        }
        let links = linkGroups[index]
        let counted = nodes[Int(links[0])]
        return HardLinkGroup(
            links: links.map(NodeID.init(index:)),
            sizes: NodeSizes(allocated: counted.allocatedSize, logical: counted.logicalSize))
    }

    /// Firmlink üzerinden sayıldığı için ağaçta 0 görünen klasörler
    /// Folders shown as 0 because they were counted through a firmlink
    var foldersCountedThroughFirmlinks: Set<FileID> {
        var result: Set<FileID> = []
        for index in nodes.indices {
            let flags = NodeFlags(rawValue: nodes[index].flags)
            if flags.isSuperset(of: [.directory, .countedElsewhere]), !flags.contains(.hardLink) {
                let identity = identity(of: NodeID(index: UInt32(index)))
                result.insert(FileID(device: identity.device, inode: identity.inode))
            }
        }
        return result
    }

    public func flags(of node: NodeID) -> NodeFlags {
        NodeFlags(rawValue: self[node].flags)
    }

    public func identity(of node: NodeID) -> NodeIdentity {
        let entry = self[node]
        let flags = NodeFlags(rawValue: entry.flags)
        let kind: NodeKind =
            if flags.contains(.directory) {
                .folder
            } else if flags.contains(.symbolicLink) {
                .symbolicLink
            } else if flags.contains(.special) {
                .other
            } else {
                .file
            }
        return NodeIdentity(
            device: devices[Int(entry.volumeIndex)],
            inode: entry.inode,
            modificationTime: FileTime(nanosecondsSince1970: entry.modificationTime),
            kind: kind,
            dataLength: kind == .folder ? 0 : entry.logicalSize)
    }

    public func volumeID(of node: NodeID) -> UUID? {
        var current = node
        while let parent = parent(of: current) {
            let flags = flags(of: current)
            if !flags.isDisjoint(with: [.firmlink, .otherSystemData]) {
                return firmlinkVolumeID
            }
            // Girilmeyen birime bakılmadı / A volume that was not entered was not looked at
            if flags.contains(.mountPoint) {
                return nil
            }
            current = parent
        }
        return rootVolumeID
    }

    private subscript(node: NodeID) -> Node {
        nodes[Int(node.index)]
    }
}

/// Ağaca henüz eklenmemiş bir öğe / An item not yet added to the tree
struct NewNode {
    var sizes = NodeSizes(allocated: 0, logical: 0)
    var flags: NodeFlags = []
    var device: Int32
    var inode: UInt64 = 0
    var modificationTime = FileTime(seconds: 0, nanoseconds: 0)
    var linkCount: UInt32 = 1
}

/// Ağacı kurar. Bir klasörün çocukları art arda eklenmelidir.
/// Builds the tree. The children of one folder must be appended back to back.
struct ScanTreeBuilder: Sendable {
    let rootPath: String
    private var nodes: [ScanTree.Node] = []
    private var names: [UInt8] = []
    private var devices: [Int32] = []
    /// Birden çok bağı olan dosyaların görülen düğümleri
    /// The nodes seen of files with more than one link
    private var linked: [FileID: [UInt32]] = [:]
    private let nameStoreLimit: Int
    private let nodeLimit: Int

    /// `UInt32` konumları en çok 4 GB adresler / `UInt32` offsets address at most 4 GB
    static let maximumNameStore = Int(UInt32.max)
    static let maximumNodes = Int(UInt32.max)

    init(
        rootPath: String, rootName: some Collection<UInt8>, root: NewNode,
        nameStoreLimit: Int = maximumNameStore, nodeLimit: Int = maximumNodes
    ) throws(ScanError) {
        self.rootPath = rootPath
        self.nameStoreLimit = min(nameStoreLimit, Self.maximumNameStore)
        self.nodeLimit = min(nodeLimit, Self.maximumNodes)
        try add(root, name: rootName, parent: 0)
    }

    @discardableResult
    mutating func append(
        _ node: NewNode, name: some Collection<UInt8>, to parent: UInt32
    ) throws(ScanError) -> UInt32 {
        let index = try add(node, name: name, parent: parent)
        let parentIndex = Int(parent)
        if nodes[parentIndex].childCount == 0 {
            nodes[parentIndex].firstChild = index
        }
        precondition(nodes[parentIndex].firstChild + nodes[parentIndex].childCount == index)
        nodes[parentIndex].childCount += 1
        return index
    }

    /// Hiçbir klasörün listesinde olmayan düğüm / A node in no folder's listing
    mutating func addDetached(
        _ node: NewNode, name: some Collection<UInt8>
    ) throws(ScanError) -> UInt32 {
        try add(node, name: name, parent: 0)
    }

    var count: Int { nodes.count }
    var nameStoreCount: Int { names.count }

    mutating func reserve(nodes nodeCount: Int, names nameCount: Int) {
        nodes.reserveCapacity(min(nodeCount, nodeLimit))
        names.reserveCapacity(min(nameCount, nameStoreLimit))
    }

    /// Düğümün yeniden eklenebilecek hâli; çocuksuz / The node ready to be added again, childless
    func newNode(at index: UInt32) -> NewNode {
        let node = nodes[Int(index)]
        return NewNode(
            sizes: NodeSizes(allocated: node.allocatedSize, logical: node.logicalSize),
            flags: NodeFlags(rawValue: node.flags), device: device(of: index), inode: node.inode,
            modificationTime: FileTime(nanosecondsSince1970: node.modificationTime))
    }

    @discardableResult
    private mutating func add(
        _ node: NewNode, name: some Collection<UInt8>, parent: UInt32
    ) throws(ScanError) -> UInt32 {
        let length = name.count
        guard nodes.count < nodeLimit, length <= Int(UInt16.max),
            length <= nameStoreLimit - names.count
        else {
            throw .treeTooLarge
        }
        let index = UInt32(nodes.count)
        var flags = node.flags
        if node.linkCount > 1, node.inode != 0, !flags.contains(.directory) {
            flags.insert(.hardLink)
        }
        nodes.append(
            ScanTree.Node(
                allocatedSize: node.sizes.allocated,
                logicalSize: node.sizes.logical,
                parent: parent,
                firstChild: 0,
                childCount: 0,
                nameOffset: UInt32(names.count),
                flags: flags.rawValue,
                nameLength: UInt16(length),
                volumeIndex: try volumeIndex(of: node.device),
                inode: node.inode,
                modificationTime: node.modificationTime.nanosecondsSince1970))
        names.append(contentsOf: name)
        // Klasör bağlarının grubu tutulmaz / Links to folders are not grouped
        if flags.contains(.hardLink), !flags.contains(.directory) {
            linked[FileID(device: node.device, inode: node.inode), default: []].append(index)
        }
        return index
    }

    private mutating func volumeIndex(of device: Int32) throws(ScanError) -> UInt16 {
        if let index = devices.lastIndex(of: device) {
            return UInt16(index)
        }
        guard devices.count <= Int(UInt16.max) else {
            throw .treeTooLarge
        }
        devices.append(device)
        return UInt16(devices.count - 1)
    }

    func children(of index: UInt32) -> Range<UInt32> {
        let node = nodes[Int(index)]
        return node.firstChild..<node.firstChild + node.childCount
    }

    func flags(of index: UInt32) -> NodeFlags {
        NodeFlags(rawValue: nodes[Int(index)].flags)
    }

    func nameBytes(of index: UInt32) -> ArraySlice<UInt8> {
        let node = nodes[Int(index)]
        let start = Int(node.nameOffset)
        return names[start..<start + Int(node.nameLength)]
    }

    func inode(of index: UInt32) -> UInt64 {
        nodes[Int(index)].inode
    }

    func device(of index: UInt32) -> Int32 {
        devices[Int(nodes[Int(index)].volumeIndex)]
    }

    mutating func add(flags: NodeFlags, to index: UInt32) {
        nodes[Int(index)].flags |= flags.rawValue
    }

    mutating func add(allocatedSize: UInt64, to index: UInt32) {
        nodes[Int(index)].allocatedSize = saturatingSum(
            nodes[Int(index)].allocatedSize, allocatedSize)
    }

    mutating func setIdentity(inode: UInt64, modificationTime: FileTime, of index: UInt32) {
        nodes[Int(index)].inode = inode
        nodes[Int(index)].modificationTime = modificationTime.nanosecondsSince1970
    }

    /// Klasör boyutlarını toplar, eksik toplamları yukarı doğru işaretler ve ağacı verir.
    /// Çocuk her zaman üst düğümden sonra geldiği için tek ters geçiş yeter. Toplamlar taşmak
    /// yerine en büyük değerde kalır.
    ///
    /// Adds up folder sizes, marks incomplete totals upwards and returns the tree. A child
    /// always comes after its parent, so one backwards pass is enough. Totals stick at the
    /// maximum instead of overflowing.
    consuming func finish(
        rootVolumeID: UUID? = nil, firmlinkVolumeID: UUID? = nil
    ) -> ScanTree {
        let linkGroups = countHardLinksOnce()
        var linkGroupOfNode: [UInt32: Int] = [:]
        for (group, links) in linkGroups.enumerated() {
            for link in links {
                linkGroupOfNode[link] = group
            }
        }
        var mountPoints: [NodeID] = []
        for index in nodes.indices.reversed() {
            let flags = NodeFlags(rawValue: nodes[index].flags)
            let isUnlisted = flags.isSuperset(of: [.directory, .notLocal])
            let isIncomplete =
                isUnlisted || flags.contains(.sizeIsLowerBound)
                || !flags.isDisjoint(with: .unreadable)
            if isIncomplete {
                nodes[index].flags |= NodeFlags.sizeIsLowerBound.rawValue
            }
            // Data düğümüne girilmiş ve sayılmıştır, ayrı birim olarak listelenmez
            // The Data node was entered and counted; it is not listed as a separate volume
            if flags.contains(.mountPoint), !flags.contains(.otherSystemData) {
                mountPoints.append(NodeID(index: UInt32(index)))
            }
            guard index > 0 else {
                break
            }
            let parent = Int(nodes[index].parent)
            if !flags.contains(.countedElsewhere) {
                nodes[parent].allocatedSize = saturatingSum(
                    nodes[parent].allocatedSize, nodes[index].allocatedSize)
                nodes[parent].logicalSize = saturatingSum(
                    nodes[parent].logicalSize, nodes[index].logicalSize)
            }
            if isIncomplete {
                nodes[parent].flags |= NodeFlags.sizeIsLowerBound.rawValue
            }
        }
        return ScanTree(
            rootPath: rootPath, nodes: nodes, names: names, devices: devices,
            linkGroups: linkGroups, linkGroupOfNode: linkGroupOfNode,
            mountPoints: mountPoints.reversed(), rootVolumeID: rootVolumeID,
            firmlinkVolumeID: firmlinkVolumeID)
    }

    /// Her dosyanın bağlarını yol sırasına dizer ve ilki dışındakileri işaretler. Sıra yalnızca
    /// adlara bağlıdır; listeleme sırası sonucu değiştirmez.
    /// Puts the links of each file in path order and marks all but the first. The order depends
    /// on the names alone, so the listing order does not change the result.
    private mutating func countHardLinksOnce() -> [[UInt32]] {
        linked.values.map { links in
            let sorted = links.map { (node: $0, path: path(to: $0)) }.sorted { left, right in
                left.path.lexicographicallyPrecedes(right.path) {
                    $0.lexicographicallyPrecedes($1)
                }
            }.map(\.node)
            for other in sorted.dropFirst() {
                nodes[Int(other)].flags |= NodeFlags.countedElsewhere.rawValue
            }
            return sorted
        }
    }

    /// Kökten düğüme adlar; yollar ad ad, bayt olarak karşılaştırılır
    /// The names from the root to the node; paths compare name by name, as bytes
    private func path(to index: UInt32) -> [ArraySlice<UInt8>] {
        var result: [ArraySlice<UInt8>] = []
        var current = index
        while current != 0 {
            result.append(nameBytes(of: current))
            current = nodes[Int(current)].parent
        }
        return result.reversed()
    }
}
