import AppKit
import BrowseCore
import FileAccess
import ScanCore
import SwiftUI

/// Grup satırına tek tıklama, olay yolundan: olay uygulamanın kuyruğuna konur, oradan alınır,
/// `hitTest` tıklanan görünümü bulur ve onun `mouseDown`'ı çağrılır. Yalnızca pencerenin kendi
/// dağıtımı atlanır; o görünmeyen pencereye olay vermez. Olaylar bu süreçten çıkmaz.
///
/// A single click on a group row through the event path: the event is put in the queue of the
/// app and taken from it, `hitTest` finds the view under it and its `mouseDown` is called. Only
/// the window's own dispatch is left out, which gives a window that is not shown no events. The
/// events never leave this process.
@MainActor
enum Clicks {
    private static var failures = 0

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("clicks: FAILED, \(message)")
        }
    }

    private static func click(row: Int, of outline: NSOutlineView, number: Int) {
        outline.scrollRowToVisible(row)
        outline.layoutSubtreeIfNeeded()
        let cell = outline.frameOfCell(atColumn: 0, row: row)
        let location = outline.convert(NSPoint(x: cell.midX, y: cell.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: outline.window!.windowNumber, context: nil, eventNumber: number,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            NSApp.postEvent(event, atStart: false)
        }
        // `NSApp.currentEvent` tıklama olayıdır; liste `hitTest`'te buna bakar
        // `NSApp.currentEvent` is the click; the list looks at it in `hitTest`
        guard
            let down = NSApp.nextEvent(
                matching: .leftMouseDown, until: Date(timeIntervalSinceNow: 1), inMode: .default,
                dequeue: true),
            let hit = outline.window!.contentView!.hitTest(down.locationInWindow)
        else {
            expect(false, "the click did not arrive")
            return
        }
        // Bırakma kuyrukta bekler; tablonun izleme döngüsü onu oradan alır
        // The release waits in the queue; the table's tracking loop takes it from there
        hit.mouseDown(with: down)
        while let event = NSApp.nextEvent(
            matching: .any, until: Date(timeIntervalSinceNow: 0.05), inMode: .default,
            dequeue: true)
        {
            NSApp.sendEvent(event)
        }
    }

    static func run() {
        // Olay izleme döngüsü takılırsa bekleme / Do not hang if a tracking loop gets stuck
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
            print("clicks: FAILED, timed out")
            exit(1)
        }
        let tree = Sample.tree
        let folder = tree.node("Workshop", "Build caches")
        let browser = BrowserModel(tree: tree, rootName: "Clicks")
        browser.reveal(folder)
        browser.setExpanded(folder, true)

        let coordinator = OutlineCoordinator(browser: browser, reveal: { _ in })
        let scroll = coordinator.makeView()
        scroll.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
        NSApplication.shared.finishLaunching()
        let window = NSWindow(
            contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        let outline = coordinator.outline
        func sync() {
            coordinator.sync(
                revision: browser.revision, selection: browser.selection, scroll: nil)
            settle(scroll)
        }
        func groupRow() -> Int? {
            (0..<outline.numberOfRows).first {
                (outline.item(atRow: $0) as? OutlineItem)?.id == .group(folder: folder)
            }
        }
        sync()

        for number in 1...3 {
            guard let row = groupRow() else {
                expect(false, "there is no group row")
                break
            }
            let listed = browser.rows(of: folder).count
            let shown = outline.numberOfRows
            click(row: row, of: outline, number: number)
            sync()
            expect(
                browser.rows(of: folder).count == listed + 100,
                "click \(number) listed \(browser.rows(of: folder).count - listed) more in the model"
            )
            expect(
                outline.numberOfRows == shown + 100,
                "click \(number) added \(outline.numberOfRows - shown) rows to the list")
            expect(browser.selection == .group(folder: folder), "the group row is not selected")
        }

        // Sağ tık menüsü, çoklu seçim ve taşımadan sonraki liste
        // The context menu, a selection of several rows and the list after a move
        func row(_ id: RowID) -> Int {
            (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? OutlineItem)?.id == id }
                ?? -1
        }
        let listed = Array(browser.rows(of: folder).prefix(3))
        let (first, second, third) = (listed[0], listed[1], listed[2])
        var asked = 0
        coordinator.trash = TrashCommand(refusal: nil) { asked += 1 }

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

        coordinator.trash = TrashCommand(refusal: .mountPoint)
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
            exit(1)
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

        window.contentView = nil
        if failures > 0 {
            exit(1)
        }
        print("clicks: ok")
    }
}
