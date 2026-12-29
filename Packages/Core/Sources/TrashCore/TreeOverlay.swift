import Foundation
import ScanCore

/// Taşınan öğeler çıkarılmış olarak bir `ScanTree`. Ağaca dokunmaz: çıkarılan düğümleri ve
/// değişen boyut ve bayrakları ayrıca tutar. Kimlikler ve yollar ağaçtaki gibidir.
///
/// Çıkarılan sayılan bir sabit bağın ya da kopyanın boyutu, yol sırasında kalan ilk bağa ya da
/// kopyaya geçer. Böylece toplamlar, Çöp Sepeti'ni kapsamayan yeni bir taramanınkine eşit olur.
///
/// A `ScanTree` without the items that were moved. It leaves the tree alone and keeps the removed
/// nodes and the changed sizes and flags itself. Identities and paths are those of the tree.
///
/// The size of a removed counted hard link or copy passes to the first link or copy that remains
/// in path order, so the totals equal those of a new scan that does not cover the Trash.
public struct TreeOverlay: TreeReading {
    /// Taranan ağaç; `freedSpaceLowerBound` bunu ister
    /// The scanned tree, which `freedSpaceLowerBound` asks for
    public let base: ScanTree
    /// Çıkarılan alt ağaçların tepeleri / The tops of the removed subtrees
    private var removed: Set<NodeID> = []
    private var changedSizes: [NodeID: NodeSizes] = [:]
    private var changedFlags: [NodeID: NodeFlags] = [:]

    public init(_ base: ScanTree) {
        self.base = base
    }

    /// Düğümleri altlarıyla birlikte çıkarır. Kök ve zaten çıkarılmış olanlar atlanır.
    /// Removes nodes with what is below them. The root and what is already gone are skipped.
    public mutating func remove(_ nodes: [NodeID]) {
        var outdated: Set<NodeID> = []
        var groups: Set<Int> = []
        for node in nodes where node != base.root && contains(node) {
            groups.formUnion(countGroups(in: node))
            removed.insert(node)
            outdated.formUnion(enclosing(node))
        }
        for group in groups {
            outdated.formUnion(recount(group))
        }
        // En derindeki klasör önce; üsttekiler onun yeni toplamını kullanır
        // The deepest folder first; those above use its new total
        let folders = outdated.filter(contains).map { (node: $0, depth: enclosing($0).count) }
        for folder in folders.sorted(by: { $0.depth > $1.depth }) {
            update(folder.node)
        }
    }

    /// Düğüm hâlâ ağaçta mı / Whether the node is still in the tree
    public func contains(_ node: NodeID) -> Bool {
        guard !removed.isEmpty else {
            return true
        }
        var current = node
        while !removed.contains(current) {
            guard let parent = base.parent(of: current) else {
                return true
            }
            current = parent
        }
        return false
    }

    // MARK: TreeReading

    public var rootPath: String { base.rootPath }
    public var root: NodeID { base.root }

    public func parent(of node: NodeID) -> NodeID? {
        base.parent(of: node)
    }

    public func children(of node: NodeID) -> [NodeID] {
        let children = base.children(of: node)
        return removed.isEmpty ? children : children.filter { !removed.contains($0) }
    }

    public func name(of node: NodeID) -> String {
        base.name(of: node)
    }

    public func sizes(of node: NodeID) -> NodeSizes {
        changedSizes[node] ?? base.sizes(of: node)
    }

    public func flags(of node: NodeID) -> NodeFlags {
        changedFlags[node] ?? base.flags(of: node)
    }

    public func identity(of node: NodeID) -> NodeIdentity {
        base.identity(of: node)
    }

    public func volumeID(of node: NodeID) -> UUID? {
        base.volumeID(of: node)
    }

    // MARK: Hesap / Calculation

    /// Üst klasörden köke / From the parent to the root
    private func enclosing(_ node: NodeID) -> [NodeID] {
        var result: [NodeID] = []
        while let parent = base.parent(of: result.last ?? node) {
            result.append(parent)
        }
        return result
    }

