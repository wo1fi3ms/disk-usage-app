import ScanCore
import TrashCore

/// Öğeleri çıkarılmış hâlini verebilen ağaç. Liste, taşımadan sonra bunun verdiği ağacı okur.
/// A tree that can give itself without some items. After a move the list reads what it gives.
public protocol RemovableTree: TreeReading {
    /// Düğüm hâlâ ağaçta mı / Whether the node is still in the tree
    func contains(_ node: NodeID) -> Bool
    func removing(_ nodes: [NodeID]) -> any RemovableTree
}

extension TreeOverlay: RemovableTree {
    public func removing(_ nodes: [NodeID]) -> any RemovableTree {
        var overlay = self
        overlay.remove(nodes)
        return overlay
    }
}

extension ScanTree: RemovableTree {
    public func contains(_ node: NodeID) -> Bool { true }

    public func removing(_ nodes: [NodeID]) -> any RemovableTree {
        TreeOverlay(self).removing(nodes)
    }
}

extension TreeReading {
    /// Düğümün üstlerinden biri bu kümede mi / Whether a folder above the node is in the set
    func isEnclosed(_ node: NodeID, in folders: Set<NodeID>) -> Bool {
        var current = node
        while let parent = parent(of: current) {
            if folders.contains(parent) {
                return true
            }
            current = parent
        }
        return false
    }
}
