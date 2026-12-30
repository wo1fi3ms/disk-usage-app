import ChartLayout
import CoreGraphics
import Foundation
import ScanCore
import Synchronization
import Testing

@testable import BrowseCore

private typealias Item = MadeUpTree.Item

private let panel = CGSize(width: 352, height: 390)
private let ringPanel = CGSize(width: 352, height: 176)

private var text: ChartText {
    ChartText(
        measure: { CGSize(width: Double($0.count) * 7, height: 15) },
        groupName: { "\($0) smaller items" },
        shortGroupName: { "+\($0)" },
        size: { bytes, mark in
            switch mark {
            case .exact: ["\(bytes)"]
            case .atLeast: ["at least \(bytes)", "≥ \(bytes)"]
            case .unknown: ["—"]
            }
        })
}

@MainActor
private func model(_ tree: some TreeReading) -> BrowserModel {
    BrowserModel(tree: tree, rootName: "Made up")
}

@MainActor
private func scene(_ kind: ChartKind, _ browser: BrowserModel) -> ChartScene {
    ChartScene.make(
        kind, of: browser, size: kind == .nodes ? panel : ringPanel, text: text,
        otherDataName: "Other data")
}

/// Öğenin ortasında bir nokta / A point in the middle of an element
private func point(_ scene: ChartScene, _ index: Int) -> CGPoint {
    switch scene.elements[index].shape {
    case .circle(let centre, _):
        return centre
    case .arc(let start, let end, let inner, let outer):
        let angle = (start + end) / 2
        let radius = (inner + outer) / 2
        let centre = scene.fan!.centre
        return CGPoint(x: centre.x - radius * cos(angle), y: centre.y - radius * sin(angle))
    }
}

private func element(_ scene: ChartScene, _ node: NodeID) -> Int? {
    scene.index(of: .item(node))
}

private func group(_ scene: ChartScene, of folder: NodeID) -> Int? {
    scene.elements.firstIndex {
        if case .group(let owner, _) = $0.content {
            return owner == folder
        }
        return false
    }
}

/// Bir noktaya tıklamak: isabet, iş ve işin yapılması
/// A click at a point: the hit, the action and carrying it out
@MainActor
private func click(_ scene: ChartScene, at point: CGPoint, _ browser: BrowserModel) {
    guard let index = scene.index(at: point) else {
        Issue.record("nothing at \(point)")
        return
    }
    scene.action(for: index, in: browser)?.perform(on: browser)
}

private let disk = MadeUpTree([
    .folder(
        "Films", [],
        [
            .folder("Trips", [], [.file("coast.mov", 30_000_000), .file("hill.mov", 9_000_000)]),
            .file("concert.mp4", 20_000_000),
        ]),
    .folder("Music", [], [.file("songs", 25_000_000)]),
    .file("notes.txt", 5_000_000),
])

@MainActor @Test(arguments: ChartKind.allCases)
func aClickSelectsTheItemInTheListAndOpensItsParents(kind: ChartKind) {
    let browser = model(disk)
    let chart = scene(kind, browser)
    let trips = disk.node("Films", "Trips")
    let index = element(chart, trips)!

    click(chart, at: point(chart, index), browser)

    #expect(browser.selection == .item(trips))
    #expect(browser.expanded.contains(disk.node("Films")))
    #expect(browser.scrollRequest?.row == .item(trips))
    #expect(browser.shownFolder == trips)
}

@MainActor @Test(arguments: ChartKind.allCases)
func aSelectionInTheListIsFramedInTheChart(kind: ChartKind) {
    let browser = model(disk)
    let notes = disk.node("notes.txt")
    browser.select(.item(notes))
    let chart = scene(kind, browser)

    #expect(chart.folder == disk.root)
    #expect(chart.framedIndex(in: browser) == element(chart, notes))
    #expect(element(chart, notes) != nil)
}

@MainActor @Test func aSelectedFolderIsTheCentreAndHasNoArcOfItsOwn() {
    let browser = model(disk)
    browser.select(.item(disk.node("Films")))

    let nodes = scene(.nodes, browser)
    let ring = scene(.ring, browser)

    #expect(nodes.folder == disk.node("Films"))
    #expect(nodes.framedIndex(in: browser) == 0)
    #expect(nodes.elements[0].role == .centre)
    #expect(ring.framedIndex(in: browser) == nil)
}

