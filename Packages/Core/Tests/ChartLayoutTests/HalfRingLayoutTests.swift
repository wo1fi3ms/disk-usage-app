import CoreGraphics
import ScanCore
import Testing

@testable import ChartLayout

private let panel = CGSize(width: 352, height: 390)

private func layout(_ tree: FakeTree) -> HalfRingLayout {
    HalfRingLayout(of: tree.root, in: tree, size: panel)
}

private func expectSound(_ tree: FakeTree, _ result: HalfRingLayout) {
    #expect(result.rings.count <= HalfRingLayout.ringLimit)
    #expect(result.arcCount <= HalfRingLayout.arcLimit)
    if result.total > 0 {
        let first = result.rings[0]
        #expect(first.first?.start == 0)
        #expect(first.last?.end == .pi)
        #expect(abs(first.reduce(0) { $0 + $1.end - $1.start } - .pi) < 1e-9)
    } else {
        #expect(result.rings.isEmpty)
    }
    for (depth, ring) in result.rings.enumerated() {
        var edge = 0.0
        for arc in ring {
            #expect(arc.start >= edge)
            #expect(arc.end > arc.start)
            #expect(arc.size > 0)
            edge = arc.end
            #expect((arc.parent == nil) == (depth == 0))
            if depth > 0, let parent = arc.parent {
                let outer = result.rings[depth - 1][parent]
                #expect(arc.start >= outer.start && arc.end <= outer.end)
            }
            if case .group(_, let group) = arc.content {
                #expect(group.count > 1)
                #expect(group.size == arc.size)
            }
        }
        #expect(edge <= .pi)
    }
}

@Test func arcsAreSoundForRandomTrees() {
    var generator = SeededGenerator(seed: 7)
    for _ in 0..<200 {
        let tree = FakeTree(randomItems(&generator, depth: 0))
        expectSound(tree, layout(tree))
    }
}

@Test func emptyAndZeroFoldersHaveNoArcs() {
    for tree in [FakeTree([]), FakeTree([.file("a", 0), .file("b", 0)])] {
        let result = layout(tree)
        #expect(result.rings.isEmpty)
        #expect(result.hit(at: CGPoint(x: 100, y: 200)) == nil)
    }
}

@Test func itemsOfSizeZeroGetNoArc() {
    let tree = FakeTree([.file("a", 5), .file("b", 0), .file("c", 0)])
    let result = layout(tree)
    #expect(result.rings.count == 1)
    #expect(result.rings[0].count == 1)
    expectSound(tree, result)
}

@Test func narrowArcsJoinTheGroup() {
    let tree = FakeTree(
        [.file("big", 1_000_000_000)] + (0..<10).map { .file("small \($0)", 2_000_000) })
    let result = layout(tree)
    #expect(result.rings[0].map(\.role) == [.largest, .group])
    let rest = ItemGroup(count: 10, size: 20_000_000, largest: tree.children(of: tree.root)[1])
    #expect(result.rings[0][1].content == .group(folder: tree.root, rest))
    expectSound(tree, result)
}

@Test func aSingleNarrowItemIsShownItself() {
    let tree = FakeTree([.file("big", 1_000_000_000), .file("small", 1)])
    let result = layout(tree)
    #expect(result.rings[0].map(\.role) == [.largest, .firstLevel])
    expectSound(tree, result)
}

@Test func emptyItemsDoNotMakeAGroupWithASingleItem() {
    let few = FakeTree([.file("big", 1_000_000_000), .file("small", 1), .file("none", 0)])
    // 20'den çok öğede boyutlu tek küçük öğe grubun başında kalır
    // With more than 20 items the one small item with a size heads the group
    let many = FakeTree(
        (0..<5).map { .file("big \($0)", 1_000_000_000) } + [.file("small", 1)]
            + (0..<20).map { .file("none \($0)", 0) })
    for (tree, arcs) in [(few, 2), (many, 6)] {
        let result = layout(tree)
        #expect(result.rings[0].count == arcs)
        #expect(!result.rings[0].contains { $0.role == .group })
        #expect(result.rings[0].last?.size == 1)
        expectSound(tree, result)
    }
}

@Test func largestMarksFollowTheLargestChain() {
    let tree = FakeTree([
        .folder("a", [.folder("aa", [.file("x", 60)]), .file("ab", 30)]),
        .folder("b", [.file("ba", 50)]),
    ])
    let result = layout(tree)
    let marked = result.rings.map { ring in
        ring.filter { $0.role == .largest }.map {
            if case .item(let node) = $0.content { tree.name(of: node) } else { "" }
        }
    }
    #expect(marked == [["a"], ["aa"], []])
}

@Test func deepTreesStopAtSixRings() {
    var item = FakeTree.Item.file("leaf", 10)
    for level in 0..<50 {
        item = .folder("level \(level)", [item])
    }
    let tree = FakeTree([item])
    let result = layout(tree)
    #expect(result.rings.count == 6)
    expectSound(tree, result)
}

@Test func ringsPastTheArcLimitAreLeftOut() {
    let tree = FakeTree(
        (0..<10).map { outer in
            .folder("f\(outer)", (0..<15).map { .file("g\($0)", 10_000_000) })
        })
    let result = HalfRingLayout(of: tree.root, in: tree, size: panel, arcLimit: 100)
    #expect(result.rings.count == 1)
}

@Test func arcHitTestingMatchesBruteForce() {
    var generator = SeededGenerator(seed: 8)
    var checked = 0
    for _ in 0..<40 {
        let tree = FakeTree(randomItems(&generator, depth: 0))
        let result = layout(tree)
        for _ in 0..<1000 {
            let point = CGPoint(
                x: Double.random(in: -10...362, using: &generator),
                y: Double.random(in: -10...400, using: &generator))
            let x = point.x - result.centre.x
            let y = result.centre.y - point.y
            let radius = (x * x + y * y).squareRoot()
            let angle = Double.pi - atan2(y, x)
            var expected: ChartContent?
            for (depth, ring) in result.rings.enumerated() where y >= 0 {
                let inner = result.innerRadius + Double(depth) * result.ringWidth
                guard radius >= inner, radius < inner + result.ringWidth else { continue }
                for arc in ring where angle >= arc.start && angle < arc.end {
                    expected = arc.content
                }
            }
            #expect(result.hit(at: point) == expected)
            checked += expected == nil ? 0 : 1
        }
    }
    #expect(checked > 1000)
}

@Test func theEndsOfTheBaseBelongToTheFan() {
    let tree = FakeTree([.file("a", 5), .file("b", 3)])
    let result = layout(tree)
    let radius = result.innerRadius + result.ringWidth / 2
    let left = CGPoint(x: result.centre.x - radius, y: result.centre.y)
    let right = CGPoint(x: result.centre.x + radius, y: result.centre.y)
    #expect(result.position(at: left)?.index == 0)
    #expect(result.position(at: right)?.index == 1)
}
