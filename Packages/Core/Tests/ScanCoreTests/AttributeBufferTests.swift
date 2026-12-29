import Darwin
import Testing

@testable import ScanCore

private func bits(_ values: Int32...) -> UInt32 {
    values.reduce(0) { $0 | UInt32(bitPattern: $1) }
}

private let returnedAttributes = UInt32(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS)

/// Elle kurulan bir girdi; alanlar çekirdeğin paketlediği sırayla eklenir.
/// A hand-made entry; fields are added in the order the kernel packs them.
private struct EntryBytes {
    var common = returnedAttributes
    var volume: UInt32 = 0
    var directory: UInt32 = 0
    var file: UInt32 = 0
    var extended: UInt32 = 0
    var fields: [UInt8] = []

    mutating func add(_ values: any FixedWidthInteger...) {
        for value in values {
            withUnsafeBytes(of: value) { fields.append(contentsOf: $0) }
        }
    }

    /// Adı en sona koyar ve başvurusunu ona yöneltir
    /// Puts the name at the end and points the reference at it
    func bytes(
        name: [UInt8]? = nil, referenceAt: Int = 0, nameOffset: Int32? = nil,
        nameLength: UInt32? = nil, length: UInt32? = nil
    ) -> [UInt8] {
        var fields = fields
        if let name {
            let offset = nameOffset ?? Int32(fields.count - referenceAt)
            var reference: [UInt8] = []
            withUnsafeBytes(of: offset) { reference.append(contentsOf: $0) }
            withUnsafeBytes(of: nameLength ?? UInt32(name.count)) {
                reference.append(contentsOf: $0)
            }
            fields.replaceSubrange(referenceAt..<referenceAt + 8, with: reference)
            fields += name
        }
        while fields.count % 8 != 0 {
            fields.append(0)
        }
        var bytes: [UInt8] = []
        for value in [
            length ?? UInt32(24 + fields.count), common, volume, directory, file, extended,
        ] {
            withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) }
        }
        return bytes + fields
    }
}

private struct ParsedEntry {
    var name: String?
    var entry: BulkEntry
}

private func parse(
    _ bytes: [UInt8], count: Int = 1
) throws(MalformedAttributeBuffer) -> [ParsedEntry] {
    let result: Result<[ParsedEntry], MalformedAttributeBuffer> = bytes.withUnsafeBytes { raw in
        Result { () throws(MalformedAttributeBuffer) -> [ParsedEntry] in
            var reader = AttributeBufferReader(raw, entryCount: count)
            var entries: [ParsedEntry] = []
            while var entry = try reader.next() {
                let name = entry.name.map { String(decoding: $0, as: UTF8.self) }
                // Ad tamponu gösterir; kapanışın dışına çıkmasın
                // The name points into the buffer; it must not leave the closure
                entry.name = nil
                entries.append(ParsedEntry(name: name, entry: entry))
            }
            return entries
        }
    }
    return try result.get()
}

private func fileEntry() -> EntryBytes {
    var entry = EntryBytes()
    entry.common |= bits(
        ATTR_CMN_NAME, ATTR_CMN_DEVID, ATTR_CMN_OBJTYPE, ATTR_CMN_MODTIME, ATTR_CMN_FLAGS,
        ATTR_CMN_FILEID)
    entry.file = bits(ATTR_FILE_ALLOCSIZE, ATTR_FILE_DATALENGTH)
    entry.extended = bits(ATTR_CMNEXT_EXT_FLAGS)
    entry.add(Int32(0), UInt32(0))
    entry.add(Int32(7), UInt32(1), Int64(100), Int64(5), UInt32(0x20), UInt64(42))
    entry.add(Int64(4096), Int64(12), UInt64(1))
    return entry
}

/// Yalnızca ad içeren girdi / An entry with a name only
private func nameOnlyEntry() -> EntryBytes {
    var entry = EntryBytes()
    entry.common |= bits(ATTR_CMN_NAME)
    entry.add(Int32(0), UInt32(0))
    return entry
}

private let fileName = Array("a.txt".utf8) + [0]

@Test func parsesEveryFieldOfAFile() throws {
    let parsed = try parse(fileEntry().bytes(name: fileName))

    let first = try #require(parsed.first)
    #expect(parsed.count == 1)
    #expect(first.name == "a.txt")
    #expect(first.entry.errorCode == 0)
    #expect(first.entry.device == 7)
    #expect(first.entry.objectType == 1)
    #expect(first.entry.modificationTime == FileTime(seconds: 100, nanoseconds: 5))
    #expect(first.entry.bsdFlags == 0x20)
    #expect(first.entry.inode == 42)
    #expect(first.entry.mountStatus == nil)
    #expect(first.entry.allocatedSize == 4096)
    #expect(first.entry.dataLength == 12)
    #expect(first.entry.extendedFlags == 1)
}

