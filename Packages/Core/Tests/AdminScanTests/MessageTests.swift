import AdminScan
import Foundation
import TestSupport
import Testing

@testable import AdminScanHelper
@testable import ScanCore

// MARK: İstek / The request

private typealias Folder = (path: [UInt8], device: Int32, inode: UInt64)

private func request(
    version: UInt32 = AdminScanFormat.version, count: UInt32? = nil, _ folders: [Folder],
    rest: [UInt8] = []
) -> Data {
    var writer = MessageWriter()
    writer.add(version)
    writer.add(UInt64(1))
    writer.add(count ?? UInt32(folders.count))
    for folder in folders {
        writer.add(folder.device)
        writer.add(folder.inode)
        writer.add(nil as UUID?)
        writer.add(UInt16(folder.path.count))
        writer.add(folder.path)
    }
    writer.add(rest)
    return Data(writer.bytes)
}

private func request(_ paths: String...) -> Data {
    request(paths.enumerated().map { (Array($1.utf8), 1, UInt64($0) + 1) })
}

private func failure(_ message: Data) -> ParsedRequest.Failure? {
    do throws(ParsedRequest.Failure) {
        _ = try ParsedRequest(message)
        return nil
    } catch {
        return error
    }
}

@Test func plainSortedPathsAreAccepted() {
    for message in [
        request("/a"), request("/a/b", "/a/c", "/b"), request("/...", "/..a", "/.b"),
        // `-` ve boşluk `/`'dan önce gelen baytlardır / `-` and space are bytes before `/`
        request("/a/b", "/a b", "/a-b"),
        request([(Array("/\u{1F4C1}".utf8), 1, 1), ([47, 0xFF, 0xFE], 1, 2)]),
    ] {
        #expect(failure(message) == nil)
    }
}

@Test(arguments: [
    "", "a", "a/b", "//", "//a", "/a/", "/a//b", "/.", "/..", "/a/./b", "/a/../b", "/a/..",
    "/a\u{0}", "/a\u{0}b",
])
func aPathThatIsNotPlainIsRefused(path: String) {
    #expect(failure(request(path)) == .malformed)
}

@Test func repeatedNestedAndUnsortedFoldersAreRefused() {
    for message in [
        request("/a", "/a"), request("/a", "/a/b"), request("/a", "/a/b/c"), request("/"),
        request("/", "/a"),
        request("/b", "/a"), request("/a b", "/a/b"),
        request([(Array("/a".utf8), 1, 5), (Array("/b".utf8), 1, 5)]),
    ] {
        #expect(failure(message) == .malformed)
    }
}

@Test func countsAndLengthsOfTheRequestAreChecked() {
    let folder: Folder = (Array("/a".utf8), 1, 1)
    #expect(failure(Data()) == .malformed)
    #expect(failure(request([])) == .malformed)
    #expect(failure(request(version: 2, [folder])) == .otherVersion)
    for count in [0, 2, UInt32(AdminScanFormat.maximumFolders) + 1, .max] {
        #expect(failure(request(count: count, [folder])) == .malformed)
    }
    #expect(failure(request([folder], rest: [0])) == .malformed)
    let whole = request([folder])
    for length in 4..<whole.count {
        #expect(failure(whole.prefix(length)) == .malformed)
    }
    let long = [UInt8(ascii: "/")] + [UInt8](repeating: 97, count: Int(PATH_MAX) - 1)
    #expect(failure(request([(long, 1, 1)])) == .malformed)
    #expect(failure(request([(Array(long.dropLast()), 1, 1)])) == nil)
    let tooLarge = Data(count: AdminScanFormat.maximumRequestSize + 1)
    #expect(failure(tooLarge) == .malformed)
}

