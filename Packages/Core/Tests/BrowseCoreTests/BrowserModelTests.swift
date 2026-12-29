import Observation
import ScanCore
import Testing

@testable import BrowseCore

private typealias Item = MadeUpTree.Item

@MainActor
private func model(_ tree: MadeUpTree) -> BrowserModel {
    BrowserModel(tree: tree, rootName: "Made up")
}

@MainActor
private func names(_ browser: BrowserModel, _ folder: NodeID) -> [String] {
    browser.rows(of: folder).map { row in
        let row = browser.row(row)
        return row.groupCount > 0 ? "+\(row.groupCount)" : row.name
    }
}

@MainActor @Test func theRootIsFirstOpenAndSelected() {
    let tree = MadeUpTree([.file("a", 10)])
    let browser = model(tree)

    #expect(browser.selection == .item(tree.root))
    #expect(browser.expanded == [tree.root])
    #expect(browser.row(.item(tree.root)).name == "Made up")
    #expect(browser.row(.item(tree.root)).share == 1)
}

@MainActor @Test func rowsAreLargestFirstWithEqualSizesByName() {
    let tree = MadeUpTree([
        .file("b", 5), .file("big", 90), .folder("middle", [], [.file("x", 40)]), .file("a", 5),
    ])
    let browser = model(tree)

    #expect(names(browser, tree.root) == ["big", "middle", "a", "b"])
    #expect(browser.row(.item(tree.node("big"))).share == 90.0 / 140)
}

@MainActor @Test func theGroupRowStandsWhereItsTotalFalls() {
    // 25 öğe: 2 büyük ayrı, sonra en büyük 5'e tamamlayan 3 küçük; grup 20 küçüktür
    // 25 items: 2 large ones, 3 small ones make up the 5 largest; 20 small ones form the group
    let tree = MadeUpTree(
        [.file("huge", 900_000_000), .file("small but separate", 10_000_000)]
            + smallFiles(23, size: 900_000))
    let browser = model(tree)

    #expect(
        names(browser, tree.root) == [
            "huge", "+20", "small but separate", "small 00000", "small 00001", "small 00002",
        ])
    let group = browser.row(.group(folder: tree.root))
    #expect(group.size == 20 * 900_000)
    #expect(group.canShowMore)
    #expect(!group.isExpandable)
}

@MainActor @Test func anItemAsLargeAsTheGroupComesBeforeIt() {
    // Ayrı kalan 5 öğeden sonra 20 × 1.000 bayt: toplamı "twin" kadar
    // After the 5 separate items, 20 × 1,000 bytes: in total as large as "twin"
    let tree = MadeUpTree(
        (0..<4).map { .file("large \($0)", 50_000_000) } + [.file("twin", 20_000)]
            + smallFiles(20))
    let browser = model(tree)

    #expect(Array(names(browser, tree.root).suffix(2)) == ["twin", "+20"])
}

@MainActor @Test func twentyOneItemsNeverLeaveAGroupOfOne() {
    let tree = MadeUpTree(
        (0..<20).map { .file("large \($0)", 50_000_000) } + [.file("one small", 1)])
    let browser = model(tree)

    #expect(browser.rows(of: tree.root).count == 21)
    #expect(browser.row(.group(folder: tree.root)).groupCount == 0)
}

@MainActor @Test func theGroupOpensAHundredAtATimeUpToTheLimit() {
    let tree = MadeUpTree([.folder("many", [], smallFiles(2_600))])
    let browser = model(tree)
    let folder = tree.node("many")
    browser.setExpanded(folder, true)
    #expect(browser.grouping(of: folder).items.count == 5)

    #expect(browser.activate(.group(folder: folder)) == .none)
    #expect(browser.grouping(of: folder).items.count == 105)
    #expect(browser.rows(of: folder).count == 106)
    #expect(browser.selection == .group(folder: folder))

    for _ in 0..<19 {
        browser.showMore(in: folder)
    }
    #expect(browser.grouping(of: folder).items.count == 2_000)
    let group = browser.row(.group(folder: folder))
    #expect(group.groupCount == 600)
    #expect(!group.canShowMore)

    // Sınırda Return Finder'a gider, liste büyümez
    // At the limit Return goes to Finder and the list does not grow
    let revision = browser.revision
    #expect(browser.activate(.group(folder: folder)) == .revealInFinder(folder))
    #expect(browser.revision == revision)
}

