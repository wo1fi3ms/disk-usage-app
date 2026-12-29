/// Değişmez tarama sonucu. Düğümler tek dizide, bir klasörün çocukları art arda durur; adlar
/// tek bir UTF-8 bellektedir.
///
/// The immutable result of a scan. Nodes sit in one array with the children of a folder next to
/// each other; names share one UTF-8 store.
public struct ScanTree: TreeReading {
    /// Sabit 56 bayt / A fixed 56 bytes
    struct Node: Sendable {
        var allocatedSize: UInt64
        /// Klasör olmayanda `identity.dataLength` de budur; sonraki boyut kuralları üzerine
        /// yazmamalıdır.
        /// For a non-folder this is also `identity.dataLength`; later size rules must not
        /// overwrite it.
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

    public var root: NodeID { NodeID(index: 0) }

    public func parent(of node: NodeID) -> NodeID? {
        node.index == 0 ? nil : NodeID(index: self[node].parent)
    }

    public func children(of node: NodeID) -> [NodeID] {
        let entry = self[node]
        return (entry.firstChild..<entry.firstChild + entry.childCount).map(NodeID.init(index:))
    }

    public func name(of node: NodeID) -> String {
        let entry = self[node]
        let start = Int(entry.nameOffset)
        return String(decoding: names[start..<start + Int(entry.nameLength)], as: UTF8.self)
    }

    public func sizes(of node: NodeID) -> NodeSizes {
        let entry = self[node]
        return NodeSizes(allocated: entry.allocatedSize, logical: entry.logicalSize)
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
}

/// Ağacı kurar. Bir klasörün çocukları art arda eklenmelidir.
/// Builds the tree. The children of one folder must be appended back to back.
struct ScanTreeBuilder {
    private let rootPath: String
    private var nodes: [ScanTree.Node] = []
    private var names: [UInt8] = []
    private var devices: [Int32] = []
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
        nodes.append(
            ScanTree.Node(
                allocatedSize: node.sizes.allocated,
                logicalSize: node.sizes.logical,
                parent: parent,
                firstChild: 0,
                childCount: 0,
                nameOffset: UInt32(names.count),
                flags: node.flags.rawValue,
                nameLength: UInt16(length),
                volumeIndex: try volumeIndex(of: node.device),
                inode: node.inode,
                modificationTime: node.modificationTime.nanosecondsSince1970))
        names.append(contentsOf: name)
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
    consuming func finish() -> ScanTree {
        for index in nodes.indices.reversed() {
            let flags = NodeFlags(rawValue: nodes[index].flags)
            let isUnlisted = flags.isSuperset(of: [.directory, .notLocal])
            let isIncomplete =
                isUnlisted || flags.contains(.sizeIsLowerBound)
                || !flags.isDisjoint(with: .unreadable)
            if isIncomplete {
                nodes[index].flags |= NodeFlags.sizeIsLowerBound.rawValue
            }
            guard index > 0 else {
                break
            }
            let parent = Int(nodes[index].parent)
            nodes[parent].allocatedSize = saturatingSum(
                nodes[parent].allocatedSize, nodes[index].allocatedSize)
            nodes[parent].logicalSize = saturatingSum(
                nodes[parent].logicalSize, nodes[index].logicalSize)
            if isIncomplete {
                nodes[parent].flags |= NodeFlags.sizeIsLowerBound.rawValue
            }
        }
        return ScanTree(rootPath: rootPath, nodes: nodes, names: names, devices: devices)
    }

    private func saturatingSum(_ left: UInt64, _ right: UInt64) -> UInt64 {
        let (sum, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : sum
    }
}