/// Bozuk istek onay sorulmadan geri çevrilir ve tarama yerini tutmaz
/// A broken request is refused before the confirmation and does not take the slot of the scan
@Test func aBrokenRequestStartsNothing() {
    let check = FakeCheck()
    let connection = HelperService(check: check, system: system()).connection(to: Inbox())
    let good = request("/no-such-folder")

    #expect(connection.start(Data([1, 2, 3]), proof: Data()) == .malformedRequest)
    #expect(connection.start(request("/a/.."), proof: Data()) == .malformedRequest)
    #expect(
        connection.start(request(version: 9, []), proof: Data()) == .otherVersion)
    #expect(connection.start(good, proof: Data(count: 1_025)) == .malformedRequest)
    #expect(check.proofs.isEmpty)
    #expect(connection.start(good, proof: Data(count: 1_024)) == .started)
    #expect(connection.waitUntilIdle())
}

@Test func aRequestKeepsToItsLimits() throws {
    var builder = try ScanTreeBuilder(
        rootPath: "/r", rootName: Array("r".utf8), root: NewNode(flags: .directory, device: 1))
    for number in 0..<AdminScanFormat.maximumFolders + 10 {
        try builder.append(
            NewNode(
                flags: [.directory, .permissionDenied], device: 1, inode: UInt64(number) + 2),
            name: Array((String(number) + String(repeating: "n", count: 240)).utf8), to: 0)
    }
    let tree = builder.finish(rootVolumeID: nil, firmlinkVolumeID: nil)

    let request = try #require(AdminScanRequest(for: tree))

    // Burada önce bayt sınırı dolar / The limit of bytes is reached first here
    #expect(request.message.count <= AdminScanFormat.maximumRequestSize)
    #expect(request.message.count > AdminScanFormat.maximumRequestSize - 300)
    #expect(try ParsedRequest(request.message).folders.count == request.folderCount)
}

// MARK: Yanıt / The answer

/// Kökün altında kapalı `a` ve `b`, okunabilir `c` / Closed `a` and `b`, readable `c`
private func ownTree() throws -> ScanTree {
    var builder = try ScanTreeBuilder(
        rootPath: "/r", rootName: Array("r".utf8),
        root: NewNode(flags: .directory, device: 1, inode: 1))
    for (name, inode) in [("a", UInt64(2)), ("b", 3)] {
        try builder.append(
            NewNode(flags: [.directory, .permissionDenied], device: 1, inode: inode),
            name: Array(name.utf8), to: 0)
    }
    let c = try builder.append(
        NewNode(flags: .directory, device: 1, inode: 4), name: Array("c".utf8), to: 0)
    try builder.append(
        NewNode(
            sizes: NodeSizes(allocated: 100, logical: 90), flags: [.hardLink, .mayShareBlocks],
            device: 1, inode: 5, cloneID: 9), name: Array("file".utf8), to: c)
    return builder.finish(rootVolumeID: nil, firmlinkVolumeID: nil)
}

private struct Item {
    var name = Array("item".utf8)
    var flags: NodeFlags = []
    var parent: UInt32 = 0
    var device: Int32 = 1
    var inode: UInt64 = 10
    var allocated: UInt64 = 0
    var logical: UInt64 = 0
    var cloneID: UInt64 = 0

    static func folder(parent: UInt32 = 0) -> Item {
        Item(flags: .directory, parent: parent)
    }
}

/// Denetlenmeden yazılan kayıtlar / Records written without any check
private struct Records {
    var writer = MessageWriter()

    init(version: UInt32 = AdminScanFormat.version, scan: UInt64 = 7, sequence: UInt32 = 0) {
        writer.add(version)
        writer.add(scan)
        writer.add(sequence)
    }

    func folder(
        _ index: UInt32, _ outcome: UInt8 = 0, flags: NodeFlags = [], allocated: UInt64 = 0,
        items: UInt32 = 0
    ) -> Records {
        var copy = self
        copy.writer.add(RecordKind.folder.rawValue)
        copy.writer.add(index)
        copy.writer.add(outcome)
        copy.writer.add(flags.rawValue)
        copy.writer.add(allocated)
        copy.writer.add(items)
        return copy
    }

