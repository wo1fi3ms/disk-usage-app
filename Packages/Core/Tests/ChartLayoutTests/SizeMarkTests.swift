import CoreGraphics
import Foundation
import ScanCore
import Testing

@testable import ChartLayout

@Test func aSizeIsWrittenInsideOnlyALargeEnoughCircle() {
    let tree = FakeTree([.file("big", 900_000_000_000)] + (0..<5).map { .file("s\($0)", 1) })
    let result = NodeLayout(
        of: tree.root, in: tree, size: CGSize(width: 900, height: 900), text: testText)
    for node in result.nodes where node.role != .centre {
        if node.sizeIsInside {
            #expect(node.radius >= NodeLayout.insideRadius)
            #expect(node.sizeText.frame.width <= 2 * node.radius)
            #expect(abs(node.sizeText.frame.midY - node.centre.y) < 0.001)
        } else {
            #expect(node.sizeText.frame.minY >= node.centre.y + node.radius - 0.001)
        }
    }
    #expect(result.nodes.contains { $0.role != .centre && $0.sizeIsInside })
    #expect(result.nodes.contains { !$0.sizeIsInside })
}

@Test func aLayoutCanCallANodeByAnotherName() {
    let tree = FakeTree([.file("disk", 5_000_000)])
    let result = NodeLayout(
        of: tree.root, in: tree, size: NodeLayout.minimumSize, text: testText,
        name: { _ in "Other" })
    #expect(result.nodes.allSatisfy { $0.name.text == "Other" })
}

private struct Flagged: TreeReading {
    let base: FakeTree
    let marked: [NodeID: NodeFlags]

    var rootPath: String { base.rootPath }
    var root: NodeID { base.root }
    func parent(of node: NodeID) -> NodeID? { base.parent(of: node) }
    func children(of node: NodeID) -> [NodeID] { base.children(of: node) }
    func name(of node: NodeID) -> String { base.name(of: node) }
    func sizes(of node: NodeID) -> NodeSizes { base.sizes(of: node) }
    func flags(of node: NodeID) -> NodeFlags { marked[node] ?? [] }
    func identity(of node: NodeID) -> NodeIdentity { base.identity(of: node) }
    func volumeID(of node: NodeID) -> UUID? { nil }
}

@Test func aSizeMarkSaysHowWellTheSizeIsKnown() {
    let base = FakeTree([.file("a", 5), .file("b", 0), .file("c", 0), .file("d", 0)])
    let nodes = base.children(of: base.root)
    let tree = Flagged(
        base: base,
        marked: [
            base.root: .sizeIsLowerBound, nodes[0]: .sizeIsLowerBound,
            nodes[1]: .sizeIsLowerBound, nodes[2]: .mountPoint,
            nodes[3]: [.mountPoint, .otherSystemData],
        ])

    #expect(SizeMark(of: nodes[0], in: tree) == .atLeast)
    #expect(SizeMark(of: nodes[1], in: tree) == .unknown)
    #expect(SizeMark(of: nodes[2], in: tree) == .unknown)
    #expect(SizeMark(of: nodes[3], in: tree) == .exact)

    let rest = { (drawn: Set<NodeID>, size: UInt64) in
        SizeMark(restOf: base.root, drawn: drawn, size: size, in: tree)
    }
    // Eksik öğeler grubun dışındaysa grup tamdır / Whole when the missing items are not in it
    #expect(rest([nodes[0], nodes[1]], 10) == .exact)
    #expect(rest([nodes[0]], 10) == .atLeast)
    #expect(rest([nodes[0]], 0) == .unknown)
}
