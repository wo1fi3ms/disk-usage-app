import Foundation
import ScanCore

/// Uygulama ile yardımcı arasındaki iletilerin biçimi ve sınırları. Sayılar küçük uçludur, alanlar
/// art arda yazılır; doldurma baytı yoktur, yani yazanın belleğinden bir şey sızmaz.
///
/// İstek: sürüm (4), tarama numarası (8), klasör sayısı (4), sonra her klasör için aygıt (4), inode
/// (8), birim UUID'si (16, bilinmiyorsa sıfır), yol uzunluğu (2) ve yol.
/// Yanıt dilimi: sürüm (4), tarama numarası (8), sıra (4), sonra en az bir kayıt. Kayıt dilimler
/// arasında bölünmez.
///
/// The format and the limits of the messages between the app and the helper. Numbers are little
/// endian and fields follow one another; there are no padding bytes, so nothing of the writer's
/// memory leaks.
///
/// Request: version (4), scan number (8), folder count (4), then for each folder device (4), inode
/// (8), volume UUID (16, zero if unknown), path length (2) and the path.
/// Answer chunk: version (4), scan number (8), sequence (4), then at least one record. A record is
/// not split between chunks.
public enum AdminScanFormat {
    /// Biçim ya da çağrılar değişince artar; iki tarafınki aynı olmalıdır
    /// Rises when the format or the calls change; both sides need the same
    public static let version: UInt32 = 1

    /// Bir istekteki klasör sayısı / The folders in one request
    package static let maximumFolders = 20_000
    package static let maximumRequestSize = 4 << 20
    /// Bir yanıt diliminin baytı / The bytes of one answer chunk
    public static let maximumChunkSize = 1 << 20
    /// Bir yanıttaki bütün öğeler, `TreeScanner.readSize` ile: yaklaşık 14 milyon öğe
    /// All items of one answer, in `TreeScanner.readSize`: about 14 million items
    package static let maximumAnswerSize = 1 << 30
    package static let chunkHeaderSize = 16
}

/// Kaydın ilk baytı / The first byte of a record
package enum RecordKind: UInt8 {
    /// Sıra (4), sonuç (1), bayraklar (4), kendi blokları (8), öğe sayısı (4)
    /// Index (4), outcome (1), flags (4), own blocks (8), item count (4)
    case folder = 1
    /// Ad uzunluğu (2), bayraklar (4), üst öğe (4), aygıt (4), inode (8), değişiklik zamanı (8),
    /// ayrılmış boyut (8), uzunluk (8), klon kimliği (8), ad
    /// Name length (2), flags (4), parent (4), device (4), inode (8), modification time (8),
    /// allocated size (8), length (8), clone id (8), name
    case item = 2
    /// Sonuç (1), `errno` (4); yanıtın son kaydı / Outcome (1), `errno` (4); ends the answer
    case end = 3
}

/// İstenen bir klasöre ne olduğu / What became of a requested folder
package enum FolderOutcome: UInt8 {
    case read = 0
    /// `EACCES`
    case permissionDenied = 1
    /// `EPERM`: yardımcı gizlilik korumasını aşamadı / The helper did not get past privacy
    case privacyDenied = 2
    /// Artık orada değil, başka bir klasör ya da bağ / Gone, another folder or a link by now
    case changed = 3
    /// Yardımcının okumadığı klasör: ağ birimi, çok büyük ya da çok derin
    /// A folder the helper does not read: on a network volume, too large or too deep
    case leftOut = 4
}

package enum AnswerEnding: UInt8 {
    case complete = 0
    case notAuthorized = 1
    /// Süreç kuralları kurulmamış / The rules of the process are not in effect
    case notPrepared = 2
    case failed = 3
}

/// Yazar / Writes
package struct MessageWriter {
    package private(set) var bytes: [UInt8] = []

    package init() {}

    package mutating func reserve(_ count: Int) {
        bytes.reserveCapacity(count)
    }

    package mutating func add(_ value: some FixedWidthInteger) {
        withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }

    package mutating func add(_ value: some Collection<UInt8>) {
        bytes.append(contentsOf: value)
    }

    package mutating func add(_ volumeID: UUID?) {
        withUnsafeBytes(of: volumeID?.uuid ?? UUID_NULL) { bytes.append(contentsOf: $0) }
    }

    package mutating func removeAll() {
        bytes.removeAll(keepingCapacity: true)
    }
}

package struct EndOfMessage: Error {
    package init() {}
}

/// Sınırları denetleyerek okur / Reads, checking the bounds
package struct MessageReader {
    private var rest: UnsafeRawBufferPointer

    package init(_ bytes: UnsafeRawBufferPointer) {
        rest = bytes
    }

    package var isAtEnd: Bool { rest.isEmpty }

    package mutating func read<Value: FixedWidthInteger & BitwiseCopyable>(
        _ type: Value.Type = Value.self
    ) throws(EndOfMessage) -> Value {
        let value = try read(MemoryLayout<Value>.size).loadUnaligned(as: Value.self)
        return Value(littleEndian: value)
    }

    package mutating func readVolumeID() throws(EndOfMessage) -> UUID? {
        let id = UUID(uuid: try read(16).loadUnaligned(as: uuid_t.self))
        return id == UUID(uuid: UUID_NULL) ? nil : id
    }

    package mutating func read(_ count: Int) throws(EndOfMessage) -> UnsafeRawBufferPointer {
        guard count >= 0, count <= rest.count else {
            throw EndOfMessage()
        }
        defer { rest = UnsafeRawBufferPointer(rebasing: rest[count...]) }
        return UnsafeRawBufferPointer(rebasing: rest[..<count])
    }
}

extension MessageWriter {
    package mutating func addItem(
        _ node: NewNode, name: some Collection<UInt8>, parent: UInt32
    ) {
        add(RecordKind.item.rawValue)
        add(UInt16(name.count))
        add(node.flags.rawValue)
        add(parent)
        add(node.device)
        add(node.inode)
        add(node.modificationTime.nanosecondsSince1970)
        add(node.sizes.allocated)
        add(node.sizes.logical)
        add(node.cloneID)
        add(name)
    }

    /// Ad dışında / Without the name
    package static let itemSize = 55
}

extension MessageReader {
    /// Türü okunmuş bir öğe kaydı / An item record whose kind has been read
    package mutating func readItem() throws(EndOfMessage) -> (
        node: NewNode, name: UnsafeRawBufferPointer, parent: UInt32
    ) {
        let nameLength = Int(try read(UInt16.self))
        let flags = NodeFlags(rawValue: try read())
        let parent = try read(UInt32.self)
        let node = NewNode(
            sizes: NodeSizes(allocated: 0, logical: 0), flags: flags, device: try read(),
            inode: try read(), modificationTime: FileTime(nanosecondsSince1970: try read()),
            cloneID: 0)
        var complete = node
        complete.sizes = NodeSizes(allocated: try read(), logical: try read())
        complete.cloneID = try read()
        return (complete, try read(nameLength), parent)
    }
}