@MainActor @Test func whenTheGroupIsUsedUpTheSelectionMovesToTheFirstNewItem() {
    let tree = MadeUpTree(smallFiles(50))
    let browser = model(tree)

    _ = browser.activate(.group(folder: tree.root))

    #expect(browser.row(.group(folder: tree.root)).groupCount == 0)
    #expect(browser.rows(of: tree.root).count == 50)
    #expect(browser.selection == .item(tree.node("small 00005")))
}

@MainActor @Test func theArrowKeysOpenEnterCloseAndLeave() {
    let tree = MadeUpTree([
        .folder("outer", [], [.folder("inner", [], [.file("deep", 30)]), .file("beside", 1)])
    ])
    let browser = model(tree)
    let outer = tree.node("outer")

    browser.moveRight()
    #expect(browser.selection == .item(outer))
    browser.moveRight()
    #expect(browser.expanded.contains(outer))
    #expect(browser.selection == .item(outer))
    browser.moveRight()
    #expect(browser.selection == .item(tree.node("outer", "inner")))
    #expect(browser.scrollRequest?.row == .item(tree.node("outer", "inner")))

    // Kapalı klasörden ve dosyadan üst klasöre / From a closed folder and a file to the parent
    browser.moveLeft()
    #expect(browser.selection == .item(outer))
    browser.select(.item(tree.node("outer", "beside")))
    browser.moveRight()
    #expect(browser.selection == .item(tree.node("outer", "beside")))
    browser.moveLeft()
    #expect(browser.selection == .item(outer))
    browser.moveLeft()
    #expect(!browser.expanded.contains(outer))
}

@MainActor @Test func closingAFolderMovesAHiddenSelectionToIt() {
    let tree = MadeUpTree([.folder("outer", [], [.folder("inner", [], [.file("deep", 30)])])])
    let browser = model(tree)
    browser.reveal(tree.node("outer", "inner", "deep"))

    browser.setExpanded(tree.node("outer"), false)

    #expect(browser.selection == .item(tree.node("outer")))
}

@MainActor @Test func revealingOpensTheFoldersAboveAndTheGroup() {
    let tree = MadeUpTree([
        .folder("outer", [], [.folder("many", [], smallFiles(500) + [.file("z", 1)])])
    ])
    let browser = model(tree)
    let target = tree.node("outer", "many", "z")

    browser.reveal(target)

    #expect(browser.expanded.contains(tree.node("outer")))
    #expect(browser.expanded.contains(tree.node("outer", "many")))
    #expect(browser.selection == .item(target))
    #expect(browser.rows(of: tree.node("outer", "many")).contains(.item(target)))
    #expect(browser.scrollRequest?.row == .item(target))
}

@MainActor @Test func revealingBeyondTheLimitSelectsTheGroup() {
    let tree = MadeUpTree(smallFiles(2_500) + [.file("z", 1)])
    let browser = model(tree)

    browser.reveal(tree.node("z"))

    #expect(browser.selection == .group(folder: tree.root))
    // Satır gösterilemiyorsa gruptan boşuna listelenmez
    // Nothing is listed from the group when the row cannot be shown anyway
    #expect(browser.pageCount(of: tree.root) == 0)
}

@MainActor @Test func revealingAFarItemListsThePagesUpToIt() {
    // Eşit boyutlar ada göre: 1.000. ad onuncu sayfadadır
    // Equal sizes go by name: the 1,000th name is on the tenth page
    let tree = MadeUpTree(smallFiles(1_500))
    let browser = model(tree)
    let target = tree.node("small 00999")

    browser.reveal(target)

    #expect(browser.selection == .item(target))
    #expect(browser.pageCount(of: tree.root) == 10)
    #expect(browser.grouping(of: tree.root).items.count == 1_005)
}