@Test func readsOnlyTheReturnedAttributes() throws {
    var directory = EntryBytes()
    directory.common |= bits(ATTR_CMN_NAME, ATTR_CMN_FILEID)
    directory.directory = bits(ATTR_DIR_MOUNTSTATUS)
    directory.add(Int32(0), UInt32(0), UInt64(9), UInt32(1))

    let parsed = try parse(
        directory.bytes(name: fileName) + fileEntry().bytes(name: fileName), count: 2)

    #expect(parsed.count == 2)
    #expect(parsed[0].entry.inode == 9)
    #expect(parsed[0].entry.mountStatus == 1)
    #expect(parsed[0].entry.objectType == nil)
    #expect(parsed[0].entry.allocatedSize == nil)
    #expect(parsed[1].entry.inode == 42)
}

@Test func readsTheEntryErrorBeforeTheName() throws {
    var entry = EntryBytes()
    entry.common |= bits(ATTR_CMN_ERROR, ATTR_CMN_NAME)
    entry.add(Int32(EPERM), Int32(0), UInt32(0))

    let parsed = try parse(entry.bytes(name: fileName, referenceAt: 4))

    #expect(parsed.first?.entry.errorCode == EPERM)
    #expect(parsed.first?.name == "a.txt")
}

@Test func emptyBatchHasNoEntry() throws {
    #expect(try parse([], count: 0).isEmpty)
}

@Test func refusesTruncatedBuffers() {
    let whole = fileEntry().bytes(name: fileName)

    // Her kesim, uzunluk alanı arabelleği aşacağı için reddedilir
    // Every cut is refused, as the length field then passes the buffer
    for count in 0..<whole.count {
        #expect(throws: MalformedAttributeBuffer.self, "\(count) bytes") {
            try parse(Array(whole.prefix(count)))
        }
    }
    #expect(throws: MalformedAttributeBuffer.self) {
        try parse(whole, count: 2)
    }
}

@Test func refusesWrongEntryLengths() {
    // 0 ve küçükler ilerlemez; büyükler arabelleği aşar; arada alanlar sığmaz
    // 0 and small ones do not advance; big ones pass the buffer; between, fields do not fit
    let size = UInt32(fileEntry().bytes(name: fileName).count)
    for length in [0, 3, 23, 24, 40, 60, size + 1, .max] {
        #expect(throws: MalformedAttributeBuffer.self, "length \(length)") {
            try parse(fileEntry().bytes(name: fileName, length: length))
        }
    }
}

@Test func refusesAttributesThatWereNotAskedFor() {
    var volume = nameOnlyEntry()
    volume.volume = 1
    var common = nameOnlyEntry()
    common.common |= bits(ATTR_CMN_OWNERID)
    var directory = nameOnlyEntry()
    directory.directory = bits(ATTR_DIR_ENTRYCOUNT)
    var file = nameOnlyEntry()
    file.file = bits(ATTR_FILE_TOTALSIZE)
    var extended = nameOnlyEntry()
    extended.extended = bits(ATTR_CMNEXT_PRIVATESIZE)

    for entry in [volume, common, directory, file, extended] {
        #expect(throws: MalformedAttributeBuffer.self) {
            try parse(entry.bytes(name: fileName))
        }
    }
}

@Test func refusesNamesOutsideTheEntry() {
    let entry = nameOnlyEntry()
    // Başvurunun içini, önünü ya da girdinin ötesini gösteren konumlar
    // Offsets into the reference, before it or past the entry
    for offset: Int32 in [0, 4, -8, -4096, 4096, .max, .min] {
        #expect(throws: MalformedAttributeBuffer.self, "offset \(offset)") {
            try parse(entry.bytes(name: fileName, nameOffset: offset))
        }
    }
    for length: UInt32 in [0, 1, 4096, .max] {
        #expect(throws: MalformedAttributeBuffer.self, "length \(length)") {
            try parse(entry.bytes(name: fileName, nameLength: length))
        }
    }
}

@Test func refusesNamesThatAreNotOnePathComponent() {
    let bad: [[UInt8]] = [
        Array("abc".utf8), Array("a/b\0".utf8), Array("a\0b\0".utf8), Array(".\0".utf8),
        Array("..\0".utf8), Array("\0".utf8),
    ]
    for name in bad {
        #expect(throws: MalformedAttributeBuffer.self, "\(name)") {
            try parse(nameOnlyEntry().bytes(name: name))
        }
    }
    #expect(throws: Never.self) {
        try parse(nameOnlyEntry().bytes(name: Array("...\0".utf8)))
    }
}