@MainActor @Test(arguments: ChartKind.allCases)
func aSelectedFileShowsItsFolderWithTheFileFramed(kind: ChartKind) {
    let browser = model(disk)
    let file = disk.node("Films", "concert.mp4")
    browser.reveal(file)

    let chart = scene(kind, browser)

    #expect(chart.folder == disk.node("Films"))
    #expect(chart.framedIndex(in: browser) == element(chart, file))
}

@MainActor @Test func theCentreLeadsToTheParentFolder() {
    let browser = model(disk)
    let trips = disk.node("Films", "Trips")
    browser.reveal(trips)
    var chart = scene(.nodes, browser)

    click(chart, at: point(chart, 0), browser)
    #expect(browser.selection == .item(disk.node("Films")))

    chart = scene(.nodes, browser)
    click(chart, at: point(chart, 0), browser)
    #expect(browser.selection == .item(disk.root))

    // Kökün üstü yoktur / The root has no parent
    chart = scene(.nodes, browser)
    click(chart, at: point(chart, 0), browser)
    #expect(browser.selection == .item(disk.root))
}

private let crowded = MadeUpTree([
    .folder(
        "Caches", [],
        [.file("index", 400_000_000)] + smallFiles(60, size: 900_000, prefix: "clip"))
])

@MainActor @Test(arguments: ChartKind.allCases)
func aClickOnAGroupOpensItInTheList(kind: ChartKind) {
    let browser = model(crowded)
    let caches = crowded.node("Caches")
    browser.select(.item(caches))
    let chart = scene(kind, browser)
    let index = group(chart, of: caches)!
    guard case .group(_, let rest) = chart.elements[index].content else {
        return
    }

    click(chart, at: point(chart, index), browser)

    #expect(browser.selection == .item(caches))
    #expect(browser.expanded.contains(caches))
    #expect(browser.scrollRequest?.row == .item(rest.largest))
    #expect(browser.rows(of: caches).contains(.item(rest.largest)))
}

/// Dış halkadaki grup, gösterilen klasörün değil kendi klasörünündür
/// A group in an outer ring belongs to its own folder, not to the shown one
@MainActor @Test func aGroupOfAnOuterRingOpensItsOwnFolder() {
    let browser = model(crowded)
    let caches = crowded.node("Caches")
    let chart = scene(.ring, browser)
    let index = group(chart, of: caches)!
    #expect(chart.elements[index].level == 2)

    click(chart, at: point(chart, index), browser)

    #expect(browser.selection == .item(caches))
    #expect(browser.expanded.contains(caches))
}

@MainActor @Test(arguments: ChartKind.allCases)
func aFileWithoutAShapeOfItsOwnFramesItsGroup(kind: ChartKind) {
    let browser = model(crowded)
    let caches = crowded.node("Caches")
    browser.reveal(crowded.node("Caches", "clip 00040"))

    let chart = scene(kind, browser)

    #expect(chart.framedIndex(in: browser) == group(chart, of: caches))

    // Listenin grup satırı da grafiğin grubunu seçili gösterir
    // The list's group row also frames the chart's group
    browser.select(.group(folder: caches))
    #expect(chart.framedIndex(in: browser) == group(chart, of: caches))
}

@MainActor @Test(arguments: ChartKind.allCases)
func anEmptyFolderSaysSo(kind: ChartKind) {
    let tree = MadeUpTree([.folder("Empty"), .file("a", 1)])
    let browser = model(tree)
    browser.select(.item(tree.node("Empty")))

    let chart = scene(kind, browser)

    #expect(chart.folder == tree.node("Empty"))
    #expect(chart.note == .empty)
    #expect(chart.elements.count == (kind == .nodes ? 1 : 0))
}