@MainActor @Test func aGroupWithAnUnreadItemSaysThatItsSizeIsALowerBound() {
    let locked = MadeUpTree.Item.folder("locked", [.privacyDenied, .sizeIsLowerBound])
    let tree = MadeUpTree([
        .folder("partial", [.sizeIsLowerBound], smallFiles(40) + [locked]),
        .folder(
            "shown", [.sizeIsLowerBound],
            smallFiles(40) + [.folder("big", [.sizeIsLowerBound], [.file("x", 5_000_000)])]),
    ])
    let browser = model(tree)

    let partial = browser.row(.group(folder: tree.node("partial")))
    #expect(partial.isLowerBound)
    #expect(partial.states == [.partlyRead])
    browser.select(.group(folder: tree.node("partial")))
    #expect(browser.detail.selectedGroup?.isLowerBound == true)

    // Eksik öğe ayrı satırdaysa grup tamdır / With the unread item on its own row, the group
    // is complete
    let shown = browser.row(.group(folder: tree.node("shown")))
    #expect(!shown.isLowerBound)
    #expect(shown.states.isEmpty)
}

@MainActor @Test func thePanelHearsOfMoreItemsListedFromTheSelectedGroup() async {
    let tree = MadeUpTree(smallFiles(500))
    let browser = model(tree)
    browser.select(.group(folder: tree.root))

    await confirmation { changed in
        withObservationTracking {
            _ = browser.detail
        } onChange: {
            changed()
        }
        browser.showMore(in: tree.root)
    }
    #expect(browser.detail.selectedGroup?.count == 395)
}

@MainActor @Test func openingAChartGroupKeepsTheFolderSelectedAndScrolls() {
    // Grafiğin grubundaki en büyük öğe listede zaten görünüyor olabilir
    // The largest item of a chart's group can already be in the list
    let tree = MadeUpTree([.folder("few", [], [.file("a", 100), .file("b", 1)])])
    let browser = model(tree)
    let folder = tree.node("few")

    browser.openGroup(in: folder, largest: tree.node("few", "b"))

    #expect(browser.expanded.contains(folder))
    #expect(browser.selection == .item(folder))
    #expect(browser.scrollRequest?.row == .item(tree.node("few", "b")))
    #expect(browser.pageCount(of: folder) == 0)
}

@MainActor @Test func openingAChartGroupInsideTheListGroupOpensOnePage() {
    let tree = MadeUpTree([.folder("many", [], smallFiles(400))])
    let browser = model(tree)
    let folder = tree.node("many")
    let largest = browser.grouping(of: folder).group!.largest

    browser.openGroup(in: folder, largest: largest)

    #expect(browser.pageCount(of: folder) == 1)
    #expect(browser.scrollRequest?.row == .item(largest))
}

@MainActor @Test func thePanelShowsTheFolderOfASelectedFileOrGroup() {
    let tree = MadeUpTree([
        .folder("folder", [], [.file("file", 10_000_000)] + smallFiles(30))
    ])
    let browser = model(tree)
    let folder = tree.node("folder")

    browser.select(.item(tree.node("folder", "file")))
    #expect(browser.shownFolder == folder)
    #expect(browser.detail.node == tree.node("folder", "file"))

    browser.select(.group(folder: folder))
    #expect(browser.shownFolder == folder)
    #expect(browser.detail.node == folder)
    #expect(browser.detail.selectedGroup?.count == 26)
}

@MainActor @Test func theLargestOfTheShownFolderAndOfThatAreHighlighted() {
    let tree = MadeUpTree([
        .folder("big", [], [.folder("inner", [], [.file("deepest", 50)]), .file("s", 1)]),
        .folder("other", [], [.file("a", 20), .file("b", 1)]),
    ])
    let browser = model(tree)
    #expect(browser.highlighted == [tree.node("big"), tree.node("big", "inner")])

    browser.select(.item(tree.node("other", "b")))
    #expect(browser.highlighted == [tree.node("other", "a")])
}

