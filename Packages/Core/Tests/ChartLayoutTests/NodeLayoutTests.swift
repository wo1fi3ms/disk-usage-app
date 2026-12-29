import CoreGraphics
import ScanCore
import Testing

@testable import ChartLayout

private func layout(_ tree: FakeTree, size: CGSize = NodeLayout.minimumSize) -> NodeLayout {
    NodeLayout(of: tree.root, in: tree, size: size, text: testText)
}

/// Daire çemberi ve etiket dikdörtgeni; merkez düğümün etiketi dairenin içindedir
/// Circle and label rectangles; the centre's labels lie inside its circle
private func expectNoOverlap(_ result: NodeLayout) {
    let panel = CGRect(origin: .zero, size: result.size).insetBy(dx: -0.001, dy: -0.001)
    func circleMeets(_ node: ChartNode, _ rect: CGRect) -> Bool {
        let x = min(max(node.centre.x, rect.minX), rect.maxX)
        let y = min(max(node.centre.y, rect.minY), rect.maxY)
        return hypot(x - node.centre.x, y - node.centre.y) < node.radius - 0.001
    }
    for (index, node) in result.nodes.enumerated() {
        let labels = [node.name.frame, node.sizeText.frame]
        #expect(node.radius >= NodeLayout.minimumRadius)
        #expect(
            panel.contains(
                CGRect(
                    x: node.centre.x - node.radius, y: node.centre.y - node.radius,
                    width: 2 * node.radius, height: 2 * node.radius)))
        for label in labels {
            #expect(panel.contains(label))
        }
        for other in result.nodes.dropFirst(index + 1) {
            let distance = hypot(node.centre.x - other.centre.x, node.centre.y - other.centre.y)
            #expect(distance >= node.radius + other.radius)
            for label in labels {
                #expect(!circleMeets(other, label))
                for otherLabel in [other.name.frame, other.sizeText.frame] {
                    #expect(!label.insetBy(dx: 0.001, dy: 0.001).intersects(otherLabel))
                }
            }
            for otherLabel in [other.name.frame, other.sizeText.frame] {
                #expect(!circleMeets(node, otherLabel))
            }
        }
    }
}

private func fullTree(size: (Int) -> UInt64, name: (Int) -> String = { "item \($0)" }) -> FakeTree {
    FakeTree(
        (0..<30).map { number in
            .folder(
                name(number),
                (0..<3).map { .file(name(100 + $0), size(number)) })
        })
}

@Test func theSmallestPanelHoldsEveryCase() {
    var long = String(repeating: "a", count: 255)
    long.replaceSubrange(long.startIndex...long.startIndex, with: "b")
    let cases = [
        fullTree(size: { _ in 5_000_000 }),
        fullTree(size: { $0 == 0 ? 1_000_000_000_000 : 1_000 }),
        fullTree(size: { UInt64($0) * 1_000_000 }, name: { _ in long }),
        fullTree(size: { _ in 0 }),
        fullTree(size: { _ in .max }),
        FakeTree([]),
        FakeTree([.file("only", 7_000_000)]),
        FakeTree([.folder("only", [.file("a", 1), .file("b", 1)])], name: long),
        FakeTree((0..<7).map { .folder("f\($0)", [.file("a", 9), .file("b", 9)]) }),
    ]
    for tree in cases {
        for size in [
            NodeLayout.minimumSize, CGSize(width: 900, height: 390),
            CGSize(width: 352, height: 900), CGSize(width: 1400, height: 1100),
        ] {
            expectNoOverlap(layout(tree, size: size))
        }
    }
}

@Test func randomTreesDoNotOverlap() {
    var generator = SeededGenerator(seed: 4)
    for _ in 0..<200 {
        let tree = FakeTree(randomItems(&generator, depth: 0))
        let size = CGSize(
            width: Double.random(in: 352...1200, using: &generator),
            height: Double.random(in: 390...1000, using: &generator))
        expectNoOverlap(layout(tree, size: size))
    }
}

@Test func sameContentGivesTheSamePicture() {
    var generator = SeededGenerator(seed: 5)
    let files: [FakeTree.Item] = (0..<40).map {
        .file("item \($0)", UInt64($0 % 4) * 3_000_000)
    }
    func picture(_ items: [FakeTree.Item]) -> [String] {
        layout(FakeTree(items)).nodes.map {
            "\($0.name.text) \($0.centre) \($0.radius) \($0.role)"
        }
    }
    #expect(picture(files) == picture(files.shuffled(using: &generator)))
}

