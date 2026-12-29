import Foundation

/// Bir parçadaki düğüm / A node of a fragment
struct NodeRef: Hashable, Sendable {
    let fragment: Int
    let index: UInt32
}

/// Sabit bağlı bir klasöre bir yoldan yapılan ziyaret
/// A visit to a folder with hard links by one of its paths
struct LinkVisit: Sendable {
    let node: UInt32
    let folder: FileID
    /// Klasör açılabildi / The folder could be opened
    let opened: Bool
}

/// Bir işçinin tek bir işte okuduğu şey: kendi düğüm ve ad belleği ve öbür parçalarla bağları.
/// What a worker read in one job: its own node and name store and how it joins the others.
struct Fragment: Sendable {
    let id: Int
    var builder: ScanTreeBuilder
    /// Bu parçanın kökü o düğüme eklenir: bayraklar ve ayrılmış boyut eklenir, kimlik ve çocuklar
    /// alınır. Kök parçada `nil`.
    /// The root of this fragment is added to that node: flags and allocated size are added,
    /// identity and children are taken over. `nil` for the root fragment.
    var target: NodeRef?
    var linkVisits: [LinkVisit] = []
    /// Sabit bağlı klasörlerin bir kez listelenen içeriği; hangi yolun altında duracağına
    /// birleştirme karar verir
    /// The contents of linked folders, listed once; merging decides which path they go under
    var linkedContents: [(folder: FileID, node: UInt32)] = []
    var firmlinkTargets: Set<FileID> = []
    /// Firmlink'lerle ve ikinci geçişte girilen birimler
    /// The volumes entered through firmlinks and in the second pass
    var firmlinkVolumeIDs: Set<UUID> = []
    var details: [FileDetail] = []
    /// Yalnızca kök parçada / On the root fragment only
    var volumeID: UUID?
    var needsDataPass = false
    var rootHandle: DirectoryHandle?

    init(id: Int, builder: ScanTreeBuilder) {
        self.id = id
        self.builder = builder
    }

    /// Kök parça / The root fragment
    init(root builder: ScanTreeBuilder) {
        self.init(id: 0, builder: builder)
    }

    /// Parçaları tek ağaçta birleştirir. Düğümler kökten başlayarak düzey düzey dizilir: bir
    /// klasörün çocukları art arda durur ve sıra işçi sayısına bağlı değildir.
    ///
    /// Joins the fragments into one tree. The nodes are laid out level by level from the root:
    /// the children of a folder are adjacent and the order does not depend on the number of
    /// workers.
    ///
    /// `isCancelled` birleştirme sürerken sorulur; iptal edilmişse `.cancelled` atılır.
    /// `isCancelled` is asked while merging; `.cancelled` is thrown if it says so.
    static func merged(
        _ fragments: [Fragment], nameStoreLimit: Int, isCancelled: () -> Bool = { false }
    ) throws(ScanError) -> (tree: ScanTree, details: [FileDetail]) {
        var forest = Forest(fragments)
        try forest.placeLinkedContents(isCancelled: isCancelled)
        var root = forest.resolve(NodeRef(fragment: 0, index: 0))
        var tree = try ScanTreeBuilder(
            rootPath: forest.rootPath, rootName: forest.name(of: NodeRef(fragment: 0, index: 0)),
            root: root.node, nameStoreLimit: nameStoreLimit)
        tree.reserve(
            nodes: forest.nodeCount, names: forest.nameCount, clones: forest.cloneCount)
        // Çıktıdaki sıra kuyruktur / The output order is the queue
        var folders: [(UInt32, NodeRef)] = []
        var next = 0
        if let children = root.children {
            folders.append((0, children))
        }
        while next < folders.count {
            let (parent, folder) = folders[next]
            next += 1
            if next & 0x3FF == 0, isCancelled() {
                throw .cancelled
            }
            for child in forest.children(of: folder) {
                root = forest.resolve(child)
                let index = try tree.append(root.node, name: forest.name(of: child), to: parent)
                if let children = root.children {
                    folders.append((index, children))
                }
            }
        }
        let details = fragments.flatMap(\.details)
        // Data'dır. Kökün biriminde kalan tek tük bir firmlink ötekileri belirsiz kılmaz: UUID
        // taşımadan önce diskle karşılaştırılır, yani en çok onun altındakiler reddedilir.
        // This is Data. A stray firmlink that stays on the volume of the root does not make the
        // others unclear: the UUID is compared with the disk before a move, so at most what is
        // below that one is refused.
        let rootVolumeID = fragments.first { $0.id == 0 }?.volumeID
        let entered = fragments.reduce(into: Set<UUID>()) { $0.formUnion($1.firmlinkVolumeIDs) }
        let others = entered.filter { $0 != rootVolumeID }
        let finished = tree.finish(
            rootVolumeID: rootVolumeID,
            firmlinkVolumeID: others.count > 1 ? nil : others.first ?? entered.first)
        return (finished, details)
    }
}

/// Parçaların birlikte oluşturduğu ağaç / The tree that the fragments make together
struct Forest {
    /// Bir düğümün son hâli ve çocuklarının durduğu düğüm
    /// A node as it ends up and the node that holds its children
    struct Resolved {
        var node: NewNode
        var children: NodeRef?
    }

    private enum Placement {
        /// Bağlı klasörün içeriği bu yolun altında / The linked contents go under this path
        case contents(NodeRef)
        /// İçerik başka yolda sayıldı / The contents are counted under another path
        case elsewhere
    }

    /// Parça numarasıyla dizinlenir / Indexed by the number of the fragment
    private var fragments: [Fragment?]
    private var grafts: [NodeRef: Int] = [:]
    private var visits: [NodeRef: LinkVisit] = [:]
    private var contents: [FileID: NodeRef] = [:]
    private var placements: [NodeRef: Placement] = [:]

