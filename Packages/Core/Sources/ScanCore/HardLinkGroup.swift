/// Bir dosya sisteminde tek bir öğe / One item of a file system
struct FileID: Hashable, Sendable {
    let device: Int32
    let inode: UInt64
}

/// Bir dosyanın taramada görülen sabit bağları. İlki sayılır; ötekiler 0 görünür. Sayılan bağ
/// ağaçtan çıkarsa boyut kalan ilk bağa geçer.
///
/// The hard links of one file that the scan saw. The first is the counted one; the others show 0.
/// When the counted link leaves the tree, its sizes pass to the first that remains.
public struct HardLinkGroup: Sendable {
    /// Yol sırasında (ad ad, bayt olarak) / In path order (name by name, as bytes)
    public let links: [NodeID]
    /// Sayılan bağın boyutları / The sizes of the counted link
    public let sizes: NodeSizes
}
