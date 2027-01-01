import AdminScan
import Foundation
import ScanCore

/// Kayıtları dilimlere doldurur ve dolan dilimi verir. Kayıt bölünmez.
/// Fills chunks with records and hands out each full one. A record is not split.
package struct AnswerChunks {
    package typealias Send = (Data) throws -> Void

    private let scan: UInt64
    private let limit: Int
    private var sequence: UInt32 = 0
    private var chunk = MessageWriter()

    package init(scan: UInt64, limit: Int = AdminScanFormat.maximumChunkSize) {
        self.scan = scan
        self.limit = limit
        chunk.reserve(limit)
        startChunk()
    }

    /// Açılmayan klasör / A folder that was not opened
    package mutating func add(
        folder index: UInt32, outcome: FolderOutcome, send: Send
    ) throws {
        try addFolder(index, outcome, flags: [], allocated: 0, items: 0, send: send)
    }

    /// Okunan klasör ve altındaki her şey; okunan sınırdan ne kadar yediğini verir
    /// A folder that was read, with all that is below it; gives how much of the limit it took
    package mutating func add(
        folder index: UInt32, tree: ScanTree, send: Send
    ) throws -> Int {
        let root = tree.listedNode(at: 0)
        try addFolder(
            index, .read, flags: root.flags.intersection(NodeFlags.unreadable.union(.notLocal)),
            allocated: root.sizes.allocated, items: UInt32(tree.nodeCount - 1), send: send)
        var size = 0
        for item in 1..<UInt32(max(tree.nodeCount, 1)) {
            let name = tree.bytes(of: NodeID(index: item))
            try makeRoom(MessageWriter.itemSize + name.count, send: send)
            let parent = tree.parent(of: NodeID(index: item))?.index ?? 0
            chunk.addItem(tree.listedNode(at: item), name: name, parent: parent)
            size += TreeScanner.readSize(nameLength: name.count)
        }
        return size
    }

    package mutating func end(_ ending: AnswerEnding, code: Int32, send: Send) throws {
        try makeRoom(6, send: send)
        chunk.add(RecordKind.end.rawValue)
        chunk.add(ending.rawValue)
        chunk.add(code)
        try flush(send)
    }

    private mutating func addFolder(
        _ index: UInt32, _ outcome: FolderOutcome, flags: NodeFlags, allocated: UInt64,
        items: UInt32, send: Send
    ) throws {
        try makeRoom(22, send: send)
        chunk.add(RecordKind.folder.rawValue)
        chunk.add(index)
        chunk.add(outcome.rawValue)
        chunk.add(flags.rawValue)
        chunk.add(allocated)
        chunk.add(items)
    }

    private mutating func makeRoom(_ size: Int, send: Send) throws {
        if chunk.bytes.count + size > limit {
            try flush(send)
        }
    }

    private mutating func flush(_ send: Send) throws {
        let data = Data(chunk.bytes)
        sequence += 1
        startChunk()
        try send(data)
    }

    private mutating func startChunk() {
        chunk.removeAll()
        chunk.add(AdminScanFormat.version)
        chunk.add(scan)
        chunk.add(sequence)
    }
}
