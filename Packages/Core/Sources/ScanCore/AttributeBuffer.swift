import Darwin

/// `getattrlistbulk` çağrısından istenen öznitelikler / The attributes asked of `getattrlistbulk`
enum BulkAttributes {
    static let common =
        group(ATTR_CMN_RETURNED_ATTRS) | group(ATTR_CMN_NAME) | group(ATTR_CMN_ERROR)
        | group(ATTR_CMN_DEVID) | group(ATTR_CMN_OBJTYPE) | group(ATTR_CMN_MODTIME)
        | group(ATTR_CMN_FLAGS) | group(ATTR_CMN_FILEID)
    static let directory = group(ATTR_DIR_LINKCOUNT) | group(ATTR_DIR_MOUNTSTATUS)
    static let file =
        group(ATTR_FILE_LINKCOUNT) | group(ATTR_FILE_ALLOCSIZE) | group(ATTR_FILE_DATALENGTH)
    /// Klon kimliği kopyaların bir kez sayılması için / The clone id, to count copies once
    static let extended = group(ATTR_CMNEXT_CLONEID) | group(ATTR_CMNEXT_EXT_FLAGS)
    /// Yalnızca seçilen öğeler için; taramayı yavaşlatır
    /// Only for chosen items; it slows a scan down
    static let detail = group(ATTR_CMNEXT_PRIVATESIZE)
    /// Genişletilmiş ortak öznitelikleri açar / Enables the extended common attributes
    static let options = UInt64(FSOPT_ATTR_CMN_EXTENDED)

    static func request(detail: Bool = false) -> attrlist {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = common
        list.dirattr = directory
        list.fileattr = file
        list.forkattr = detail ? extended | Self.detail : extended
        return list
    }

    private static func group(_ value: some BinaryInteger) -> attrgroup_t {
        attrgroup_t(truncatingIfNeeded: value)
    }
}

/// Tampondaki bir girdi; dönmeyen öznitelik `nil` kalır.
/// One entry of the buffer; an attribute that was not returned stays `nil`.
struct BulkEntry {
    /// Sondaki NUL olmadan; tampon yeniden doldurulana dek geçerli
    /// Without the trailing NUL; valid until the buffer is filled again
    var name: UnsafeRawBufferPointer?
    var errorCode: Int32 = 0
    var device: Int32?
    var objectType: UInt32?
    var modificationTime: FileTime?
    var bsdFlags: UInt32?
    var inode: UInt64?
    /// Klasöre giden sabit bağ sayısı (yalnızca HFS+'ta birden çok olabilir)
    /// The number of hard links to a folder (more than one only on HFS+)
    var folderLinkCount: UInt32?
    var mountStatus: UInt32?
    var linkCount: UInt32?
    var allocatedSize: Int64?
    var dataLength: Int64?
    var extendedFlags: UInt64?
    /// Dosya silinirse hemen boşalacak bayt / Bytes freed at once if the file were deleted
    var privateSize: Int64?
    /// Bütün bloklarını paylaşan kopyalarda aynıdır / The same for copies sharing all blocks
    var cloneID: UInt64?
}

struct MalformedAttributeBuffer: Error, Equatable {}

/// Tamponu girdi girdi ayrıştırır. Her okuma girdinin sınırları içinde denetlenir; alanlar
/// yalnızca dönen öznitelik kümesine göre okunur.
///
/// Parses the buffer one entry at a time. Every read is checked against the bounds of the entry,
/// and fields are read only as the returned attribute set says.
struct AttributeBufferReader {
    private let buffer: UnsafeRawBufferPointer
    private var offset = 0
    private var remaining: Int
    private let allowedExtended: attrgroup_t

    /// Uzunluk alanı ve dönen öznitelik kümesi / The length field and the returned set
    private static let headerSize = 24

    init(_ buffer: UnsafeRawBufferPointer, entryCount: Int, detail: Bool = false) {
        self.buffer = buffer
        remaining = entryCount
        allowedExtended = BulkAttributes.request(detail: detail).forkattr
    }