@MainActor @Test func aFolderWithOneItemHasOneNodeAndAWholeArc() {
    let tree = MadeUpTree([.file("only", 7_000_000)])
    let browser = model(tree)

    #expect(scene(.nodes, browser).elements.count == 2)
    let ring = scene(.ring, browser)
    guard case .arc(let start, let end, _, _) = ring.elements.first?.shape else {
        Issue.record("no arc")
        return
    }
    #expect(ring.elements.count == 1 && start == 0 && end == .pi)
    #expect(ring.elements[0].share == 1)
}

@MainActor @Test func sizesOfZeroGiveNodesButNoArcs() {
    let tree = MadeUpTree([.file("a", 0), .file("b", 0)])
    let browser = model(tree)

    let nodes = scene(.nodes, browser)
    #expect(nodes.elements.count == 3)
    #expect(!nodes.hasLargest)
    let ring = scene(.ring, browser)
    #expect(ring.elements.isEmpty)
    #expect(ring.note == .takesNoSpace)
    #expect(ring.index(at: CGPoint(x: 100, y: 100)) == nil)
}

private let states = MadeUpTree(
    [
        .folder(
            "Mail", [.privacyDenied, .sizeIsLowerBound], [.file("index", 30_000_000)]),
        .folder("Locked", [.permissionDenied, .sizeIsLowerBound]),
        .folder("Drive", [.mountPoint]),
        .file("clones", 28_000_000, .mayShareBlocks),
        .file("copy", 28_000_000, [.countedElsewhere, .countedAsCopy]),
        .folder("Other", [.mountPoint, .otherSystemData], [.file("swap", 12_000_000)]),
    ], flags: [.sizeIsLowerBound])

private func folders(of tree: MadeUpTree) -> [NodeID] {
    var found = [tree.root]
    var next = 0
    while next < found.count {
        found += tree.children(of: found[next]).filter { tree.flags(of: $0).contains(.directory) }
        next += 1
    }
    return found
}

/// Grafikteki her boyut ve pay listeninkidir; grup, klasörde tek tek çizilenlerden kalandır
/// Every size and share in a chart is the list's; a group is what is left of the folder after
/// the items drawn one by one
@MainActor @Test(arguments: ChartKind.allCases)
func aChartNeverDisagreesWithTheList(kind: ChartKind) {
    for tree in [states, disk, crowded] {
        let browser = model(tree)
        for folder in folders(of: tree) {
            browser.select(.item(folder))
            let chart = scene(kind, browser)
            #expect(chart.folder == folder)
            for element in chart.elements {
                switch element.content {
                case .item(let node):
                    let row = browser.row(.item(node))
                    #expect(element.size == row.size)
                    #expect((element.mark == .unknown) == row.isSizeUnknown)
                    #expect((element.mark != .exact) == (row.isLowerBound || row.isSizeUnknown))
                    #expect(element.states == row.states)
                    #expect(element.share == (element.role == .centre ? nil : row.share))
                case .group(let owner, let rest):
                    let drawn = Set(
                        chart.elements.compactMap { other -> NodeID? in
                            guard case .item(let node) = other.content,
                                tree.parent(of: node) == owner
                            else {
                                return nil
                            }
                            return node
                        })
                    let others = tree.children(of: owner).filter { !drawn.contains($0) }
                    let left = others.reduce(0) { $0 + tree.sizes(of: $1).allocated }
                    let whole = browser.row(.item(owner)).size
                    #expect(rest.count == others.count)
                    #expect(element.size == left)
                    #expect(element.share == (whole == 0 ? 0 : Double(left) / Double(whole)))
                }
            }
            let row = browser.row(.item(folder))
            #expect(chart.folderSize == row.size)
            #expect((chart.folderMark != .exact) == (row.isLowerBound || row.isSizeUnknown))
        }
    }
}

@MainActor @Test func unreadAndCopiedItemsAreShownAsTheListShowsThem() {
    let browser = model(states)
    let nodes = scene(.nodes, browser)
    let ring = scene(.ring, browser)
    func node(_ name: String) -> ChartElement? {
        element(nodes, states.node(name)).map { nodes.elements[$0] }
    }

    #expect(node("Mail")?.pattern == .notRead)
    #expect(node("Mail")?.role == .largest)
    // Uzunu sığmazsa kısa biçim / The short form when the long one does not fit
    #expect(node("Mail")?.sizeText?.text == "≥ 30000000")
    #expect(node("Locked")?.mark == .unknown)
    #expect(node("Locked")?.sizeText?.text == "—")
    #expect(node("clones")?.isDotted == true)
    #expect(node("Other")?.name == "Other data")
    #expect(node("Drive")?.mark == .unknown)
    // Kopyanın boyutu 0'dır, yayı yoktur / A copy has size 0 and no arc
    #expect(element(ring, states.node("copy")) == nil)
    #expect(element(ring, states.node("Locked")) == nil)
    #expect(nodes.folderMark == .atLeast)
}