    func item(_ item: Item) -> Records {
        var copy = self
        copy.writer.addItem(
            NewNode(
                sizes: NodeSizes(allocated: item.allocated, logical: item.logical),
                flags: item.flags, device: item.device, inode: item.inode,
                modificationTime: FileTime(nanosecondsSince1970: 0), cloneID: item.cloneID),
            name: item.name, parent: item.parent)
        return copy
    }

    func end(_ ending: UInt8 = 0, code: Int32 = 0) -> Records {
        var copy = self
        copy.writer.add(RecordKind.end.rawValue)
        copy.writer.add(ending)
        copy.writer.add(code)
        return copy
    }

    /// `a` bu öğelerle, `b` boş / `a` with these items, `b` empty
    static func answer(_ items: [Item]) -> Records {
        items.reduce(Records().folder(0, items: UInt32(items.count))) { $0.item($1) }
            .folder(1).end()
    }

    var data: Data { Data(writer.bytes) }
}

private func result(_ records: Records...) throws -> Result<ScanTree, AdminScanError> {
    let tree = try ownTree()
    let before = Snapshot(tree, keepsMark: true)
    let request = try #require(AdminScanRequest(for: tree, scan: 7))
    #expect(request.folderCount == 2)
    defer { #expect(Snapshot(tree, keepsMark: true) == before) }
    do throws(AdminScanError) {
        return .success(try merged(request, records.map(\.data)))
    } catch {
        return .failure(error)
    }
}

private func expect(
    _ error: AdminScanError, _ records: Records..., comment: Comment? = nil,
    location: SourceLocation = #_sourceLocation
) throws {
    let found: Result<ScanTree, AdminScanError> =
        switch records.count {
        case 1: try result(records[0])
        default: try result(records[0], records[1])
        }
    guard case .failure(error) = found else {
        Issue.record("\(comment?.rawValue ?? "") gave \(found)", sourceLocation: location)
        return
    }
}

@Test func aWellFormedAnswerIsAccepted() throws {
    let tree = try result(
        Records().folder(0, items: 3).item(.folder())
            .item(
                Item(
                    name: Array("link".utf8), flags: [.hardLink, .mayShareBlocks], inode: 5,
                    allocated: 100, logical: 90, cloneID: 9)),
        Records(sequence: 1)
            .item(Item(name: [0xFF], parent: 1, allocated: 7, logical: 5))
            .folder(1, FolderOutcome.changed.rawValue).end()
    ).get()

    #expect(marked(tree).count == 4)
    let a = try node("a", in: tree)
    #expect(tree.sizes(of: a) == NodeSizes(allocated: 107, logical: 95))
    #expect(tree.sizes(of: try node("c/file", in: tree)).allocated == 0)
    #expect(tree.sizes(of: tree.root).allocated == 107)
    #expect(
        tree.flags(of: try node("b", in: tree)) == [.directory, .readFailed, .sizeIsLowerBound])
}

@Test func headersAndOrderAreChecked() throws {
    let good = Records.answer([])
    #expect(throws: Never.self) { try result(good).get() }
    try expect(.malformedAnswer, Records(version: 2).folder(0).folder(1).end())
    try expect(.malformedAnswer, Records(sequence: 1).folder(0).folder(1).end())
    try expect(.malformedAnswer, Records(), comment: "empty chunk")
    try expect(.malformedAnswer, good, good, comment: "after the end")
    try expect(.malformedAnswer, good.folder(1), comment: "after the end, same chunk")
    try expect(.malformedAnswer, Records().folder(0), Records().folder(1).end())
    // Başka taramanın dilimi atlanır / A chunk of another scan is skipped
    try expect(.incomplete, Records(scan: 8).folder(0).folder(1).end())
    #expect(throws: Never.self) { try result(Records(scan: 8).folder(9), good).get() }
    try expect(.incomplete, Records().folder(0).folder(1))
}