    mutating func next() throws(MalformedAttributeBuffer) -> BulkEntry? {
        guard remaining > 0 else {
            return nil
        }
        var cursor = Cursor(buffer: buffer, offset: offset, end: buffer.count)
        let length = Int(try cursor.read(UInt32.self))
        guard length >= Self.headerSize, length <= buffer.count - offset else {
            throw MalformedAttributeBuffer()
        }
        cursor.end = offset + length

        let common = try cursor.read(UInt32.self)
        let volume = try cursor.read(UInt32.self)
        let directory = try cursor.read(UInt32.self)
        let file = try cursor.read(UInt32.self)
        let extended = try cursor.read(UInt32.self)
        // İstenmeyen bir öznitelik yerleşimi bilinmez yapar
        // An attribute that was not asked for makes the layout unknown
        guard common & ~BulkAttributes.common == 0, volume == 0,
            directory & ~BulkAttributes.directory == 0, file & ~BulkAttributes.file == 0,
            extended & ~allowedExtended == 0
        else {
            throw MalformedAttributeBuffer()
        }

        var entry = BulkEntry()
        // Hata, sıralamaya uymadan kümenin hemen arkasında gelir
        // The error comes right after the set, out of the usual order
        if common.contains(ATTR_CMN_ERROR) {
            entry.errorCode = try cursor.read(Int32.self)
        }
        if common.contains(ATTR_CMN_NAME) {
            entry.name = try cursor.readName()
        }
        if common.contains(ATTR_CMN_DEVID) {
            entry.device = try cursor.read(Int32.self)
        }
        if common.contains(ATTR_CMN_OBJTYPE) {
            entry.objectType = try cursor.read(UInt32.self)
        }
        if common.contains(ATTR_CMN_MODTIME) {
            let seconds = try cursor.read(Int64.self)
            let nanoseconds = try cursor.read(Int64.self)
            entry.modificationTime = FileTime(
                seconds: Int(seconds), nanoseconds: Int(nanoseconds))
        }
        if common.contains(ATTR_CMN_FLAGS) {
            entry.bsdFlags = try cursor.read(UInt32.self)
        }
        if common.contains(ATTR_CMN_FILEID) {
            entry.inode = try cursor.read(UInt64.self)
        }
        if directory.contains(ATTR_DIR_LINKCOUNT) {
            entry.folderLinkCount = try cursor.read(UInt32.self)
        }
        if directory.contains(ATTR_DIR_MOUNTSTATUS) {
            entry.mountStatus = try cursor.read(UInt32.self)
        }
        if file.contains(ATTR_FILE_LINKCOUNT) {
            entry.linkCount = try cursor.read(UInt32.self)
        }
        if file.contains(ATTR_FILE_ALLOCSIZE) {
            entry.allocatedSize = try cursor.read(Int64.self)
        }
        if file.contains(ATTR_FILE_DATALENGTH) {
            entry.dataLength = try cursor.read(Int64.self)
        }
        if extended.contains(ATTR_CMNEXT_PRIVATESIZE) {
            entry.privateSize = try cursor.read(Int64.self)
        }
        if extended.contains(ATTR_CMNEXT_CLONEID) {
            entry.cloneID = try cursor.read(UInt64.self)
        }
        if extended.contains(ATTR_CMNEXT_EXT_FLAGS) {
            entry.extendedFlags = try cursor.read(UInt64.self)
        }

        offset += length
        remaining -= 1
        return entry
    }

    private struct Cursor {
        let buffer: UnsafeRawBufferPointer
        var offset: Int
        var end: Int

        /// Alanlar 4 bayta hizalıdır, 8 baytlıklar dahil
        /// Fields are aligned to 4 bytes, 8 byte ones included
        mutating func read<Value: BitwiseCopyable>(
            _ type: Value.Type
        ) throws(MalformedAttributeBuffer) -> Value {
            let size = MemoryLayout<Value>.size
            guard size <= end - offset else {
                throw MalformedAttributeBuffer()
            }
            let value = buffer.loadUnaligned(fromByteOffset: offset, as: Value.self)
            offset += size
            return value
        }

        /// `attrreference`: konum başvurunun kendisine göredir. Ad `openat`'e verileceği
        /// için tek bir yol bileşeni olmak zorundadır.
        ///
        /// An `attrreference`: the offset is relative to the reference itself. The name is
        /// handed to `openat`, so it has to be a single path component.
        mutating func readName() throws(MalformedAttributeBuffer) -> UnsafeRawBufferPointer {
            let reference = offset
            let dataOffset = Int(try read(Int32.self))
            let dataLength = Int(try read(UInt32.self))
            let start = reference + dataOffset
            // En az bir bayt ad ve NUL / At least one byte of name and the NUL
            guard dataOffset >= offset - reference, start <= end, dataLength >= 2,
                dataLength <= end - start, buffer[start + dataLength - 1] == 0
            else {
                throw MalformedAttributeBuffer()
            }
            let name = UnsafeRawBufferPointer(rebasing: buffer[start..<start + dataLength - 1])
            let dot = UInt8(ascii: ".")
            guard !name.contains(0), !name.contains(UInt8(ascii: "/")),
                !(name.count <= 2 && name.allSatisfy { $0 == dot })
            else {
                throw MalformedAttributeBuffer()
            }
            return name
        }
    }
}

extension attrgroup_t {
    fileprivate func contains(_ attribute: some BinaryInteger) -> Bool {
        self & attrgroup_t(truncatingIfNeeded: attribute) != 0
    }
}
