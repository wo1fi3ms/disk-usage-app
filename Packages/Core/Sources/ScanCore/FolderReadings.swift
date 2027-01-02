/// Başka bir okumanın bildirdiği bir öğe ya da klasör, olamayacak bir şey söylüyor
/// An item or folder reported by another reading says something that cannot be
package struct MalformedReading: Error, Equatable {
    package init() {}
}

/// Taramanın okuyamadığı klasörlerde başka bir sürecin bulduğu şeyler. Gelene güvenilmez: her öğe
/// eklenirken denetlenir, böylece içinde ağaca bozuk bir şey taşıyabilecek bir değer bulunmaz.
///
/// Öğeler düzey düzey gelir: üst düğümlerin sırası hiç azalmaz ve hep kendilerinden öncesini
/// gösterir. Çocukların art arda durması ve döngü olmaması buradan çıkar.
///
/// What another process found in folders the scan could not read. What arrives is not trusted:
/// every item is checked as it is added, so no value here can carry anything broken into a tree.
///
/// Items come level by level: the order of the parents never goes down and always points to what
/// came before. That children are adjacent and that there are no cycles follows from this.
package struct FolderReadings: Sendable {
    /// Klasörün altında izin verilen düzey sayısı. `PATH_MAX`'a sığan bir yol en çok 512 düzeydir.
    /// The levels allowed below a folder. A path that fits in `PATH_MAX` has at most 512.
    package static let maximumDepth = 1_024
    package static let maximumNameLength = 1_023
    /// Bağlama noktalarının getirebileceği ayrı aygıt sayısı
    /// The number of different devices that mount points may bring
    package static let maximumDevices = 64

    struct Folder {
        let target: ClosedFolder
        /// Okunduysa içerik eksik olabilir; okunmadıysa neden
        /// If it was read, what may be missing; if not, the reason
        let flags: NodeFlags
        let isRead: Bool
        let allocatedSize: UInt64
        var firstChild: UInt32 = 0
        var childCount: UInt32 = 0
    }

    private(set) var folders: [Folder] = []
    /// `parent`, üstü klasörün kendisiyse `topLevel | klasör sırası`, değilse buradaki sıradır
    /// `parent` is `topLevel | number of the folder` right below a folder, else an index in here
    private(set) var nodes: [ScanTree.Node] = []
    private(set) var names: [UInt8] = []
    private(set) var devices: [Int32] = []
    private(set) var cloneNodes: [UInt32] = []
    private(set) var cloneIDs: [UInt64] = []
    private(set) var hasLinkedFolders = false

    static let topLevel: UInt32 = 1 << 31

    /// Süren klasörün ilk öğesinin buradaki sırası / The index in here of its first item
    private var start = 0
    private var lastParent: UInt32 = 0
    private var levels = LevelCounter()

    package init() {}

    /// Okunan öğe sayısı / The number of items read
    package var itemCount: Int { nodes.count }

    /// Açılamayan klasör okunmamış kalır; `reason` tek bir okunamama nedenidir
    /// A folder that could not be opened stays unread; `reason` is one reason for that
    package mutating func addUnread(
        _ folder: ClosedFolder, reason: NodeFlags
    ) throws(MalformedReading) {
        guard [.permissionDenied, .privacyDenied, .readFailed].contains(reason) else {
            throw MalformedReading()
        }
        folders.append(Folder(target: folder, flags: reason, isRead: false, allocatedSize: 0))
    }

    /// Okunan klasör. `flags` yalnızca içeriğin neden eksik olabileceğini söyler; öğeleri `add` ile
    /// ardından gelir.
    /// A folder that was read. `flags` only says why the contents may be incomplete; its items
    /// follow through `add`.
    package mutating func addRead(
        _ folder: ClosedFolder, flags: NodeFlags, allocatedSize: UInt64
    ) throws(MalformedReading) {
        guard flags.isSubset(of: NodeFlags.unreadable.union(.notLocal)) else {
            throw MalformedReading()
        }
        folders.append(
            Folder(target: folder, flags: flags, isRead: true, allocatedSize: allocatedSize))
        start = nodes.count
        lastParent = 0
        levels = LevelCounter()
    }

    /// Son okunan klasörün bir öğesi. `parent` 0 ise klasörün kendisi, yoksa o klasörün
    /// `parent`'ıncı öğesidir.
    /// An item of the folder read last. `parent` is the folder itself if 0, else the item of that
    /// folder with this number.
    package mutating func add(
        _ node: NewNode, name: UnsafeRawBufferPointer, parent: UInt32
    ) throws(MalformedReading) {
        guard let folder = folders.last, folder.isRead, nodes.count < Int(Self.topLevel),
            names.count + name.count <= ScanTreeBuilder.maximumNameStore, Self.isName(name),
            Self.isPossible(node),
            node.device == folder.target.device || node.flags.contains(.mountPoint)
        else {
            throw MalformedReading()
        }
        let number = nodes.count - start + 1
        guard parent >= lastParent, parent < number else {
            throw MalformedReading()
        }
        levels.add(number, parent: Int(parent))
        guard levels.count <= Self.maximumDepth else {
            throw MalformedReading()
        }
        lastParent = parent

        let index = UInt32(nodes.count)
        let storedParent: UInt32
        if parent == 0 {
            storedParent = Self.topLevel | UInt32(folders.count - 1)
            if folder.childCount == 0 {
                folders[folders.count - 1].firstChild = index
            }
            folders[folders.count - 1].childCount += 1
        } else {
            let holder = start + Int(parent) - 1
            storedParent = UInt32(holder)
            let flags = NodeFlags(rawValue: nodes[holder].flags)
            guard flags.contains(.directory),
                flags.isDisjoint(with: [.mountPoint, .firmlink, .countedElsewhere])
            else {
                throw MalformedReading()
            }
            if nodes[holder].childCount == 0 {
                nodes[holder].firstChild = index
            }
            nodes[holder].childCount += 1
        }
        nodes.append(
            ScanTree.Node(
                allocatedSize: node.sizes.allocated, logicalSize: node.sizes.logical,
                parent: storedParent, firstChild: 0, childCount: 0,
                nameOffset: UInt32(names.count), flags: node.flags.rawValue,
                nameLength: UInt16(name.count), volumeIndex: try deviceIndex(node.device),
                inode: node.inode,
                modificationTime: node.modificationTime.nanosecondsSince1970))
        names.append(contentsOf: name)
        if node.cloneID != 0 {
            cloneNodes.append(index)
            cloneIDs.append(node.cloneID)
        }
        if node.flags.isSuperset(of: [.directory, .hardLink]) {
            hasLinkedFolders = true
        }
    }

    private mutating func deviceIndex(_ device: Int32) throws(MalformedReading) -> UInt16 {
        if let index = devices.lastIndex(of: device) {
            return UInt16(index)
        }
        guard devices.count < Self.maximumDevices else {
            throw MalformedReading()
        }
        devices.append(device)
        return UInt16(devices.count - 1)
    }

    /// Tek bir yol bileşeni / A single path component
    private static func isName(_ name: UnsafeRawBufferPointer) -> Bool {
        let dot = UInt8(ascii: ".")
        return !name.isEmpty && name.count <= maximumNameLength && !name.contains(0)
            && !name.contains(UInt8(ascii: "/"))
            && !(name.count <= 2 && name.allSatisfy { $0 == dot })
    }

    /// Bu kuralların izin verdiği, yürüyüşün bir girdiden kurabildiği düğümlerdir
    /// (`TreeScanner.node(for:)`); ağacı kuranın kendi koyduğu işaretler gelemez.
    /// What these rules let through are the nodes the walk can make of an entry
    /// (`TreeScanner.node(for:)`); marks that whoever builds the tree sets itself cannot arrive.
    private static func isPossible(_ node: NewNode) -> Bool {
        let flags = node.flags
        let known: NodeFlags = [
            .directory, .symbolicLink, .mountPoint, .firmlink, .permissionDenied, .privacyDenied,
            .readFailed, .notLocal, .mayShareBlocks, .special, .sizeIsLowerBound, .hardLink,
            .countedElsewhere, .compressed, .sparse,
        ]
        let kinds = flags.intersection([.directory, .symbolicLink, .special])
        guard flags.isSubset(of: known), kinds.rawValue.nonzeroBitCount <= 1 else {
            return false
        }
        guard flags.contains(.directory) else {
            return flags.isDisjoint(with: [.mountPoint, .firmlink, .countedElsewhere])
                && (node.cloneID == 0
                    || flags.contains(.mayShareBlocks) && node.sizes.allocated > 0)
        }
        return flags.isDisjoint(with: [.compressed, .sparse, .sizeIsLowerBound])
            && node.cloneID == 0 && node.sizes.logical == 0
            // Yalnızca sabit bağlı klasör başka yoldan sayılmış olabilir; firmlink'e girilmez
            // Only a linked folder can be counted by another path; a firmlink is not entered
            && (!flags.contains(.countedElsewhere) || flags.contains(.hardLink))
            && (!flags.contains(.firmlink) || flags.contains(.readFailed))
    }

    // MARK: Ağaca eklerken okunanlar / Read while adding to a tree

    func name(at index: Int) -> ArraySlice<UInt8> {
        let node = nodes[index]
        let start = Int(node.nameOffset)
        return names[start..<start + Int(node.nameLength)]
    }

    func listedNode(at index: Int) -> NewNode {
        let node = nodes[index]
        let flags = NodeFlags(rawValue: node.flags)
        var cloneID: UInt64 = 0
        if flags.contains(.mayShareBlocks),
            let found = sortedPosition(
                of: UInt32(index), count: cloneNodes.count, at: { cloneNodes[$0] })
        {
            cloneID = cloneIDs[found]
        }
        return NewNode(
            sizes: NodeSizes(allocated: node.allocatedSize, logical: node.logicalSize),
            flags: flags, device: devices[Int(node.volumeIndex)], inode: node.inode,
            modificationTime: FileTime(nanosecondsSince1970: node.modificationTime),
            cloneID: cloneID)
    }
}
