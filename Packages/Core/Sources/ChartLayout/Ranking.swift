import ScanCore

/// Bir klasörün en büyük `count` çocuğu, bütün çocukları sıralamadan. `count` boyutunda bir
/// yığın tutulur; tepesinde o ana kadarki en küçük aday durur. Ad, boyutu en küçük adayınkinden
/// küçük olmayan her çocuk için okunur; kimlik yalnızca adlar da aynıysa.
///
/// The `count` largest children of a folder without sorting all of them. A heap of `count`
/// entries keeps the smallest candidate on top. A name is read for every child at least as large
/// as that candidate, so for all of them when sizes are equal; an identity only for equal names.
struct Ranking {
    private struct Entry {
        let node: NodeID
        let size: UInt64
        let name: String
        let position: Int

        /// Boyut, sonra UTF-8 bayt sırasıyla ad; son ikisi yalnızca adlar aynıysa
        /// Size, then name by UTF-8 bytes; the last two only matter for identical names
        func precedes(_ other: Entry, in tree: some TreeReading) -> Bool {
            if size != other.size {
                return size > other.size
            }
            var left = name.utf8.makeIterator()
            var right = other.name.utf8.makeIterator()
            while true {
                switch (left.next(), right.next()) {
                case (let first?, let second?):
                    if first != second {
                        return first < second
                    }
                case (nil, _?):
                    return true
                case (_?, nil):
                    return false
                case (nil, nil):
                    let inode = tree.identity(of: node).inode
                    let otherInode = tree.identity(of: other.node).inode
                    return inode != otherInode ? inode < otherInode : position < other.position
                }
            }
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
            let entry = Entry(node: node, size: size, name: tree.name(of: node), position: position)
            if !isFull {
                heap.append(entry)
                Self.siftUp(&heap, in: tree)
            } else if entry.precedes(heap[0], in: tree) {
                heap[0] = entry
                Self.siftDown(&heap, in: tree)
            }
        }
        items = heap.sorted { $0.precedes($1, in: tree) }.map {
            SizedItem(node: $0.node, size: $0.size)
        }
        childCount = children.count
        nonEmptyCount = nonEmpty
        self.total = total
    }

    private static func siftUp(_ heap: inout [Entry], in tree: some TreeReading) {
        var index = heap.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            guard heap[parent].precedes(heap[index], in: tree) else {
                return
            }
            heap.swapAt(parent, index)
            index = parent
        }
    }

    private static func siftDown(_ heap: inout [Entry], in tree: some TreeReading) {
        var index = 0
        while true {
            var last = index
            for child in [2 * index + 1, 2 * index + 2] where child < heap.count {
                if heap[last].precedes(heap[child], in: tree) {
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
