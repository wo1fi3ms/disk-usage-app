import ScanCore

/// Yazılacak boyutun ne kadar bilindiği; listedeki "en az" ve "—" ile aynı kural.
/// How well a size to be written is known; the same rule as "at least" and "—" in the list.
public enum SizeMark: Hashable, Sendable {
    case exact
    /// Boyut bir alt sınırdır / The size is a lower bound
    case atLeast
    /// Hiçbir şey sayılamadı; sayı yazılmaz / Nothing was counted; no number is written
    case unknown

    public init(of node: NodeID, in tree: some TreeReading) {
        let flags = tree.flags(of: node)
        let isOtherVolume = flags.contains(.mountPoint) && !flags.contains(.otherSystemData)
        if tree.sizes(of: node).allocated == 0,
            flags.contains(.sizeIsLowerBound) || isOtherVolume
        {
            self = .unknown
        } else {
            self = flags.contains(.sizeIsLowerBound) ? .atLeast : .exact
        }
    }

    /// Bir klasörün tek tek çizilmeyen öğelerinin toplamı. Eksik boyut yukarı doğru işaretlendiği
    /// için yalnızca işaretli klasörün çocuklarına bakılır.
    ///
    /// The total of the items of a folder that are not drawn one by one. A missing size is marked
    /// upwards, so only the children of a marked folder are looked at.
    public init(
        restOf folder: NodeID, drawn: Set<NodeID>, size: UInt64, in tree: some TreeReading
    ) {
        let isPartial =
            tree.flags(of: folder).contains(.sizeIsLowerBound)
            && tree.children(of: folder).contains {
                tree.flags(of: $0).contains(.sizeIsLowerBound) && !drawn.contains($0)
            }
        self = !isPartial ? .exact : size == 0 ? .unknown : .atLeast
    }
}