@MainActor @Test func specialStatesAreNamedAndUnknownSizesHaveNoNumber() {
    let tree = MadeUpTree([
        .folder("private", [.privacyDenied, .sizeIsLowerBound]),
        .folder("volume", [.mountPoint]),
        .folder("cloud", [.notLocal, .sizeIsLowerBound]),
        .folder("Data", [.mountPoint, .otherSystemData], [.file("v", 4)]),
        .file("linked", 7, [.hardLink]),
        .file("clone", 6, [.mayShareBlocks]),
        .folder("partly", [.sizeIsLowerBound], [.file("x", 3)]),
        .folder("Some.app", [.package], [.file("y", 2)]),
    ])
    let browser = model(tree)
    func row(_ name: String) -> ListRow { browser.row(.item(tree.node(name))) }

    #expect(row("private").states == [.privacyDenied])
    #expect(row("private").isSizeUnknown)
    #expect(row("volume").states == [.separateVolume])
    #expect(row("volume").isSizeUnknown)
    #expect(row("cloud").states == [.notLocal])
    #expect(row("Data").states == [.otherSystemData])
    #expect(!row("Data").isSizeUnknown)
    #expect(row("linked").states == [.hardLink])
    #expect(row("clone").states == [.mayShareBlocks])
    #expect(row("partly").states == [.partlyRead])
    #expect(row("partly").isLowerBound && !row("partly").isSizeUnknown)
    #expect(row("Some.app").kind == .application)
    #expect(row("Some.app").isExpandable)
    #expect(!row("private").isExpandable)
}

@MainActor @Test func aCopyShowsNoSizeButItsLength() {
    let copy: NodeFlags = [.mayShareBlocks, .countedElsewhere, .countedAsCopy]
    let tree = MadeUpTree([
        .file("small", 4),
        .file("a copy", 6_000, copy),
        .file("linked copy", 6_000, copy.union(.hardLink)),
        .file("original", 6_000, [.mayShareBlocks]),
    ])
    let browser = model(tree)

    // Sayılan boyuta göre sıralanır; kopyalar sona gider
    // Ordered by the counted size; the copies go last
    #expect(
        browser.rows(of: tree.root).map { browser.row($0).name }
            == ["original", "small", "a copy", "linked copy"])
    let row = browser.row(.item(tree.node("a copy")))
    #expect(row.size == 0)
    #expect(row.states == [.copyElsewhere])
    #expect(browser.row(.item(tree.node("linked copy"))).states == [.copyElsewhere])
    #expect(browser.row(.item(tree.node("original"))).states == [.mayShareBlocks])

    browser.select(.item(tree.node("a copy")))
    #expect(browser.detail.allocated == 0)
    #expect(browser.detail.fileSize == 6_000)
    #expect(browser.detail.states == [.copyElsewhere])
}

@Test func unreadableFoldersAreCountedThroughTheMarkedOnes() {
    let tree = MadeUpTree(
        [
            .folder(
                "a", [.sizeIsLowerBound],
                [
                    .folder("closed", [.permissionDenied, .sizeIsLowerBound]),
                    .folder("fine", [], [.file("f", 1)]),
                ]),
            .folder("b", [.privacyDenied, .sizeIsLowerBound]),
            .file("broken", 0, [.readFailed, .sizeIsLowerBound]),
        ], flags: .sizeIsLowerBound)

    #expect(BrowserModel.unreadableFolders(in: tree) == 2)
}

@Test func namesThatWouldBreakALineAreReplaced() {
    #expect(displayName("plain ada 👩‍👩‍👧 çğ") == "plain ada 👩‍👩‍👧 çğ")
    #expect(displayName("two\nlines") == "two\u{FFFD}lines")
    #expect(displayName("over\u{202E}ride") == "over\u{FFFD}ride")
}