@Test func mapsAnEntryErrorToAFlag() {
    let cases: [(Int32, NodeFlags)] = [
        (EACCES, .permissionDenied), (EPERM, .privacyDenied), (EDEADLK, .notLocal),
        (EIO, .readFailed),
    ]
    for (code, flag) in cases {
        var entry = BulkEntry()
        entry.errorCode = code
        entry.objectType = 2
        let node = TreeScanner.node(for: entry, parentDevice: 3)

        #expect(node.flags == [.directory, flag, .sizeIsLowerBound])
        #expect(node.device == 3)
        #expect(node.sizes == NodeSizes(allocated: 0, logical: 0))
    }
}

/// Türü bilinmeyen öğe bir klasörün tamamı olabilir / An untyped item may be a whole folder
@Test func anErroredEntryWithoutATypeLeavesItsSizeOpen() {
    var entry = BulkEntry()
    entry.errorCode = EDEADLK
    let node = TreeScanner.node(for: entry, parentDevice: 1)

    #expect(node.flags == [.special, .notLocal, .sizeIsLowerBound])
}

@Test func mapsFlagsAndSizesOfAnEntry() {
    var entry = BulkEntry()
    entry.objectType = 2
    entry.inode = 1
    entry.mountStatus = UInt32(DIR_MNTSTATUS_TRIGGER)
    entry.bsdFlags = UInt32(SF_FIRMLINK) | UInt32(SF_DATALESS)
    #expect(
        TreeScanner.node(for: entry, parentDevice: 1).flags
            == [.directory, .mountPoint, .firmlink, .notLocal])

    var file = BulkEntry()
    file.objectType = 1
    file.inode = 1
    file.allocatedSize = -1
    file.dataLength = 10
    file.extendedFlags = UInt64(EF_MAY_SHARE_BLOCKS)
    let node = TreeScanner.node(for: file, parentDevice: 1)
    #expect(node.sizes == NodeSizes(allocated: 0, logical: 10))
    #expect(node.flags == .mayShareBlocks)

    // Klon kimliği yalnızca paylaşabilen ve yer tutan dosyada tutulur
    // The clone id is kept only for a file that may share and takes space
    file.cloneID = 9
    #expect(TreeScanner.node(for: file, parentDevice: 1).cloneID == 0)
    file.allocatedSize = 4096
    #expect(TreeScanner.node(for: file, parentDevice: 1).cloneID == 9)
    var plain = file
    plain.extendedFlags = 0
    #expect(TreeScanner.node(for: plain, parentDevice: 1).cloneID == 0)
    file.allocatedSize = -1

    var pipe = file
    pipe.objectType = 7
    #expect(TreeScanner.node(for: pipe, parentDevice: 1).flags.contains(.special))

    file.dataLength = nil
    #expect(TreeScanner.node(for: file, parentDevice: 1).flags.contains(.readFailed))
    #expect(TreeScanner.node(for: BulkEntry(), parentDevice: 1).flags.contains(.readFailed))
}

@Test func readsTheLinkCountAndTheSharingDetail() throws {
    var entry = EntryBytes()
    entry.common |= bits(ATTR_CMN_NAME)
    entry.file = bits(ATTR_FILE_LINKCOUNT, ATTR_FILE_ALLOCSIZE)
    entry.extended = bits(ATTR_CMNEXT_PRIVATESIZE, ATTR_CMNEXT_CLONEID, ATTR_CMNEXT_EXT_FLAGS)
    entry.add(Int32(0), UInt32(0))
    entry.add(UInt32(3), Int64(4096), Int64(512), UInt64(77), UInt64(1))
    let bytes = entry.bytes(name: fileName)

    let parsed = try #require(
        try bytes.withUnsafeBytes { raw -> BulkEntry? in
            var reader = AttributeBufferReader(raw, entryCount: 1, detail: true)
            var first = try reader.next()
            first?.name = nil
            return first
        })

    #expect(parsed.linkCount == 3)
    #expect(parsed.allocatedSize == 4096)
    #expect(parsed.privateSize == 512)
    #expect(parsed.cloneID == 77)
    #expect(parsed.extendedFlags == 1)
    // İstenmeyen ayrıntı reddedilir / Detail that was not asked for is refused
    #expect(throws: MalformedAttributeBuffer.self) {
        try parse(bytes)
    }
}
