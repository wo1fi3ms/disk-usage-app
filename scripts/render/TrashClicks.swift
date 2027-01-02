import AppKit
import BrowseCore
import LeasedAccess
import ScanCore

extension Clicks {
    /// Sağ tık menüsü, çoklu seçim ve taşımadan sonraki liste
    /// The context menu, a selection of several rows and the list after a move
    static func trash(
        _ coordinator: OutlineCoordinator, browser: BrowserModel, folder: NodeID,
        scroll: NSScrollView, sync: () -> Void
    ) {
        let outline = coordinator.outline
        func row(_ id: RowID) -> Int {
            (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? OutlineItem)?.id == id }
                ?? -1
        }
        // Grup satırı büyük öğelerin arasına düşebilir; yalnızca öğeler alınır
        // The group row can fall between large items; only items are taken
        let listed = Array(
            browser.rows(of: folder).filter { if case .item = $0 { true } else { false } }
                .prefix(3))
        let (first, second, third) = (listed[0], listed[1], listed[2])
        var asked = 0
        // Komut, uygulamadaki gibi seçimden canlı okunur
        // The command reads the selection live, as in the app
        coordinator.trash = TrashCommand(
            refusal: { browser.selectionRefusal }, ask: { asked += 1 })

        // Kök seçiliyken başka bir satıra sağ tık: komut o satıra göre açıktır
        // A right click elsewhere with the root selected: the command is on for that row
        browser.select(.item(browser.tree.root))
        sync()
        expect(
            coordinator.menu(for: row(first))?.items.last?.isEnabled == true,
            "the menu kept the refusal of the root")

        outline.selectRowIndexes([row(first), row(second)], byExtendingSelection: false)
        expect(browser.selectedRows == [first, second], "two rows are not selected in the model")

        var menu = coordinator.menu(for: row(second))
        expect(browser.selectedRows == [first, second], "a right click inside lost the selection")
        expect(menu?.items.count == 1, "the menu for two rows is not the move command alone")
        expect(menu?.items.last?.isEnabled == true, "the move command is off")
        expect(
            menu?.items.last?.keyEquivalentModifierMask == NSEvent.ModifierFlags.command,
            "the key is not Command")
        menu?.performActionForItem(at: 0)
        expect(asked == 1, "the menu did not ask to move")

        menu = coordinator.menu(for: row(third))
        expect(browser.selectedRows == [third], "a right click outside did not select the row")
        expect(menu?.items.count == 2, "the menu for one row lacks Show in Finder")

        // Okunamayanlar listesi panelin yerindeyken komut kapalıdır ve nedeni yazar
        // With the unread list in place of the panel the command is off and says why
        coordinator.trash = TrashCommand(refusal: { browser.selectionRefusal })
        browser.isUnreadListShown = true
        let behindList = coordinator.menu(for: row(third))?.items.last
        expect(behindList?.isEnabled == false, "a move is on while the unread list is shown")
        expect(behindList?.subtitle?.isEmpty == false, "no reason while the unread list is shown")
        browser.isUnreadListShown = false

        coordinator.trash = TrashCommand(refusal: { .mountPoint })
        let refused = coordinator.menu(for: row(third))?.items.last
        expect(refused?.isEnabled == false, "a refused move is on in the menu")
        expect(refused?.subtitle?.isEmpty == false, "a refused move gives no reason")

        // Gerçek akış, diske dokunmayan servisle / The real flow, with the service that stays off
        // the disk
        outline.selectRowIndexes([row(first)], byExtendingSelection: false)
        outline.scrollRowToVisible(min(outline.numberOfRows - 1, row(first) + 40))
        settle(scroll)
        let origin = scroll.contentView.bounds.origin
        let count = outline.numberOfRows
        let follower = row(second)
        let flow = TrashFlow(service: PictureTrashService(), measure: { _, _, _ in 0 })
        guard case .item(let node) = first else {
            expect(false, "the first row is not an item")
            return
        }
        flow.review(
            [node], of: browser, lease: .forTesting(directory: URL(filePath: "/Made Up")))
        wait(flow)
        flow.confirm()
        wait(flow)
        sync()
        expect(row(first) < 0, "the moved row is still listed")
        // Sayfalı klasörde gruptan bir öğe yukarı gelir; satır sayısı değişmez
        // In a paged folder an item comes up out of the group; the number of rows stays
        expect(
            outline.numberOfRows == count,
            "the list went from \(count) to \(outline.numberOfRows) rows")
        expect(row(second) == follower - 1, "the row below did not move up into its place")
        expect(scroll.contentView.bounds.origin == origin, "the list jumped after the move")
        expect(!browser.selectedRows.contains(first), "the moved row is still selected")
    }
}