@Test func foldersNobodyAskedForAreRefused() throws {
    try expect(.malformedAnswer, Records().folder(1).folder(0).end(), comment: "order")
    try expect(.malformedAnswer, Records().folder(0).folder(0).end(), comment: "twice")
    try expect(.malformedAnswer, Records().folder(0).folder(1).folder(2).end())
    try expect(.malformedAnswer, Records().folder(.max).end())
    try expect(.malformedAnswer, Records().folder(0).end(), comment: "one missing")
    try expect(.malformedAnswer, Records().end(), comment: "all missing")
    try expect(.malformedAnswer, Records().folder(0, 9).folder(1).end(), comment: "outcome")
    for outcome in 1...4 as ClosedRange<UInt8> {
        #expect(throws: Never.self) {
            try result(Records().folder(0, outcome).folder(1).end()).get()
        }
        try expect(
            .malformedAnswer, Records().folder(0, outcome, items: 1).item(Item()).folder(1).end())
        try expect(.malformedAnswer, Records().folder(0, outcome, allocated: 1).folder(1).end())
        try expect(
            .malformedAnswer, Records().folder(0, outcome, flags: .readFailed).folder(1).end())
    }
}

@Test func theItemCountIsBinding() throws {
    try expect(.malformedAnswer, Records().item(Item()).folder(0).folder(1).end())
    try expect(.malformedAnswer, Records().folder(0, items: 2).item(Item()).folder(1).end())
    try expect(
        .malformedAnswer, Records().folder(0, items: 1).item(Item()).item(Item()).folder(1).end())
    try expect(.malformedAnswer, Records().folder(0).folder(1, items: .max).end())
}

@Test func endingsTellWhyThereIsNoResult() throws {
    try expect(.notAuthorized, Records().end(1))
    try expect(.helperNotPrepared, Records().end(2))
    try expect(.helperFailed(code: 24), Records().folder(0).end(3, code: 24))
    try expect(.malformedAnswer, Records().folder(0).folder(1).end(4))
    try expect(.malformedAnswer, Records().folder(0).folder(1).end(0, code: 5))
}

@Test(arguments: [
    [], Array(".".utf8), Array("..".utf8), Array("a/b".utf8), Array("/".utf8), [97, 0],
    [UInt8](repeating: 97, count: 1_024),
])
func aNameThatIsNotOneComponentIsRefused(name: [UInt8]) throws {
    try expect(.malformedAnswer, .answer([Item(name: name)]))
}

@Test func parentsPointBackwardsAndInOrder() throws {
    #expect(throws: Never.self) {
        try result(.answer([.folder(), .folder(parent: 1), .folder(parent: 2)])).get()
    }
    let broken: [[Item]] = [
        [.folder(parent: 1)], [.folder(parent: 2), .folder()], [.folder(parent: .max)],
        // Sıra geri gidemez, yoksa çocuklar art arda durmaz
        // The order cannot go back, or children would not be adjacent
        [.folder(), .folder(parent: 1), .folder()],
        [Item(), .folder(parent: 1)],
        [Item(flags: [.directory, .mountPoint]), .folder(parent: 1)],
        [Item(flags: [.directory, .firmlink, .readFailed]), .folder(parent: 1)],
        [Item(flags: [.directory, .hardLink, .countedElsewhere]), .folder(parent: 1)],
    ]
    for items in broken {
        try expect(.malformedAnswer, .answer(items))
    }
    // Bir klasörün öğesi ötekininkini gösteremez / An item cannot point into another folder
    try expect(
        .malformedAnswer,
        Records().folder(0, items: 1).item(.folder()).folder(1, items: 1)
            .item(.folder(parent: 1)).end())
}