@Test func structureAndRoles() {
    let tree = fullTree(size: { UInt64(40 - $0) * 10_000_000 })
    let result = layout(tree)
    #expect(result.nodes.count == 1 + 6 + 12 + 1)
    #expect(result.nodes[0].role == .centre)
    #expect(result.nodes.filter { $0.depth == 1 }.count == 7)
    #expect(result.nodes.filter { $0.role == .largest }.map(\.depth) == [1, 2])
    // Gruptaki en büyük, 7. sıradaki öğedir / The largest in the group is the 7th item
    let seventh = tree.children(of: tree.root)[6]
    let rest = ItemGroup(
        count: 24,
        size: tree.sizes(of: tree.root).allocated
            - result.nodes.filter { $0.depth == 1 && $0.role != .group }.reduce(0) { $0 + $1.size },
        largest: seventh)
    #expect(result.nodes.last?.content == .group(folder: tree.root, rest))
    let items = result.nodes.filter { $0.depth == 1 }
    #expect(items.reduce(0) { $0 + $1.size } == result.nodes[0].size)
}

@Test func sevenItemsNeedNoGroup() {
    let tree = FakeTree(
        (1...7).map { number in
            .folder("item \(number)", [.file("a", UInt64(number)), .file("b", 1)])
        })
    let result = layout(tree)
    #expect(result.nodes.filter { $0.depth == 1 }.count == 7)
    #expect(!result.nodes.contains { $0.role == .group })
    expectNoOverlap(result)
}

@Test func areaFollowsSize() {
    let tree = FakeTree([
        .file("a", 400_000_000), .file("b", 100_000_000), .file("c", 500_000_000),
    ])
    let nodes = layout(tree).nodes
    let area = nodes.dropFirst().map { $0.radius * $0.radius / Double($0.size) }
    for value in area {
        #expect(abs(value - area[0]) < 1e-12)
    }
}

@Test func longNamesAreShortenedInTheMiddle() {
    let fitted = LabelFitting.fit("abcdefghijklmnop", width: 63, measure: testText.measure)
    #expect(fitted == "abcd…mnop")
    #expect(LabelFitting.fit("a\nb", width: 63, measure: testText.measure) == "a b")
    #expect(LabelFitting.fit("abc", width: 1, measure: testText.measure) == "")
}

@Test func numbersAreNeverCut() {
    let tree = FakeTree((0..<200).map { .file("item \($0)", 1_000_000) })
    let group = layout(tree).nodes.last
    #expect(group?.name.text == "+195")
    #expect(group?.sizeText.text == "195 MB")
    let wide = layout(tree, size: CGSize(width: 1400, height: 390)).nodes.last
    #expect(wide?.name.text == "195 smaller items")
}

@Test func resizingEqualsANewLayout() {
    var generator = SeededGenerator(seed: 9)
    let tree = FakeTree(randomItems(&generator, depth: 0))
    let size = CGSize(width: 700, height: 500)
    #expect(layout(tree).resized(to: size, text: testText).nodes == layout(tree, size: size).nodes)
    let ring = HalfRingLayout(of: tree.root, in: tree, size: NodeLayout.minimumSize)
    let resized = ring.resized(to: size)
    let fresh = HalfRingLayout(of: tree.root, in: tree, size: size)
    #expect(resized.rings == fresh.rings)
    #expect(resized.centre == fresh.centre)
    #expect(resized.ringWidth == fresh.ringWidth)
}

@Test func directionControlsAreDropped() {
    let name = "photo\u{202E}gpj.app"
    #expect(LabelFitting.fit(name, width: 500, measure: testText.measure) == "photogpj.app")
}

@Test func nodeHitTestingMatchesBruteForce() {
    var generator = SeededGenerator(seed: 6)
    let tree = fullTree(size: { UInt64($0 + 1) * 4_000_000 })
    let result = layout(tree, size: CGSize(width: 500, height: 450))
    var checked = 0
    for _ in 0..<20_000 {
        let point = CGPoint(
            x: Double.random(in: -20...520, using: &generator),
            y: Double.random(in: -20...470, using: &generator))
        let expected = result.nodes.first {
            let x = $0.centre.x - point.x
            let y = $0.centre.y - point.y
            return x * x + y * y <= $0.radius * $0.radius
        }
        #expect(result.hit(at: point) == expected?.content)
        checked += expected == nil ? 0 : 1
    }
    #expect(checked > 200)
    #expect(result.hit(at: result.nodes[0].centre) == .item(tree.root))
}
