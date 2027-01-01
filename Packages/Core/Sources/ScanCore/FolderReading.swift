/// Çağıranın kendisinin açıp denetlediği tek bir klasörün okunması: kira yoktur, kurallar
/// taramanınkidir. Uygulama hedefi bunu çağıramaz (`package`); uygulama yalnızca kirayla okur.
///
/// Taramadan iki farkı vardır. Firmlink'lere girilmez ve paketler işaretlenmez: ikisini de sonucu
/// kendi ağacına ekleyen taraf bilir (`ScanTree.adding`).
///
/// The reading of one folder that the caller has opened and checked itself: there is no lease and
/// the rules are those of a scan. The app target cannot call this (`package`); the app reads with
/// a lease only.
///
/// Two things differ from a scan. Firmlinks are not entered and packages are not marked: the side
/// that adds the result to its own tree knows about both (`ScanTree.adding`).
package struct FolderReading: Sendable {
    private let run: ScanRun

    /// Hemen döner. `descriptor` artık okumanındır ve son işçi çıkınca kapanır.
    /// Returns at once. `descriptor` now belongs to the reading and is closed when the last
    /// worker has left.
    package init(
        ofOpenFolder descriptor: Int32, scanner: TreeScanner
    ) throws(ScanError) {
        run = try scanner.run(
            .folder(DirectoryHandle(descriptor)), details: .none, meter: nil)
    }

    /// Çağıran iş parçacığını engeller; iptal edilince `.cancelled` atar
    /// Blocks the calling thread; throws `.cancelled` once cancelled
    package func tree() throws(ScanError) -> ScanTree {
        try run.completion.wait().get().tree
    }

    /// Hiçbir şeyi beklemez / Waits for nothing
    package func cancel() {
        run.cancel()
    }
}

extension ScanTree {
    /// Düğüm sayısı; düğümler düzey düzey dizilidir, kök 0'dır ve üst düğümlerin sırası hiç
    /// azalmaz.
    /// The number of nodes; they are laid out level by level, the root is 0 and the order of the
    /// parents never goes down.
    package var nodeCount: Int { nodes.count }

    /// Kökün altındaki düzey sayısı / The number of levels below the root
    package var depth: Int {
        var levels = LevelCounter()
        for index in nodes.indices.dropFirst() {
            levels.add(index, parent: Int(nodes[index].parent))
        }
        return levels.count
    }

    /// Düğümün listelemede görülen hâli: toplamlar ve bir kez sayma geri alınmış olarak. Başka bir
    /// ağaca eklenince ikisi de yeniden yapılır.
    /// The node as the listing saw it, with the totals and the counting once undone. Both are done
    /// again when it is added to another tree.
    package func listedNode(at index: UInt32) -> NewNode {
        let entry = nodes[Int(index)]
        var node = NewNode(
            sizes: NodeSizes(allocated: entry.allocatedSize, logical: entry.logicalSize),
            flags: NodeFlags(rawValue: entry.flags), device: devices[Int(entry.volumeIndex)],
            inode: entry.inode,
            modificationTime: FileTime(nanosecondsSince1970: entry.modificationTime))
        guard node.flags.contains(.directory) else {
            node.flags.subtract([.countedElsewhere, .countedAsCopy])
            if node.flags.contains(.mayShareBlocks),
                let found = sortedPosition(
                    of: index, count: cloneNodes.count, at: { cloneNodes[$0] })
            {
                node.cloneID = cloneIDs[found]
            }
            return node
        }
        node.flags.remove(.sizeIsLowerBound)
        // Klasörün kendi blokları (exFAT ve FAT) / The folder's own blocks (exFAT and FAT)
        var below: UInt64 = 0
        for child in entry.firstChild..<entry.firstChild + entry.childCount {
            let child = nodes[Int(child)]
            if !NodeFlags(rawValue: child.flags).contains(.countedElsewhere) {
                below = saturatingSum(below, child.allocatedSize)
            }
        }
        node.sizes = NodeSizes(
            allocated: entry.allocatedSize - min(below, entry.allocatedSize), logical: 0)
        return node
    }
}

/// Düzey düzey dizilmiş düğümlerin derinliğini, derinlik saklamadan sayar: üst düğüm içinde
/// bulunulan düzeydeyse yeni bir düzey başlar.
/// Counts the depth of nodes laid out level by level without storing depths: a new level starts
/// when the parent is in the current one.
struct LevelCounter {
    private(set) var count = 0
    private var start = 0

    mutating func add(_ index: Int, parent: Int) {
        if parent >= start {
            count += 1
            start = index
        }
    }
}