    init(_ list: [Fragment]) {
        fragments = Array(repeating: nil, count: (list.map(\.id).max() ?? 0) + 1)
        for fragment in list {
            fragments[fragment.id] = fragment
            if let target = fragment.target {
                grafts[target] = fragment.id
            }
            for visit in fragment.linkVisits {
                visits[NodeRef(fragment: fragment.id, index: visit.node)] = visit
            }
            for (folder, node) in fragment.linkedContents {
                contents[folder] = NodeRef(fragment: fragment.id, index: node)
            }
        }
    }

    var rootPath: String { fragments[0]!.builder.rootPath }
    var nodeCount: Int { fragments.reduce(0) { $0 + ($1?.builder.count ?? 0) } }
    var nameCount: Int { fragments.reduce(0) { $0 + ($1?.builder.nameStoreCount ?? 0) } }
    var cloneCount: Int { fragments.reduce(0) { $0 + ($1?.builder.cloneCount ?? 0) } }

    func name(of ref: NodeRef) -> ArraySlice<UInt8> {
        fragments[ref.fragment]!.builder.nameBytes(of: ref.index)
    }

    func newNode(at ref: NodeRef) -> NewNode {
        fragments[ref.fragment]!.builder.newNode(at: ref.index)
    }

    func flags(of ref: NodeRef) -> NodeFlags {
        resolve(ref).node.flags
    }

    func children(of ref: NodeRef) -> [NodeRef] {
        fragments[ref.fragment]!.builder.children(of: ref.index).map {
            NodeRef(fragment: ref.fragment, index: $0)
        }
    }

    /// Kökün altında verilen adlarla ulaşılan düğüm / The node the names lead to from the root
    mutating func node(at path: [[UInt8]]) -> NodeRef? {
        var current = NodeRef(fragment: 0, index: 0)
        for component in path {
            guard let folder = resolve(current).children,
                let child = children(of: folder).first(where: {
                    name(of: $0).elementsEqual(component)
                })
            else {
                return nil
            }
            current = child
        }
        return current
    }

    func resolve(_ ref: NodeRef) -> Resolved {
        var node = newNode(at: ref)
        var last = ref
        let graft = grafts[ref].map { NodeRef(fragment: $0, index: 0) }
        let isLinked = node.flags.contains(.directory) && node.flags.contains(.hardLink)
        if isLinked, case .elsewhere = placements[ref] {
            // Listelemede görüldüğü hâline döner / Back to how the listing saw it
            if visits[ref] != nil {
                node.flags.subtract([.permissionDenied, .privacyDenied, .readFailed])
                node.flags.subtract([.notLocal, .mountPoint])
                node.sizes = NodeSizes(allocated: 0, logical: 0)
            }
            node.flags.insert(.countedElsewhere)
            return Resolved(node: node, children: nil)
        }
        if let graft {
            let other = newNode(at: graft)
            node.flags.formUnion(other.flags)
            node.sizes.allocated = saturatingSum(node.sizes.allocated, other.sizes.allocated)
            node.device = other.device
            node.inode = other.inode
            node.modificationTime = other.modificationTime
            last = graft
        }
        if case .contents(let content) = placements[ref] {
            // Yalnızca okumanın bulduğu geçer: paket gibi bayraklar yolun kendi adından gelir,
            // içeriği hangi yolun listelediğinden değil
            // Only what reading found passes over: flags such as package come from the name of
            // the path itself, not from which path happened to list the contents
            node.flags.formUnion(
                newNode(at: content).flags.intersection(NodeFlags.unreadable.union(.notLocal)))
            last = content
        }
        return Resolved(node: node, children: node.flags.contains(.directory) ? last : nil)
    }

    /// Sabit bağlı klasörün içeriği, ad sırasında derinlik öncelikli gezmede ilk gelen ve
    /// açılabilen yolun altına konur; öteki yollar `countedElsewhere` olur. İşçilerin hangi
    /// sırayla okuduğu sonucu değiştirmez.
    ///
    /// The contents of a linked folder go under the path that comes first in a depth first walk
    /// in name order and could be opened; the other paths become `countedElsewhere`. The order in
    /// which the workers read does not change the result.
    mutating func placeLinkedContents(isCancelled: () -> Bool) throws(ScanError) {
        guard !visits.isEmpty else {
            return
        }
        var placed: Set<FileID> = []
        var pending = [NodeRef(fragment: 0, index: 0)]
        var seen = 0
        while let ref = pending.popLast() {
            seen += 1
            if seen & 0x3FF == 0, isCancelled() {
                throw .cancelled
            }
            let node = newNode(at: ref)
            if node.flags.contains(.directory), node.flags.contains(.hardLink) {
                // Ziyaret düğümün kendisinde ya da ona eklenen parçanın kökündedir
                // The visit is on the node itself or on the root of what is grafted onto it
                let visit =
                    visits[ref] ?? grafts[ref].flatMap { visits[NodeRef(fragment: $0, index: 0)] }
                if let visit {
                    if placed.contains(visit.folder) {
                        placements[ref] = .elsewhere
                        continue
                    }
                    if visit.opened, let content = contents[visit.folder] {
                        placed.insert(visit.folder)
                        placements[ref] = .contents(content)
                    }
                }
            }
            guard let folder = resolve(ref).children else {
                continue
            }
            // Sondan alınır, bu yüzden tersten / Taken from the end, hence in reverse
            pending.append(
                contentsOf: children(of: folder).sorted {
                    name(of: $1).lexicographicallyPrecedes(name(of: $0))
                })
        }
    }
}