@MainActor @Test(arguments: ChartKind.allCases)
func aGroupThatHoldsAMissingSizeIsAMinimum(kind: ChartKind) {
    let tree = MadeUpTree(
        [.file("big", 900_000_000)]
            + [.folder("private", [.privacyDenied, .sizeIsLowerBound], [.file("x", 100)])]
            + smallFiles(30), flags: [.sizeIsLowerBound])
    let browser = model(tree)
    let chart = scene(kind, browser)

    let rest = chart.elements[group(chart, of: tree.root)!]

    #expect(rest.mark == .atLeast)
    #expect(rest.states == [.partlyRead])
}

@MainActor @Test func theNodeOrderIsTheListOrder() {
    // Grup, toplamı küçük öğeden büyük olduğu için onun önündedir
    // The group comes before the smaller item, as its total is larger
    let tree = MadeUpTree(
        (0..<6).map { .folder("large \($0)", [], [.file("in", 50_000_000 - UInt64($0))]) }
            + [.file("seventh", 2_000_000)] + smallFiles(30, size: 500_000))
    let browser = model(tree)
    let chart = scene(.nodes, browser)

    let order = chart.order.map { chart.elements[$0] }
    let names = order.map { $0.role == .group ? "group" : $0.name }

    #expect(names[0] == "Made up")
    #expect(Array(names[1...4]) == ["large 0", "in", "large 1", "in"])
    #expect(names.last == "group")
    let firstLevel = order.filter { $0.level == 1 }.map(\.size)
    #expect(firstLevel == firstLevel.sorted(by: >))
    #expect(chart.neighbour(of: nil, .right) == 0)
    #expect(chart.neighbour(of: 0, .left) == 0)
    #expect(chart.neighbour(of: 0, .down) == chart.order[1])
}

@MainActor @Test func arrowsMoveAlongAndAcrossTheRings() {
    let browser = model(disk)
    let chart = scene(.ring, browser)
    let films = element(chart, disk.node("Films"))!
    let trips = element(chart, disk.node("Films", "Trips"))!
    let coast = element(chart, disk.node("Films", "Trips", "coast.mov"))!

    #expect(chart.neighbour(of: films, .up) == trips)
    #expect(chart.neighbour(of: trips, .up) == coast)
    #expect(chart.neighbour(of: coast, .down) == trips)
    #expect(chart.neighbour(of: films, .down) == films)
    #expect(chart.neighbour(of: films, .right) == element(chart, disk.node("Music")))
    #expect(chart.neighbour(of: films, .left) == films)
}

@MainActor @Test(arguments: ChartKind.allCases)
func everyElementIsHitInItsMiddle(kind: ChartKind) {
    for tree in [disk, crowded, states] {
        let chart = scene(kind, model(tree))
        for index in chart.elements.indices {
            #expect(chart.index(at: point(chart, index)) == index)
        }
        #expect(chart.index(at: CGPoint(x: -10, y: -10)) == nil)
    }
}

@MainActor @Test func aLabelIsATargetToo() {
    let chart = scene(.nodes, model(disk))
    let node = element(chart, disk.node("Music"))!
    let label = chart.elements[node].nameText!.frame

    #expect(chart.index(at: CGPoint(x: label.midX, y: label.midY)) == node)
}

@MainActor @Test func aShallowFolderCutsTheEmptyRings() {
    let shallow = scene(.ring, model(MadeUpTree([.file("a", 5_000_000)])))
    let fan = shallow.fan!

    // 3 halkalık yer: boşluk 0,3R, halka 0,7R/6 / Room for 3 rings: hole 0.3R, ring 0.7R/6
    #expect(abs(shallow.size.height - ringPanel.height * 0.65) < 0.001)
    #expect(fan.centre.y == shallow.size.height)
}

