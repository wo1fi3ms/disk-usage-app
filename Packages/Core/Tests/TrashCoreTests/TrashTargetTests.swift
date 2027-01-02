import Foundation
import ScanCore
import Testing

@testable import TrashCore

/// Kök, `folder`, `folder/item` ve `folder/item/below`; bayraklar testten gelir
/// The root, `folder`, `folder/item` and `folder/item/below`; the flags come from the test
private struct FlaggedTree: TreeReading {
    static let names = ["root", "folder", "item", "below"]
    var marks: [Int: NodeFlags] = [:]
    let rootPath = "/fixture"
    var root: NodeID { node(0) }

    func node(_ depth: Int) -> NodeID { NodeID(index: UInt32(depth)) }
    private func depth(_ node: NodeID) -> Int { (0..<4).first { self.node($0) == node }! }

    func parent(of node: NodeID) -> NodeID? {
        depth(node) == 0 ? nil : self.node(depth(node) - 1)
    }
    func children(of node: NodeID) -> [NodeID] {
        depth(node) == 3 ? [] : [self.node(depth(node) + 1)]
    }
    func name(of node: NodeID) -> String { Self.names[depth(node)] }
    func sizes(of node: NodeID) -> NodeSizes { NodeSizes(allocated: 0, logical: 0) }
    func flags(of node: NodeID) -> NodeFlags { marks[depth(node), default: []].union(.directory) }
    func identity(of node: NodeID) -> NodeIdentity {
        NodeIdentity(
            device: 1, inode: UInt64(depth(node)),
            modificationTime: FileTime(nanosecondsSince1970: 0),
            kind: .folder, dataLength: 0)
    }
    func volumeID(of node: NodeID) -> UUID? { nil }
}

/// `item` düğümünün, bir düğümü işaretli ağaçtaki engeli
/// The block of the node `item` in a tree with one marked node
private func block(_ depth: Int, _ flags: NodeFlags) -> BlockReason? {
    let tree = FlaggedTree(marks: [depth: flags])
    return TrashTarget(tree.node(2), in: tree).scanBlock
}

@Test func whatTheScanMarkedIsNeverOffered() {
    #expect(block(2, []) == nil)
    #expect(block(2, .mountPoint) == .mountPoint)
    #expect(block(2, [.mountPoint, .otherSystemData]) == .otherSystemData)
    #expect(block(2, .firmlink) == .firmlink)
    #expect(block(2, .countedElsewhere) == .firmlink)
    #expect(block(2, [.countedElsewhere, .hardLink]) == .linkedFolder)
    #expect(block(2, .hardLink) == .linkedFolder)
    #expect(block(2, .readByHelper) == .readByHelper)
    // Paketin kendisi taşınabilir / A package itself can be moved
    #expect(block(2, .package) == nil)
    let tree = FlaggedTree()
    #expect(TrashTarget(tree.root, in: tree).scanBlock == .scannedLocation)
}

@Test func whatIsAboveTheItemCountsAtAnyLevel() {
    for depth in [0, 1] {
        #expect(block(depth, [.mountPoint, .otherSystemData]) == .otherSystemData)
        #expect(block(depth, .package) == .insidePackage)
        #expect(block(depth, .readByHelper) == .readByHelper)
    }
}

@Test func whatIsBelowTheItemCountsToo() {
    #expect(block(3, .mountPoint) == .containsMountPoint("below"))
    #expect(block(3, [.mountPoint, .otherSystemData]) == .containsMountPoint("below"))
    #expect(block(3, .firmlink) == .containsProtectedFolder("below"))
    #expect(block(3, .countedElsewhere) == .containsProtectedFolder("below"))
    #expect(block(3, .hardLink) == .containsLinkedFolder("below"))
    #expect(block(3, .readByHelper) == .containsItemsReadByHelper("below"))
    #expect(block(3, .package) == nil)
}
