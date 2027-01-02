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
    package let devices: [Int32]
    /// Sabit bağlar ve saf kopyalar / Hard links and pure copies
    let countGroups: CountGroups
    /// Klon kimliği olan düğümler, düğüm sırasında, ve kimlikleri: başka bir okumanın sonucu
    /// eklenirken kopyalar yeniden gruplanır.
    /// The nodes with a clone id, in node order, and their ids: copies are grouped again when the
    /// result of another reading is added.
    let cloneNodes: [UInt32]
    let cloneIDs: [UInt64]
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

    package func bytes(of node: NodeID) -> ArraySlice<UInt8> {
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

    /// Boyutu `node` ile birlikte bir kez sayılan adlar, yol sırasında; ilki sayılır. Sabit bağı
    /// ya da kopyası olmayan düğümde `nil`; öteki bağı taramanın dışında olan dosya tek adlı bir
    /// gruptur. Sabit bağlı klasörün grubu tutulmaz: boyutu öteki yola aktarılamaz.
    /// The names whose size counts once with that of `node`, in path order; the first is counted.
    /// `nil` for a node without hard links or copies; a file whose other link is outside the scan
    /// is a group of one name. A folder with hard links has no group: its size cannot be passed
    /// on to the other path.
    func namesCountedOnce(with node: NodeID) -> [NodeID]? {
        countGroup(of: node).map { group in
            members(ofCountGroup: group).sorted { precedes($0, $1) }
        }
    }

    /// `node`'un grubunun numarası / The number of the group of `node`
    package func countGroup(of node: NodeID) -> Int? {
        countGroups.group(of: node.index)
    }

    /// Sırasız; sıralamak gerekmeyince kullanılır / Unordered, for when no order is needed
    package func members(ofCountGroup group: Int) -> [NodeID] {
        countGroups.members(of: group).map(NodeID.init(index:))
    }

    /// Yol sırasında `left` önce mi / Whether `left` comes first in path order
    package func precedes(_ left: NodeID, _ right: NodeID) -> Bool {
        precedesInPathOrder(
            left.index, right.index, parent: { nodes[Int($0)].parent },
            name: { bytes(of: NodeID(index: $0)) })
    }

    /// Düğümde tutulan boyutlar; başka yerde sayılan dosyada `sizes(of:)` 0 verir, bunlar kalır
    /// The sizes the node keeps; `sizes(of:)` gives 0 for a file counted elsewhere, these stay
    package func storedSizes(of node: NodeID) -> NodeSizes {
        let entry = self[node]
        return NodeSizes(allocated: entry.allocatedSize, logical: entry.logicalSize)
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
package struct NewNode: Sendable {
    package var sizes = NodeSizes(allocated: 0, logical: 0)
    package var flags: NodeFlags = []
    package var device: Int32
    package var inode: UInt64 = 0
    package var modificationTime = FileTime(seconds: 0, nanoseconds: 0)
    var linkCount: UInt32 = 1
    /// Yalnızca blok paylaşıyor olabilecek, yer tutan dosyalarda; ötekilerde 0
    /// Only on files that may share blocks and take space; 0 otherwise
    package var cloneID: UInt64 = 0
}

extension NewNode {
    package init(
        sizes: NodeSizes, flags: NodeFlags, device: Int32, inode: UInt64,
        modificationTime: FileTime, cloneID: UInt64
    ) {
        self.init(
            sizes: sizes, flags: flags, device: device, inode: inode,
            modificationTime: modificationTime, linkCount: 1, cloneID: cloneID)
    }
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
    /// Klon kimliği olan düğümler, düğüm sırasında, ve kimlikleri. `Node` büyümesin diye ayrı
    /// dizilerde: çoğu dosyanın kimliği tutulmaz.
    /// The nodes with a clone id, in node order, and their ids. Kept apart so that `Node` does
    /// not grow: most files keep none.
    private var cloneNodes: [UInt32] = []
    private var cloneIDs: [UInt64] = []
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
    var cloneCount: Int { cloneNodes.count }

    mutating func reserve(nodes nodeCount: Int, names nameCount: Int, clones: Int) {
        nodes.reserveCapacity(min(nodeCount, nodeLimit))
        names.reserveCapacity(min(nameCount, nameStoreLimit))
        cloneNodes.reserveCapacity(min(clones, nodeLimit))
        cloneIDs.reserveCapacity(min(clones, nodeLimit))
    }

    /// Düğümün yeniden eklenebilecek hâli; çocuksuz / The node ready to be added again, childless
    func newNode(at index: UInt32) -> NewNode {
        let node = nodes[Int(index)]
        return NewNode(
            sizes: NodeSizes(allocated: node.allocatedSize, logical: node.logicalSize),
            flags: NodeFlags(rawValue: node.flags), device: device(of: index), inode: node.inode,
            modificationTime: FileTime(nanosecondsSince1970: node.modificationTime),
            cloneID: cloneID(of: index))
    }

    private func cloneID(of index: UInt32) -> UInt64 {
        guard flags(of: index).contains(.mayShareBlocks),
            let found = sortedPosition(of: index, count: cloneNodes.count, at: { cloneNodes[$0] })
        else {
            return 0
        }
        return cloneIDs[found]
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
        if node.cloneID != 0 {
            cloneNodes.append(index)
            cloneIDs.append(node.cloneID)
        }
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
        let countGroups = countSharedSizesOnce()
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
            countGroups: countGroups, cloneNodes: cloneNodes, cloneIDs: cloneIDs,
            mountPoints: mountPoints.reversed(), rootVolumeID: rootVolumeID,
            firmlinkVolumeID: firmlinkVolumeID)
    }

    /// Birden çok adla görülen boyutu bir kez sayar. Önce her dosyanın sabit bağları: yol
    /// sırasında ilk gelen sayılır. Sonra saf kopyalar: aynı birimde aynı klon kimliğini ve aynı
    /// ayrılmış boyutu taşıyan dosyalar bağlarıyla birlikte tek grup olur ve boyut yine yol
    /// sırasındaki ilk addadır. Sıra yalnızca adlara bağlıdır; listeleme ve işçi sırası sonucu
    /// değiştirmez.
    ///
    /// Kimlik veri akışınındır, ayrılmış boyut ise bütün çatalların: kaynak çatalı sonradan
    /// yazılan kopya kimliğini korur ama büyür ve tam sayılır.
    ///
    /// Counts once a size seen under several names. First the hard links of each file: the first
    /// in path order is counted. Then pure copies: files of one volume with the same clone id and
    /// the same allocated size form one group with their links, and the size is again on the first
    /// name in path order. The order depends on the names alone; neither listing nor workers
    /// change the result.
    ///
    /// The id belongs to the data stream, the allocated size to all forks: a copy whose resource
    /// fork was written later keeps its id but grows, and counts in full.
    private mutating func countSharedSizesOnce() -> CountGroups {
        var links = linked.values.map { $0.sorted { precedes($0, $1) } }
        linked = [:]
        links.sort { $0[0] < $1[0] }
        var groupOfLink: [UInt32: Int] = [:]
        for (number, group) in links.enumerated() {
            for link in group {
                groupOfLink[link] = number
            }
            for other in group.dropFirst() {
                nodes[Int(other)].flags |= NodeFlags.countedElsewhere.rawValue
            }
        }

        var files = cloneFiles(links: links, groupOfLink: groupOfLink)
        var groups = CountGroups()
        groups.reserve(files.count)
        var start = 0
        while start < files.count {
            let first = files[start]
            var end = start + 1
            while end < files.count, files[end].volume == first.volume,
                files[end].cloneID == first.cloneID, files[end].allocated == first.allocated
            {
                end += 1
            }
            let copies = files[start..<end]
            start = end
            // Tek dosya kopya değildir / A single file is no copy
            guard copies.contains(where: { inode(of: $0.node) != inode(of: first.node) }) else {
                continue
            }
            var counted = first.node
            for copy in copies.dropFirst() where precedes(copy.node, counted) {
                counted = copy.node
            }
            var members: [UInt32] = []
            for copy in copies {
                // Taramada iki kez görülen dosya da bir kez sayılır
                // A file seen twice during the scan counts once too
                if copy.node != counted {
                    var mark = NodeFlags.countedElsewhere
                    if inode(of: copy.node) != inode(of: counted) {
                        mark.insert(.countedAsCopy)
                    }
                    nodes[Int(copy.node)].flags |= mark.rawValue
                }
                if let number = groupOfLink[copy.node] {
                    members += links[number]
                    links[number] = []
                } else {
                    members.append(copy.node)
                }
            }
            groups.append(members)
        }
        files = []
        for group in links where !group.isEmpty {
            groups.append(group)
        }
        groups.index()
        return groups
    }

    private typealias CloneFile = (volume: UInt16, cloneID: UInt64, allocated: UInt64, node: UInt32)

    /// Klon kimliği olan her dosya bir kez, kimlik ve boyut sırasında; sabit bağlı dosyayı sayılan
    /// bağı temsil eder.
    /// Each file with a clone id once, in the order of id and size; a hard linked file is stood
    /// for by its counted link.
    private func cloneFiles(
        links: [[UInt32]], groupOfLink: [UInt32: Int]
    ) -> [CloneFile] {
        var files: [CloneFile] = []
        files.reserveCapacity(cloneNodes.count)
        func add(_ node: UInt32, _ cloneID: UInt64) {
            let entry = nodes[Int(node)]
            files.append((entry.volumeIndex, cloneID, entry.allocatedSize, node))
        }
        var taken: Set<Int> = []
        var others: [(group: Int, cloneID: UInt64)] = []
        for (node, cloneID) in zip(cloneNodes, cloneIDs) {
            let number = groupOfLink[node]
            if flags(of: node).contains(.countedElsewhere) {
                if let number {
                    others.append((number, cloneID))
                }
            } else {
                add(node, cloneID)
                if let number {
                    taken.insert(number)
                }
            }
        }
        // Sayılan bağ, dosya klonlanmadan önce listelenmiş olabilir; öteki bağın kimliği geçerlidir
        // The counted link may have been listed before the file was cloned; another link tells
        for (number, cloneID) in others where taken.insert(number).inserted {
            add(links[number][0], cloneID)
        }
        files.sort {
            ($0.volume, $0.cloneID, $0.allocated, $0.node)
                < ($1.volume, $1.cloneID, $1.allocated, $1.node)
        }
        return files
    }

    private func precedes(_ left: UInt32, _ right: UInt32) -> Bool {
        precedesInPathOrder(
            left, right, parent: { nodes[Int($0)].parent }, name: { nameBytes(of: $0) })
    }
}
