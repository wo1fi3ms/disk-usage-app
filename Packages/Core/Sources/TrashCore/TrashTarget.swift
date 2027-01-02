import Foundation
import ScanCore

/// Ağaçtan alınan, taşıma sırasında ağaca yeniden bakmayı gerektirmeyen bilgiler
/// What is taken from the tree, so that the move does not have to look at it again
struct TrashTarget: Sendable {
    let node: NodeID
    let rootPath: String
    let path: String
    let identity: NodeIdentity
    let parentIdentity: NodeIdentity?
    /// Taranan birim; öğeye yalnızca onda bakılır ve dokunulur
    /// The scanned volume; the item is looked at and touched on that one only
    var volumeID: UUID?
    /// Ağacın bayraklarından gelen engel / A block that follows from the flags in the tree
    let scanBlock: BlockReason?

    init(_ node: NodeID, in tree: any TreeReading) {
        self.node = node
        rootPath = tree.rootPath
        path = tree.path(of: node)
        identity = tree.identity(of: node)
        volumeID = tree.volumeID(of: node)
        // Üst klasörden köke / From the parent to the root
        var enclosing: [NodeID] = []
        while let parent = tree.parent(of: enclosing.last ?? node) {
            enclosing.append(parent)
        }
        parentIdentity = enclosing.first.map(tree.identity(of:))
        scanBlock =
            Self.block(from: tree.flags(of: node), isRoot: enclosing.isEmpty)
            ?? Self.block(fromEnclosing: enclosing.map(tree.flags(of:)))
            ?? Self.blockBelow(node, in: tree)
    }

    /// Bağlama noktası ve firmlink hedefi hiçbir zaman önerilmez
    /// Mount points and the targets of firmlinks are never offered
    private static func block(from flags: NodeFlags, isRoot: Bool) -> BlockReason? {
        if flags.contains(.otherSystemData) {
            return .otherSystemData
        }
        if flags.contains(.mountPoint) {
            return .mountPoint
        }
        let isFirmlinkTarget =
            flags.isSuperset(of: [.directory, .countedElsewhere]) && !flags.contains(.hardLink)
        if flags.contains(.firmlink) || isFirmlinkTarget {
            return .firmlink
        }
        if flags.isSuperset(of: [.directory, .hardLink]) {
            return .linkedFolder
        }
        if flags.contains(.readByHelper) {
            return .readByHelper
        }
        return isRoot ? .scannedLocation : nil
    }

    private static func block(fromEnclosing flags: [NodeFlags]) -> BlockReason? {
        if flags.contains(where: { $0.contains(.otherSystemData) }) {
            return .otherSystemData
        }
        if flags.contains(where: { $0.contains(.readByHelper) }) {
            return .readByHelper
        }
        return flags.contains { $0.contains(.package) } ? .insidePackage : nil
    }

    private static func blockBelow(_ node: NodeID, in tree: any TreeReading) -> BlockReason? {
        var pending = tree.children(of: node).map { (node: $0, path: "") }
        while let (current, folder) = pending.popLast() {
            let flags = tree.flags(of: current)
            guard !flags.isDisjoint(with: [.directory, .readByHelper]) else {
                continue
            }
            let name = tree.name(of: current)
            let path = folder.isEmpty ? name : folder + "/" + name
            switch block(from: flags, isRoot: false) {
            case .mountPoint, .otherSystemData: return .containsMountPoint(path)
            case .firmlink: return .containsProtectedFolder(path)
            case .linkedFolder: return .containsLinkedFolder(path)
            case .readByHelper: return .containsItemsReadByHelper(path)
            default: break
            }
            pending += tree.children(of: current).map { (node: $0, path: path) }
        }
        return nil
    }
}