@Test func flagsOnlyTheAppSetsAreRefused() throws {
    let broken: [Item] = [
        Item(flags: [.directory, .otherSystemData]), Item(flags: [.directory, .package]),
        Item(flags: .readByHelper), Item(flags: .countedAsCopy), Item(flags: .countedElsewhere),
        Item(flags: [.directory, .countedElsewhere]), Item(flags: [.directory, .firmlink]),
        Item(flags: [.directory, .symbolicLink]), Item(flags: [.special, .symbolicLink]),
        Item(flags: .mountPoint), Item(flags: NodeFlags(rawValue: 1 << 31)),
        Item(flags: .directory, logical: 1), Item(flags: .directory, cloneID: 1),
        Item(allocated: 1, cloneID: 1), Item(flags: .mayShareBlocks, cloneID: 1),
        Item(device: 2), Item(flags: .directory, device: 2),
    ]
    for item in broken {
        try expect(.malformedAnswer, .answer([item]), comment: "\(item)")
    }
    for flags in [NodeFlags.directory, .package, .readByHelper, .mountPoint, .firmlink] {
        try expect(.malformedAnswer, Records().folder(0, flags: flags).folder(1).end())
    }
}

@Test func mountPointsCannotBringAnyNumberOfDevices() throws {
    func mounts(_ count: Int) -> [Item] {
        (0..<count).map {
            Item(flags: [.directory, .mountPoint], device: Int32($0) + 100, inode: UInt64($0))
        }
    }
    #expect(throws: Never.self) { try result(.answer(mounts(64))).get() }
    try expect(.malformedAnswer, .answer(mounts(65)))
}

@Test func anAnswerCannotBeDeeperThanTheLimit() throws {
    func nested(_ levels: Int) -> [Item] { (0..<levels).map { .folder(parent: UInt32($0)) } }
    #expect(throws: Never.self) { try result(.answer(nested(1_024))).get() }
    try expect(.malformedAnswer, .answer(nested(1_025)))
}

@Test func sumsStayAtTheLargestNumber() throws {
    let huge = Item(allocated: .max, logical: .max)
    let tree = try result(.answer([huge, huge, huge])).get()
    #expect(tree.sizes(of: tree.root) == NodeSizes(allocated: .max, logical: .max))
}

/// Kuralına uygun ilk dilim; boyu `size` değerini en az sayıda öğeyle aşar
/// A proper first chunk; its length passes `size` with as few items as it takes
func filledChunk(scan: UInt64, over size: Int) -> Data {
    let items = size / MessageWriter.itemSize + 1
    var records = Records(scan: scan).folder(0, items: UInt32(items))
    for _ in 0..<items {
        records = records.item(Item())
    }
    return records.data
}

@Test func aFullChunkIsAccepted() throws {
    let request = try #require(AdminScanRequest(for: try ownTree(), scan: 7))
    var answer = AdminScanAnswer(to: request)
    let chunk = filledChunk(scan: 7, over: AdminScanFormat.maximumChunkSize * 9 / 10)
    #expect(chunk.count <= AdminScanFormat.maximumChunkSize)
    #expect(try !answer.add(chunk))
}

@Test func anOversizedChunkIsRefused() throws {
    let request = try #require(AdminScanRequest(for: try ownTree(), scan: 7))
    var answer = AdminScanAnswer(to: request)
    // Boyu dışında her şeyi doğru / Everything but its size is in order
    let oversized = filledChunk(scan: 7, over: AdminScanFormat.maximumChunkSize)
    #expect(throws: AdminScanError.malformedAnswer) { try answer.add(oversized) }
    // İlk hatadan sonra doğru dilim de kabul edilmez
    // After the first error not even a proper chunk is accepted
    #expect(throws: AdminScanError.malformedAnswer) {
        try answer.add(Records.answer([]).data)
    }
    #expect(throws: AdminScanError.malformedAnswer) { try answer.merged() }
}
