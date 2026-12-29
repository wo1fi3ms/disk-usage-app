import Testing

@testable import ScanCore

private func folder(device: Int32 = 1) -> NewNode {
    NewNode(flags: .directory, device: device)
}

private func file(_ allocated: UInt64, _ logical: UInt64, device: Int32 = 1) -> NewNode {
    NewNode(sizes: NodeSizes(allocated: allocated, logical: logical), device: device)
}

private func builder(
    nameStoreLimit: Int = ScanTreeBuilder.maximumNameStore,
    nodeLimit: Int = ScanTreeBuilder.maximumNodes
) throws -> ScanTreeBuilder {
    try ScanTreeBuilder(
        rootPath: "/", rootName: Array("/".utf8), root: folder(),
        nameStoreLimit: nameStoreLimit, nodeLimit: nodeLimit)
}

@Test func nodeIsFiftySixBytes() {
    #expect(MemoryLayout<ScanTree.Node>.size == 56)
    #expect(MemoryLayout<ScanTree.Node>.stride == 56)
}

@Test func foldersAddUpTheirSubtrees() throws {
    var builder = try builder()
    let first = try builder.append(folder(), name: Array("first".utf8), to: 0)
    try builder.append(file(4, 3), name: Array("top".utf8), to: 0)
    let second = try builder.append(folder(device: 2), name: Array("second".utf8), to: first)
    try builder.append(file(8, 100, device: 2), name: Array("deep".utf8), to: second)
    let tree = builder.finish()

    #expect(tree.sizes(of: tree.root) == NodeSizes(allocated: 12, logical: 103))
    let top = tree.children(of: tree.root)
    #expect(top.map { tree.name(of: $0) } == ["first", "top"])
    #expect(tree.sizes(of: top[0]) == NodeSizes(allocated: 8, logical: 100))
    #expect(tree.parent(of: tree.root) == nil)
    #expect(tree.parent(of: top[0]) == tree.root)

    let deep = tree.children(of: tree.children(of: top[0])[0])[0]
    #expect(tree.path(of: deep) == "/first/second/deep")
    #expect(tree.identity(of: deep).device == 2)
    #expect(tree.identity(of: tree.root).device == 1)
    #expect(tree.children(of: deep).isEmpty)
}

@Test func sizesStopAtTheMaximumInsteadOfOverflowing() throws {
    var builder = try builder()
    try builder.append(file(.max, .max - 1), name: [1], to: 0)
    try builder.append(file(10, 10), name: [2], to: 0)
    let tree = builder.finish()

    #expect(tree.sizes(of: tree.root) == NodeSizes(allocated: .max, logical: .max))
}

@Test func aFullNameStoreIsAnError() throws {
    // Kökün adı bir bayttır / The root name is one byte
    var builder = try builder(nameStoreLimit: 5)
    try builder.append(file(1, 1), name: Array("abcd".utf8), to: 0)

    #expect(throws: ScanError.treeTooLarge) {
        try builder.append(file(1, 1), name: Array("e".utf8), to: 0)
    }
    let tree = builder.finish()
    #expect(tree.children(of: tree.root).map { tree.name(of: $0) } == ["abcd"])
}

@Test func tooManyNodesIsAnError() throws {
    var builder = try builder(nodeLimit: 2)
    try builder.append(file(1, 1), name: [1], to: 0)

    #expect(throws: ScanError.treeTooLarge) {
        try builder.append(file(1, 1), name: [2], to: 0)
    }
}

@Test func incompleteTotalsAreMarkedUpwards() throws {
    var builder = try builder()
    let outer = try builder.append(folder(), name: [1], to: 0)
    let complete = try builder.append(folder(), name: [2], to: 0)
    let inner = try builder.append(folder(), name: [3], to: outer)
    var denied = folder()
    denied.flags.insert(.privacyDenied)
    try builder.append(denied, name: [4], to: inner)
    var cloudFile = file(0, 10)
    cloudFile.flags = .notLocal
    try builder.append(cloudFile, name: [5], to: complete)
    let tree = builder.finish()

    let top = tree.children(of: tree.root)
    #expect(tree.flags(of: tree.root).contains(.sizeIsLowerBound))
    #expect(tree.flags(of: top[0]).contains(.sizeIsLowerBound))
    // Yerelde olmayan dosyanın yerel boyutu bilinir
    // The local size of a file that is not on this Mac is known
    #expect(tree.flags(of: top[1]) == .directory)
}

@Test func identityTellsTheKind() throws {
    var builder = try builder()
    var link = file(0, 3)
    link.flags = .symbolicLink
    var socket = file(0, 0)
    socket.flags = .special
    try builder.append(file(4096, 7), name: [1], to: 0)
    try builder.append(link, name: [2], to: 0)
    try builder.append(socket, name: [3], to: 0)
    let tree = builder.finish()

    let kinds = tree.children(of: tree.root).map { tree.identity(of: $0).kind }
    #expect(kinds == [.file, .symbolicLink, .other])
    #expect(tree.identity(of: tree.root).kind == .folder)
    #expect(tree.identity(of: tree.root).dataLength == 0)
    #expect(tree.identity(of: tree.children(of: tree.root)[0]).dataLength == 7)
}

@Test func theLimitsAreTheThirtyTwoBitRange() {
    #expect(ScanTreeBuilder.maximumNameStore == Int(UInt32.max))
    #expect(ScanTreeBuilder.maximumNodes == Int(UInt32.max))
}

@Test func modificationTimeSticksToTheEnds() {
    #expect(FileTime(seconds: 1, nanoseconds: 2).nanosecondsSince1970 == 1_000_000_002)
    #expect(FileTime(seconds: -1, nanoseconds: 1).nanosecondsSince1970 == -999_999_999)
    #expect(FileTime(seconds: .max, nanoseconds: 0).nanosecondsSince1970 == .max)
    #expect(FileTime(seconds: .min, nanoseconds: 0).nanosecondsSince1970 == .min)
}
