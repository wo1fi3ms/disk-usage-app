import ScanCore

/// Bir klasörün en büyük `count` çocuğu, bütün çocukları sıralamadan. `count` boyutunda bir
/// yığın tutulur; tepesinde o ana kadarki en küçük aday durur. Ad yalnızca adaylar için okunur.
///
/// The `count` largest children of a folder without sorting all of them. A heap of `count`
/// entries keeps the smallest candidate on top. Names are read for candidates only.
struct Ranking {
    private struct Entry {
        let node: NodeID
        let size: UInt64
        let name: String
        let inode: UInt64
        let position: Int

        /// Boyut, sonra UTF-8 bayt sırasıyla ad; son ikisi yalnızca adlar aynıysa
        /// Size, then name by UTF-8 bytes; the last two only matter for identical names
        func precedes(_ other: Entry) -> Bool {
            if size != other.size {
                return size > other.size
            }
            if !name.utf8.elementsEqual(other.name.utf8) {
                return name.utf8.lexicographicallyPrecedes(other.name.utf8)
            }
            if inode != other.inode {
                return inode < other.inode
            }
            return position < other.position
        }
    }

    let items: [SizedItem]
    let childCount: Int
    let nonEmptyCount: Int
    let total: UInt64

    init(of folder: NodeID, in tree: some TreeReading, count: Int) {
        let children = tree.children(of: folder)
        var heap: [Entry] = []
        heap.reserveCapacity(min(count, children.count))
        var total: UInt64 = 0
        var nonEmpty = 0
        for (position, node) in children.enumerated() {
            let size = tree.sizes(of: node).allocated
            total = saturatingSum(total, size)
            nonEmpty += size > 0 ? 1 : 0
            let isFull = heap.count >= count
            if count <= 0 || (isFull && size < heap[0].size) {
                continue
            }
            let entry = Entry(
                node: node, size: size, name: tree.name(of: node),
                inode: tree.identity(of: node).inode, position: position)
            if !isFull {
                heap.append(entry)
                Self.siftUp(&heap)
            } else if entry.precedes(heap[0]) {
                heap[0] = entry
                Self.siftDown(&heap)
            }
        }
        items = heap.sorted { $0.precedes($1) }.map { SizedItem(node: $0.node, size: $0.size) }
        childCount = children.count
        nonEmptyCount = nonEmpty
        self.total = total
    }

    private static func siftUp(_ heap: inout [Entry]) {
        var index = heap.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            guard heap[parent].precedes(heap[index]) else {
                return
            }
            heap.swapAt(parent, index)
            index = parent
        }
    }

    private static func siftDown(_ heap: inout [Entry]) {
        var index = 0
        while true {
            var last = index
            for child in [2 * index + 1, 2 * index + 2] where child < heap.count {
                if heap[last].precedes(heap[child]) {
                    last = child
                }
            }
            guard last != index else {
                return
            }
            heap.swapAt(index, last)
            index = last
        }
    }
}
