extension ScanTree {
    /// Okunamayan klasörlerin başka bir okumada bulunan içeriğiyle yeni bir ağaç; bu ağaca
    /// dokunulmaz. Sonuç, her şeyi okuyabilen tek bir taramanınkidir: sabit bağlar ve kopyalar iki
    /// okumada birlikte bir kez sayılır, toplamlar ve eksik işaretleri yeniden çıkarılır. Farkı,
    /// gelen her düğümdeki `readByHelper` işaretidir.
    ///
    /// Düğüm numaraları yeni ağaçta değişir.
    ///
    /// A new tree with what another reading found in the folders that could not be read; this tree
    /// is left alone. The result is that of a single scan that could read everything: hard links
    /// and copies count once across both readings, totals and marks of what is missing are worked
    /// out again. It differs in the mark `readByHelper` on every node that came in.
    ///
    /// The numbers of the nodes are others in the new tree.
    ///
    /// `.itemChanged`: `readings` bu ağacın klasörlerine ait değil
    /// `.itemChanged`: `readings` is not about folders of this tree
    package func adding(
        _ readings: FolderReadings, isCancelled: () -> Bool = { false }
    ) throws(ScanError) -> ScanTree {
        guard nodes.count + readings.nodes.count <= ScanTreeBuilder.maximumNodes else {
            throw .treeTooLarge
        }
        var addition = try TreeAddition(tree: self, readings: readings)
        try addition.placeLinkedFolders(isCancelled: isCancelled)
        return try addition.build(isCancelled: isCancelled)
    }
}

/// Ağaç ve gelenler tek bir numaralamada: önce ağacın düğümleri, ardından gelen öğeler. İkisinin
/// de düğümleri kopyalanmaz.
/// The tree and what came in under one numbering: first the nodes of the tree, then the items that
/// came in. The nodes of neither are copied.
private struct TreeAddition {
    let tree: ScanTree
    let readings: FolderReadings
    private let base: UInt32
    /// Ağacın düğümünden ona eklenecek klasöre / From a node of the tree to the folder added to it
    private var grafts: [UInt32: Int] = [:]
    /// Birinci geçişin firmlink'le girip saydığı klasörler; yalnızca Data biriminin altına
    /// eklenirken gerekir
    /// Folders the first pass entered through a firmlink and counted; needed only when adding
    /// below the Data volume
    private var firmlinkTargets: Set<FileID> = []
    /// İçeriği başka yolda sayılan sabit bağlı klasörler
    /// Linked folders whose contents are counted under another path
    private var elsewhere: Set<UInt32> = []

    init(tree: ScanTree, readings: FolderReadings) throws(ScanError) {
        self.tree = tree
        self.readings = readings
        base = UInt32(tree.nodes.count)
        var isBelowData = false
        for (number, folder) in readings.folders.enumerated() {
            let node = folder.target.node
            guard node.index < base else {
                throw .itemChanged
            }
            let identity = tree.identity(of: node)
            guard tree.flags(of: node).isSuperset(of: [.directory, .permissionDenied]),
                identity.device == folder.target.device, identity.inode == folder.target.inode,
                grafts.updateValue(number, forKey: node.index) == nil
            else {
                throw .itemChanged
            }
            var current = node
            while !isBelowData, let parent = tree.parent(of: current) {
                isBelowData = tree.flags(of: parent).contains(.otherSystemData)
                current = parent
            }
        }
        guard isBelowData else {
            return
        }
        for (index, node) in tree.nodes.enumerated() {
            let flags = NodeFlags(rawValue: node.flags)
            if flags.isSuperset(of: [.directory, .firmlink]),
                flags.isDisjoint(with: NodeFlags.unreadable.union(.mountPoint))
            {
                let identity = tree.identity(of: NodeID(index: UInt32(index)))
                firmlinkTargets.insert(FileID(device: identity.device, inode: identity.inode))
            }
        }
    }

    private func name(of node: UInt32) -> ArraySlice<UInt8> {
        node < base
            ? tree.bytes(of: NodeID(index: node)) : readings.name(at: Int(node - base))
    }

