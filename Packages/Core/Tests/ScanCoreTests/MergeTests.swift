import Testing

@testable import ScanCore

/// Klasör sabit bağları sıradan bir süreçle kurulamadığı için birleştirme kuralı elle kurulan
/// parçalarla sınanır.
/// An ordinary process cannot make hard links to folders, so the merge rule is tested with
/// fragments built by hand.
private func folder(_ inode: UInt64, linked: Bool = false) -> NewNode {
    NewNode(
        flags: linked ? [.directory, .hardLink] : .directory, device: 1, inode: inode)
}

private func file(_ inode: UInt64, size: UInt64) -> NewNode {
    NewNode(sizes: NodeSizes(allocated: size, logical: size), device: 1, inode: inode)
}

private func builder(_ name: String, _ root: NewNode) throws -> ScanTreeBuilder {
    try ScanTreeBuilder(rootPath: "/r", rootName: Array(name.utf8), root: root)
}

private func id(_ inode: UInt64) -> FileID {
    FileID(device: 1, inode: inode)
}

private func merged(_ fragments: [Fragment]) throws -> ScanTree {
    try Fragment.merged(fragments, nameStoreLimit: ScanTreeBuilder.maximumNameStore).tree
}

/// `a/x` ve `b` aynı bağlı klasör (50), içinde bir dosya ve bağlı klasör `inner` (60). `c/d` de
/// 60'tır. İçeriği hangi yol listelerse listelesin, ad sırasında ilk gelen yol tutar.
/// `a/x` and `b` are the same linked folder (50), holding a file and the linked folder `inner`
/// (60). `c/d` is 60 too. Whichever path lists the contents, the path first in name order holds
/// them.
@Test(arguments: [true, false])
func linkedContentsGoUnderTheFirstPathInNameOrder(listedByTheFirst: Bool) throws {
    var root = try builder("r", folder(1))
    // Listeleme sırası ad sırası değildir / The listing order is not the name order
    let c = try root.append(folder(4), name: Array("c".utf8), to: 0)
    let b = try root.append(folder(50, linked: true), name: Array("b".utf8), to: 0)
    let a = try root.append(folder(2), name: Array("a".utf8), to: 0)
    let x = try root.append(folder(50, linked: true), name: Array("x".utf8), to: a)
    let d = try root.append(folder(60, linked: true), name: Array("d".utf8), to: c)
    let lister = listedByTheFirst ? x : b
    let content = try root.addDetached(folder(50, linked: true), name: Array("x".utf8))
    _ = try root.append(file(7, size: 100), name: Array("data".utf8), to: content)
    let inner = try root.append(folder(60, linked: true), name: Array("inner".utf8), to: content)
    let innerContent = try root.addDetached(folder(60, linked: true), name: Array("d".utf8))
    _ = try root.append(file(8, size: 10), name: Array("deep".utf8), to: innerContent)

    var fragment = Fragment(root: root)
    fragment.linkVisits = [x, b, d, inner].map {
        LinkVisit(node: $0, folder: id($0 == x || $0 == b ? 50 : 60), opened: true)
    }
    fragment.linkedContents = [(id(50), content), (id(60), innerContent)]
    #expect(lister == x || lister == b)

    let tree = try merged([fragment])

    let found = nodes(of: tree)
    #expect(
        Set(found.keys.map { String(decoding: $0, as: UTF8.self) })
            == ["", "a", "a/x", "a/x/data", "a/x/inner", "a/x/inner/deep", "b", "c", "c/d"])
    func flags(_ path: String) throws -> NodeFlags {
        tree.flags(of: try #require(node(path, in: tree)))
    }
    #expect(try flags("a/x") == [.directory, .hardLink])
    #expect(try flags("a/x/inner") == [.directory, .hardLink])
    #expect(try flags("b") == [.directory, .hardLink, .countedElsewhere])
    #expect(try flags("c/d") == [.directory, .hardLink, .countedElsewhere])
    #expect(tree.sizes(of: tree.root).logical == 110)
}

/// Açılamayan ilk yol klasörü tutmaz ve hatasını korur; açılmış bir sonraki yol tutar
/// A first path that could not be opened keeps its error and does not hold the folder; the next
/// opened path does
@Test func aPathThatCouldNotBeOpenedDoesNotHoldTheFolder() throws {
    var root = try builder("r", folder(1))
    var failed = folder(50, linked: true)
    failed.flags.insert(.permissionDenied)
    let a = try root.append(failed, name: Array("a".utf8), to: 0)
    let b = try root.append(folder(50, linked: true), name: Array("b".utf8), to: 0)
    var opened = folder(50, linked: true)
    opened.flags.insert(.readFailed)
    let c = try root.append(opened, name: Array("c".utf8), to: 0)
    let content = try root.addDetached(folder(50, linked: true), name: Array("b".utf8))
    _ = try root.append(file(7, size: 100), name: Array("data".utf8), to: content)
    var fragment = Fragment(root: root)
    fragment.linkVisits = [
        LinkVisit(node: a, folder: id(50), opened: false),
        LinkVisit(node: b, folder: id(50), opened: true),
        LinkVisit(node: c, folder: id(50), opened: false),
    ]
    fragment.linkedContents = [(id(50), content)]

    let tree = try merged([fragment])

    func flags(_ path: String) throws -> NodeFlags {
        tree.flags(of: try #require(node(path, in: tree)))
    }
    #expect(try flags("a") == [.directory, .hardLink, .permissionDenied, .sizeIsLowerBound])
    #expect(try flags("b") == [.directory, .hardLink])
    #expect(node("b/data", in: tree) != nil)
    // Sonraki yolun açma hatası gösterilmez: içerik başka yerde sayıldı
    // A later path's open error is not shown: the contents are counted elsewhere
    #expect(try flags("c") == [.directory, .hardLink, .countedElsewhere])
}

/// Devredilen işin kökü hedefine eklenir; parçaların sırası sonucu değiştirmez
/// The root of a job handed over is added to its target; the order of fragments does not matter
@Test func fragmentsJoinTheSameWayInAnyOrder() throws {
    var root = try builder("r", folder(1))
    let target = try root.append(folder(2), name: Array("sub".utf8), to: 0)
    _ = try root.append(file(3, size: 5), name: Array("f".utf8), to: 0)
    var proxy = folder(2)
    proxy.flags.insert(.readFailed)
    proxy.sizes.allocated = 4096
    var other = try builder("sub", proxy)
    let deeper = try other.append(folder(4), name: Array("deeper".utf8), to: 0)
    var third = Fragment(id: 2, builder: try builder("deeper", folder(4)))
    _ = try third.builder.append(file(5, size: 7), name: Array("g".utf8), to: 0)
    third.target = NodeRef(fragment: 1, index: deeper)
    var second = Fragment(id: 1, builder: other)
    second.target = NodeRef(fragment: 0, index: target)
    let fragments = [Fragment(root: root), second, third]

    for order in [fragments, fragments.reversed()] {
        let tree = try merged(order)

        let sub = try #require(node("sub", in: tree))
        #expect(tree.flags(of: sub) == [.directory, .readFailed, .sizeIsLowerBound])
        #expect(tree.sizes(of: sub) == NodeSizes(allocated: 4103, logical: 7))
        #expect(node("sub/deeper/g", in: tree) != nil)
        #expect(tree.sizes(of: tree.root) == NodeSizes(allocated: 4108, logical: 12))
    }
}