// MARK: Değişen ağaç / A changing tree

/// Öğeleri çıkarılabilen uydurma ağaç, `TreeOverlay` gibi
/// A made-up tree items can be taken out of, like `TreeOverlay`
private struct ShrinkingTree: RemovableTree {
    let base: MadeUpTree
    var removed: Set<NodeID> = []

    init(_ base: MadeUpTree) {
        self.base = base
    }

    func contains(_ node: NodeID) -> Bool {
        var current: NodeID? = node
        while let next = current {
            if removed.contains(next) {
                return false
            }
            current = base.parent(of: next)
        }
        return true
    }

    func removing(_ nodes: [NodeID]) -> any RemovableTree {
        var tree = self
        tree.removed.formUnion(nodes)
        return tree
    }

    var rootPath: String { base.rootPath }
    var root: NodeID { base.root }
    func parent(of node: NodeID) -> NodeID? { base.parent(of: node) }
    func children(of node: NodeID) -> [NodeID] { base.children(of: node).filter(contains) }
    func name(of node: NodeID) -> String { base.name(of: node) }
    func sizes(of node: NodeID) -> NodeSizes {
        var sizes = base.sizes(of: node)
        // Çıkarılmış klasörün içindeki yeniden düşülmez
        // What lies in a removed folder is not taken off again
        for gone in removed where base.parent(of: gone).map(contains) == true {
            var above = base.parent(of: gone)
            while let folder = above {
                if folder == node {
                    sizes.allocated -= base.sizes(of: gone).allocated
                }
                above = base.parent(of: folder)
            }
        }
        return sizes
    }
    func flags(of node: NodeID) -> NodeFlags { base.flags(of: node) }
    func identity(of node: NodeID) -> NodeIdentity { base.identity(of: node) }
    func volumeID(of node: NodeID) -> UUID? { nil }
}