    /// Düğümün yeni ağaca gireceği hâl ve çocukları; paket işareti sonradan konur
    /// The node as it enters the new tree, and its children; the package mark is set later
    private func resolve(_ node: UInt32) -> (node: NewNode, children: Range<UInt32>) {
        var result: NewNode
        var children: Range<UInt32>
        if node < base {
            result = tree.listedNode(at: node)
            let entry = tree.nodes[Int(node)]
            children = entry.firstChild..<entry.firstChild + entry.childCount
            if let folder = grafts[node].map({ readings.folders[$0] }) {
                result.flags.remove(.permissionDenied)
                result.flags.formUnion(folder.flags)
                if folder.isRead {
                    result.flags.insert(.readByHelper)
                    result.sizes.allocated = folder.allocatedSize
                    children = added(folder.firstChild, folder.childCount)
                }
            }
        } else {
            let index = Int(node - base)
            result = readings.listedNode(at: index)
            result.flags.insert(.readByHelper)
            let entry = readings.nodes[index]
            children = added(entry.firstChild, entry.childCount)
        }
        let isCountedByFirmlink =
            !firmlinkTargets.isEmpty && node >= base && result.flags.contains(.directory)
            && firmlinkTargets.contains(FileID(device: result.device, inode: result.inode))
        if elsewhere.contains(node) || isCountedByFirmlink {
            // Listelemede görüldüğü hâli; içine girilmez / As the listing saw it; not entered
            result.flags.subtract(NodeFlags.unreadable.union([.notLocal, .mountPoint]))
            result.flags.insert(.countedElsewhere)
            result.sizes = NodeSizes(allocated: 0, logical: 0)
            children = 0..<0
        }
        return (result, children)
    }

    private func added(_ first: UInt32, _ count: UInt32) -> Range<UInt32> {
        base + first..<base + first + count
    }

    /// Sabit bağlı klasörün (HFS+) içeriği iki okumada da bulunmuş olabilir. Taramadaki gibi, ad
    /// sırasında derinlik öncelikli gezmede ilk gelen ve açılabilmiş yolun altında kalır
    /// (`Forest.placeLinkedContents`).
    ///
    /// The contents of a linked folder (HFS+) may have been found by both readings. As in a scan,
    /// they stay under the path that comes first in a depth first walk in name order and could be
    /// opened (`Forest.placeLinkedContents`).
    mutating func placeLinkedFolders(isCancelled: () -> Bool) throws(ScanError) {
        let linkedFolder: NodeFlags = [.directory, .hardLink]
        let isTargetLinked = readings.folders.contains {
            $0.isRead && tree.flags(of: $0.target.node).isSuperset(of: linkedFolder)
        }
        guard readings.hasLinkedFolders || isTargetLinked else {
            return
        }
        var placed: Set<FileID> = []
        var pending: [UInt32] = [0]
        var seen = 0
        while let node = pending.popLast() {
            seen += 1
            if seen & 0x3FF == 0, isCancelled() {
                throw .cancelled
            }
            let (found, children) = resolve(node)
            if found.flags.isSuperset(of: linkedFolder) {
                let folder = FileID(device: found.device, inode: found.inode)
                if placed.contains(folder) {
                    elsewhere.insert(node)
                    continue
                }
                let unopened = NodeFlags.unreadable.union([
                    .notLocal, .mountPoint, .countedElsewhere,
                ])
                if !children.isEmpty || found.flags.isDisjoint(with: unopened) {
                    placed.insert(folder)
                }
            }
            // Sondan alınır, bu yüzden tersten / Taken from the end, hence in reverse
            pending.append(
                contentsOf: children.filter(isFolder).sorted {
                    name(of: $1).lexicographicallyPrecedes(name(of: $0))
                })
        }
    }

    private func isFolder(_ node: UInt32) -> Bool {
        let flags =
            node < base ? tree.nodes[Int(node)].flags : readings.nodes[Int(node - base)].flags
        return NodeFlags(rawValue: flags).contains(.directory)
    }

    /// Düğümleri `Fragment.merged` gibi kökten başlayarak düzey düzey dizer
    /// Lays the nodes out level by level from the root, as `Fragment.merged` does
    func build(isCancelled: () -> Bool) throws(ScanError) -> ScanTree {
        var packages = PackageTypes()
        let root = resolve(0)
        var result = try ScanTreeBuilder(
            rootPath: tree.rootPath, rootName: name(of: 0), root: root.node)
        result.reserve(
            nodes: tree.nodes.count + readings.nodes.count,
            names: tree.names.count + readings.names.count,
            clones: tree.cloneNodes.count + readings.cloneNodes.count)
        // Çıktıdaki sıra kuyruktur / The output order is the queue
        var folders: [(UInt32, Range<UInt32>)] = [(0, root.children)]
        var next = 0
        while next < folders.count {
            let (parent, children) = folders[next]
            next += 1
            if next & 0x3FF == 0, isCancelled() {
                throw .cancelled
            }
            for child in children {
                var (node, children) = resolve(child)
                let name = name(of: child)
                if child >= base, node.flags.contains(.directory), packages.isPackage(name: name) {
                    node.flags.insert(.package)
                }
                let index = try result.append(node, name: name, to: parent)
                if !children.isEmpty {
                    folders.append((index, children))
                }
            }
        }
        return result.finish(
            rootVolumeID: tree.rootVolumeID, firmlinkVolumeID: tree.firmlinkVolumeID)
    }
}
