import ScanCore
import Testing

@testable import ChartLayout

private let million: UInt64 = 1_000_000

private func grouping(_ sizes: [UInt64], pages: Int = 0) -> (FakeTree, FolderGrouping) {
    let tree = FakeTree(sizes.enumerated().map { .file("item \($0.offset)", $0.element) })
    return (tree, FolderGrouping(of: tree.root, in: tree, pages: pages))
}

private func expectWhole(_ tree: FakeTree, _ result: FolderGrouping) {
    let listed = result.items.reduce(0) { $0 + $1.size }
    #expect(listed + (result.group?.size ?? 0) == result.total)
    #expect(result.total == tree.sizes(of: tree.root).allocated)
    #expect(result.items.count + (result.group?.count ?? 0) == tree.children(of: tree.root).count)
    #expect(result.group.map { $0.count > 1 } ?? true)
    if let group = result.group {
        let listed = Set(result.items.map(\.node))
        let rest = tree.children(of: tree.root).filter { !listed.contains($0) }
        #expect(rest.contains(group.largest))
        #expect(
            tree.sizes(of: group.largest).allocated
                == rest.map { tree.sizes(of: $0).allocated }.max())
    }
}

@Test func twentyItemsAreAllSeparate() {
    let (tree, result) = grouping((1...20).map { $0 })
    #expect(result.items.count == 20)
    #expect(result.group == nil)
    expectWhole(tree, result)
}

@Test func twentyOneSmallItemsLeaveFiveSeparate() {
    let (tree, result) = grouping((1...21).map { $0 })
    #expect(result.items.map(\.size) == [21, 20, 19, 18, 17])
    #expect(result.group?.count == 16)
    expectWhole(tree, result)
}

@Test func bothLimitsMustBeMet() {
    // Yüzde 1 geçer ama 1 MB geçmez / Passes 1 % but not 1 MB
    let small = grouping(Array(repeating: 999_999, count: 30))
    #expect(small.1.items.count == 5)
    // 1 MB geçer ama yüzde 1 geçmez / Passes 1 MB but not 1 %
    let thin = grouping(
        Array(repeating: 1000 * million, count: 6) + Array(repeating: million, count: 30))
    #expect(thin.1.items.count == 6)
    expectWhole(small.0, small.1)
    expectWhole(thin.0, thin.1)
}

@Test func exactLimitsPass() {
    let sizes = Array(repeating: million, count: 6) + Array(repeating: 1, count: 30)
    #expect(grouping(sizes).1.items.count == 6)
}

@Test func moreThanTwentyPassingKeepsTwenty() {
    let (tree, result) = grouping(Array(repeating: 10 * million, count: 40))
    #expect(result.items.count == 20)
    #expect(result.group?.count == 20)
    #expect(result.group?.size == 200 * million)
    #expect(result.canShowMore)
    expectWhole(tree, result)
}

@Test func aGroupOfOneShowsTheItem() {
    let (tree, result) = grouping(Array(repeating: 10 * million, count: 21))
    #expect(result.items.count == 21)
    #expect(result.group == nil)
    expectWhole(tree, result)
}

@Test func aGroupOfOneIsShownEvenPastTheListingLimit() {
    let (tree, result) = grouping(
        Array(repeating: million, count: FolderGrouping.listingLimit + 1), pages: .max)
    #expect(result.items.count == FolderGrouping.listingLimit + 1)
    #expect(result.group == nil)
    #expect(!result.canShowMore)
    expectWhole(tree, result)
}

@Test func equalSizesAreOrderedByName() {
    let names = (0..<30).map { "name \($0 < 10 ? "0" : "")\($0)" }
    var generator = SeededGenerator(seed: 1)
    let tree = FakeTree(names.shuffled(using: &generator).map { .file($0, 5) })
    let result = FolderGrouping(of: tree.root, in: tree)
    #expect(result.items.map { tree.name(of: $0.node) } == Array(names.prefix(5)))
}

@Test func allZeroSizes() {
    let (tree, result) = grouping(Array(repeating: 0, count: 50))
    #expect(result.items.count == 5)
    #expect(result.group?.count == 45)
    #expect(result.group?.size == 0)
    #expect(result.total == 0)
    expectWhole(tree, result)
}

@Test func shuffledInputGivesTheSameResult() {
    var generator = SeededGenerator(seed: 2)
    let files: [FakeTree.Item] = (0..<500).map {
        .file("item \($0)", UInt64.random(in: 0...20, using: &generator) * million)
    }
    func names(_ items: [FakeTree.Item], pages: Int) -> [String] {
        let tree = FakeTree(items)
        return FolderGrouping(of: tree.root, in: tree, pages: pages).items
            .map { tree.name(of: $0.node) }
    }
    for pages in 0...3 {
        #expect(
            names(files, pages: pages) == names(files.shuffled(using: &generator), pages: pages))
    }
}

@Test func pagesContinueInOrderUpToTheLimit() {
    var generator = SeededGenerator(seed: 3)
    let sizes = (0..<2500).map { _ in UInt64.random(in: 0...50, using: &generator) * million }
    var previous: [SizedItem] = []
    for pages in 0...21 {
        let (tree, result) = grouping(sizes, pages: pages)
        #expect(Array(result.items.prefix(previous.count)) == previous)
        #expect(result.items.count <= FolderGrouping.listingLimit)
        expectWhole(tree, result)
        previous = result.items
    }
    #expect(previous.count == 2000)
    #expect(!grouping(sizes, pages: .max).1.canShowMore)
    let sorted = sizes.sorted(by: >)
    #expect(previous.map(\.size) == Array(sorted.prefix(2000)))
}

@Test func hugeSizesDoNotOverflow() {
    let (_, result) = grouping(Array(repeating: .max, count: 30))
    #expect(result.total == .max)
    #expect(result.items.count == 20)
    #expect(result.group?.count == 10)
}
