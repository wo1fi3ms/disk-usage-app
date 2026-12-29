import Foundation
import ScanCore

/// Taşınan öğeler çıkarılmış olarak bir `ScanTree`. Ağaca dokunmaz: çıkarılan düğümleri ve
/// değişen boyut ve bayrakları ayrıca tutar. Kimlikler ve yollar ağaçtaki gibidir.
///
/// Çıkarılan sayılan bir sabit bağın boyutu kalan ilk bağa geçer. Böylece toplamlar, Çöp
/// Sepeti'ni kapsamayan yeni bir taramanınkine eşit olur.
///
/// A `ScanTree` without the items that were moved. It leaves the tree alone and keeps the removed
/// nodes and the changed sizes and flags itself. Identities and paths are those of the tree.
///
/// The size of a removed counted hard link passes to the first link that remains, so the totals
/// equal those of a new scan that does not cover the Trash.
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
        for node in nodes where node != base.root && contains(node) {
            let links = countedLinks(in: node)
            removed.insert(node)
            outdated.formUnion(enclosing(node))
            for link in links {
                guard let group = base.hardLinkGroup(of: link),
                    let next = group.links.first(where: contains)
                else {
                    continue
                }
                changedSizes[next] = group.sizes
                changedFlags[next] = flags(of: next).subtracting(.countedElsewhere)
                outdated.formUnion(enclosing(next))
            }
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

    /// Altta boyutu burada sayılan sabit bağlar / The hard links below that are counted here
    private func countedLinks(in node: NodeID) -> [NodeID] {
        var result: [NodeID] = []
        var pending = [node]
        while let current = pending.popLast() {
            let flags = flags(of: current)
            if flags.contains(.hardLink), !flags.contains(.directory),
                !flags.contains(.countedElsewhere)
            {
                result.append(current)
            }
            pending += children(of: current)
        }
        return result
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