/// Çöp Sepeti'ne taşımanın modelde yaptığı / What a move to the Trash does to the model
@MainActor
private func move(_ nodes: [NodeID], in browser: BrowserModel) throws {
    browser.apply(try #require(BrowserModel.removal(of: nodes, from: browser.tree)))
}

@MainActor @Test(arguments: ChartKind.allCases)
func afterAMoveTheChartHasNothingOfTheMovedItemAndTheNewSizes(kind: ChartKind) throws {
    let browser = model(ShrinkingTree(disk))
    let cache = ChartSceneCache()
    func chart() -> ChartScene {
        cache.scene(kind, of: browser, size: panel, text: text, otherDataName: "Other data")
    }
    let films = disk.node("Films")
    let coast = disk.node("Films", "Trips", "coast.mov")
    let before = chart()
    #expect(element(before, coast) != nil || kind == .nodes)
    #expect(before.elements[element(before, films)!].size == 59_000_000)

    try move([coast], in: browser)

    let after = chart()
    #expect(element(after, coast) == nil)
    #expect(after.elements[element(after, films)!].size == 29_000_000)
    #expect(after.folderSize == 59_000_000)
    #expect(!after.isSamePicture(as: before))

    try move([films], in: browser)

    let last = chart()
    #expect(element(last, films) == nil)
    #expect(element(last, disk.node("Films", "Trips")) == nil)
    #expect(last.folderSize == 30_000_000)
}

@MainActor @Test(arguments: ChartKind.allCases)
func aClickOnASceneFromBeforeAMoveDoesNothing(kind: ChartKind) throws {
    let browser = model(ShrinkingTree(disk))
    let before = scene(kind, browser)

    try move([disk.node("Films")], in: browser)

    let selection = browser.selection
    let expanded = browser.expanded
    for index in before.elements.indices {
        #expect(before.action(for: index, in: browser) == nil)
        click(before, at: point(before, index), browser)
    }
    #expect(browser.selection == selection)
    #expect(browser.expanded == expanded)
}

@MainActor @Test(arguments: ChartKind.allCases, ["Trips", "Films"])
func theShownFolderStaysValidWhenItOrItsParentIsMoved(kind: ChartKind, moved: String) throws {
    let browser = model(ShrinkingTree(disk))
    let cache = ChartSceneCache()
    func chart() -> ChartScene {
        cache.scene(kind, of: browser, size: panel, text: text, otherDataName: "Other data")
    }
    let films = disk.node("Films")
    let trips = disk.node("Films", "Trips")
    browser.reveal(trips)
    #expect(chart().folder == trips)

    try move([moved == "Trips" ? trips : films], in: browser)

    // Seçim ilk duran üst klasöre çıkar / The selection moves up to the first folder that stays
    let expected = moved == "Trips" ? films : disk.root
    #expect(browser.shownFolder == expected)
    let after = chart()
    #expect(after.folder == expected)
    #expect(element(after, trips) == nil)
    #expect(after.note == nil)
    #expect(!after.elements.isEmpty)
}

@MainActor @Test(arguments: ChartKind.allCases)
func withSeveralRowsSelectedTheChartFollowsTheLeadRow(kind: ChartKind) {
    let browser = model(disk)
    let films = disk.node("Films")
    let music = disk.node("Music")
    browser.select([.item(films), .item(music)], lead: .item(films))

    let chart = scene(kind, browser)
    #expect(chart.folder == films)
    #expect(browser.selectedRows.count == 2)

    let concert = disk.node("Films", "concert.mp4")
    click(chart, at: point(chart, element(chart, concert)!), browser)

    #expect(browser.selection == .item(concert))
    #expect(browser.selectedRows == [.item(concert)])
}

/// Yazı ölçme sayısı; yerleşim yapıldıysa artar
/// How often text was measured; it rises when a layout is made
private final class Measures: Sendable {
    let count = Mutex(0)
}

@MainActor @Test func aSceneIsMadeAgainOnlyWhenSomethingChanged() {
    let browser = model(disk)
    let cache = ChartSceneCache()
    let measures = Measures()
    var counted = text
    counted.measure = { string in
        measures.count.withLock { $0 += 1 }
        return CGSize(width: Double(string.count) * 7, height: 15)
    }
    /// Sahne ve yeniden kurulup kurulmadığı / The scene, and whether it was made anew
    func chart(_ size: CGSize = panel) -> (scene: ChartScene, isNew: Bool) {
        let before = measures.count.withLock { $0 }
        let scene = cache.scene(
            .nodes, of: browser, size: size, text: counted, otherDataName: "Other data")
        return (scene, measures.count.withLock { $0 } != before)
    }

    let first = chart()
    #expect(first.isNew)
    #expect(!chart().isNew)
    // Aynı klasörde seçim değişince kurulmaz / Not for a selection within the same folder
    browser.select(.item(disk.node("notes.txt")))
    #expect(!chart().isNew)
    // Listede klasör açmak ağacı değiştirmez / Opening a folder in the list changes no tree
    browser.setExpanded(disk.node("Films"), true)
    #expect(!chart().isNew)
    #expect(chart(CGSize(width: 500, height: 450)).isNew)
    browser.select(.item(disk.node("Films")))
    let other = chart(CGSize(width: 500, height: 450))
    #expect(other.isNew)
    #expect(!other.scene.isSamePicture(as: first.scene))
}

@MainActor @Test func aSceneOfAnotherScanIsNotKept() {
    let cache = ChartSceneCache()
    func chart(_ browser: BrowserModel) -> ChartScene {
        cache.scene(.nodes, of: browser, size: panel, text: text, otherDataName: "Other data")
    }
    // Aynı düğüm numarası ve ağaç sürümü, başka içerik
    // Same node number and tree revision, other content
    _ = chart(model(disk))
    let other = chart(model(crowded))

    #expect(other.folderSize == crowded.sizes(of: crowded.root).allocated)
}

/// Alt öğe okumalarını sayan ağaç / A tree that counts the reads of children
private final class CountingTree: TreeReading {
    let base = disk
    private let count = Mutex(0)

    var reads: Int { count.withLock { $0 } }
    var rootPath: String { base.rootPath }
    var root: NodeID { base.root }
    func parent(of node: NodeID) -> NodeID? { base.parent(of: node) }
    func children(of node: NodeID) -> [NodeID] {
        count.withLock { $0 += 1 }
        return base.children(of: node)
    }
    func name(of node: NodeID) -> String { base.name(of: node) }
    func sizes(of node: NodeID) -> NodeSizes { base.sizes(of: node) }
    func flags(of node: NodeID) -> NodeFlags { base.flags(of: node) }
    func identity(of node: NodeID) -> NodeIdentity { base.identity(of: node) }
    func volumeID(of node: NodeID) -> UUID? { nil }
}

@MainActor @Test(arguments: ChartKind.allCases)
func aNewSizeIsPlacedWithoutReadingTheTree(kind: ChartKind) {
    let tree = CountingTree()
    let browser = model(tree)
    let cache = ChartSceneCache()
    func chart(_ size: CGSize) -> ChartScene {
        cache.scene(kind, of: browser, size: size, text: text, otherDataName: "Other data")
    }
    let wider = CGSize(width: 700, height: kind == .nodes ? 600 : 350)
    _ = chart(panel)
    let before = tree.reads

    let resized = chart(wider)

    #expect(tree.reads == before)
    let made = ChartScene.make(
        kind, of: browser, size: wider, text: text, otherDataName: "Other data")
    #expect(resized.elements == made.elements)
    #expect(resized.size == made.size && resized.fan == made.fan)
    #expect(resized.index(at: point(made, 0)) == 0)
}

// MARK: Görünüm seçimi, panel ve renkler / The view choice, the panel and the colours

@Test func theLastViewIsRememberedAndNodesComeFirst() {
    #expect(ChartKind(stored: nil) == .nodes)
    #expect(ChartKind(stored: "something else") == .nodes)
    for kind in ChartKind.allCases {
        #expect(ChartKind(stored: kind.rawValue) == kind)
    }
}

@Test func thePanelGrowsWithTheWindowAndStaysWithinItsLimits() {
    #expect(ChartPanel.width(available: 900, chosen: nil) == 380)
    #expect(ChartPanel.width(available: 1200, chosen: nil) == 480)
    #expect(ChartPanel.width(available: 2000, chosen: 0) == 760)
    #expect(ChartPanel.width(available: 900, chosen: 2000) == 460)
    #expect(ChartPanel.width(available: 2000, chosen: 900) == 900)
    #expect(ChartPanel.width(available: 2000, chosen: 100) == 380)
}

@Test(arguments: [360.0, 440, 740])
func theChartHasRoomOrIsScaledDown(width: Double) {
    for height in [300.0, 445, 700, 1200] {
        let nodes = ChartPanel.layout(.nodes, width: width, panelHeight: height)
        #expect(nodes.size.width >= 352 && nodes.size.height >= 390)
        #expect(nodes.scale >= 0.85 && nodes.scale <= 1)
        #expect(nodes.size.width * nodes.scale <= width)
        let ring = ChartPanel.layout(.ring, width: width, panelHeight: height)
        #expect(ring.size.height <= ring.size.width / 2)
    }
    // En küçük pencerede bütün düğüm grafiği görünür / The whole node chart shows at the smallest
    let smallest = ChartPanel.layout(.nodes, width: 360, panelHeight: 445)
    #expect(smallest.size.height * smallest.scale <= 445 - 80)
}

@Test func theChartTonesStandOut() {
    let backgrounds = [
        Palette.background.light.rgb, Palette.background.dark.rgb,
        Palette.background.lightContrast.rgb, Palette.background.darkContrast.rgb,
    ]
    func values(_ tone: Tone) -> [UInt32] {
        [tone.light, tone.dark, tone.lightContrast, tone.darkContrast].map(\.rgb)
    }
    for (background, centre) in zip(backgrounds, values(Palette.chartCentre)) {
        #expect(Palette.contrast(centre, background) >= 2)
        #expect(Palette.contrast(Palette.text(on: centre), centre) >= 4.5)
    }
    for tone in [Palette.item, Palette.largest, Palette.chartDeeper, Palette.chartRest] {
        for fill in values(tone) {
            #expect(Palette.contrast(Palette.text(on: fill), fill) >= 3)
        }
    }
}