    /// Alttaki adlar çıkınca sayımı değişebilecek gruplar: sayılan ad ya da öteki bağı olan
    /// bir kopyanın temsilcisi gidiyorsa. Sayılmayan bir kopyanın gitmesi ötekileri değiştirmez.
    /// The groups whose count can change when the names below leave: the counted name goes, or
    /// the name that stands for a copy with other links. A copy that was not counted leaves
    /// the others as they are.
    private func countGroups(in node: NodeID) -> Set<Int> {
        var result: Set<Int> = []
        var pending = [node]
        while let current = pending.popLast() {
            let flags = flags(of: current)
            if !flags.contains(.directory), !flags.isDisjoint(with: [.hardLink, .mayShareBlocks]),
                !flags.contains(.countedElsewhere)
                    || flags.isSuperset(of: [.countedAsCopy, .hardLink]),
                let group = base.countGroup(of: current)
            {
                result.insert(group)
            }
            pending += children(of: current)
        }
        return result
    }

    /// Grubu kalan adlarıyla yeni bir tarama gibi sayar; boyutu değişenlerin üstündeki klasörleri
    /// verir.
    /// Counts the group as a new scan would with the names that are left; gives the folders above
    /// those whose size changed.
    private mutating func recount(_ group: Int) -> Set<NodeID> {
        let left = base.members(ofCountGroup: group).filter(contains)
        // Her dosyanın kalan ilk adı ve hepsinin ilki / The first name left of each file, of all
        var first: [UInt64: NodeID] = [:]
        var counted: NodeID?
        for node in left {
            let inode = base.identity(of: node).inode
            if first[inode].map({ base.precedes(node, $0) }) ?? true {
                first[inode] = node
            }
            if counted.map({ base.precedes(node, $0) }) ?? true {
                counted = node
            }
        }
        guard let counted else {
            return []
        }
        let countedInode = base.identity(of: counted).inode
        var outdated: Set<NodeID> = []
        for node in left {
            var flags = base.flags(of: node).subtracting([.countedElsewhere, .countedAsCopy])
            var size = base.storedSizes(of: node)
            if node != counted {
                let inode = base.identity(of: node).inode
                flags.insert(.countedElsewhere)
                // Bağı olmayan dosya iki adla görüldüyse ikisi de kopyadır, taramadaki gibi
                // A file without links seen under two names is a copy at both, as in the scan
                if inode != countedInode, first[inode] == node || !flags.contains(.hardLink) {
                    flags.insert(.countedAsCopy)
                }
                size = NodeSizes(allocated: 0, logical: 0)
            }
            if size != sizes(of: node) {
                outdated.formUnion(enclosing(node))
                changedSizes[node] = size
            }
            if flags != self.flags(of: node) {
                changedFlags[node] = flags
            }
        }
        return outdated
    }

    /// Klasörün toplamını ve "en az" işaretini kalan çocuklarından yeniden hesaplar.
    /// Works out the total of a folder and its "at least" mark again from what remains in it.
    private mutating func update(_ folder: NodeID) {
        let scanned = base.children(of: folder)
        let own = base.sizes(of: folder)
        // Klasörün kendi blokları (exFAT ve FAT) / The folder's own blocks (exFAT and FAT)
        let below = total(scanned.map(base.sizes(of:)))
        let left = children(of: folder)
        changedSizes[folder] = total(
            [
                NodeSizes(
                    allocated: own.allocated - min(below.allocated, own.allocated),
                    logical: own.logical - min(below.logical, own.logical))
            ] + left.map(sizes(of:)))

        var flags = base.flags(of: folder)
        let isIncompleteItself =
            !flags.isDisjoint(with: NodeFlags.unreadable.union(.notLocal))
            || (flags.contains(.sizeIsLowerBound)
                && !scanned.contains { base.flags(of: $0).contains(.sizeIsLowerBound) })
        flags.remove(.sizeIsLowerBound)
        if isIncompleteItself
            || left.contains(where: { self.flags(of: $0).contains(.sizeIsLowerBound) })
        {
            flags.insert(.sizeIsLowerBound)
        }
        changedFlags[folder] = flags
    }

    private func total(_ sizes: [NodeSizes]) -> NodeSizes {
        sizes.reduce(into: NodeSizes(allocated: 0, logical: 0)) { sum, size in
            let allocated = sum.allocated.addingReportingOverflow(size.allocated)
            let logical = sum.logical.addingReportingOverflow(size.logical)
            sum.allocated = allocated.overflow ? .max : allocated.partialValue
            sum.logical = logical.overflow ? .max : logical.partialValue
        }
    }
}
