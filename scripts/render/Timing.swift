import AppKit
import BrowseCore
import ScanCore
import SwiftUI

/// Listenin süreleri: 100.000 öğelik bir klasör ve birkaç açık klasör, uydurma ağaçta
/// The timings of the list: a folder of 100,000 items and several open folders, made up
@MainActor
enum Timing {
    private static func milliseconds(_ work: () -> Void) -> Double {
        let start = ContinuousClock.now
        work()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1_000
            + Double(elapsed.components.attoseconds) / 1e15
    }

    private static func report(_ name: String, _ values: [Double]) {
        let sorted = values.sorted()
        let median = sorted[sorted.count / 2]
        let slow = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        print(
            String(
                format: "%@: median %.2f ms, 95th %.2f ms, max %.2f ms (%d times)", name, median,
                slow, sorted.last!, sorted.count))
    }

    /// Boyutları farklı `count` öğe; her yüzüncüsü açılabilen bir klasör
    /// `count` items of different sizes; every hundredth is a folder that can be opened
    private static func items(_ count: Int, _ prefix: String) -> [SampleTree.Item] {
        (0..<count).map { number in
            let size = UInt64((number &* 7_919) % 90_000 + 1) * 1_000
            let name = "\(prefix) \(String(format: "%06d", number)).bin"
            if number % 100 == 0 {
                return .folder(
                    "\(prefix) folder \(number)", [], [.file("a", size), .file("b", 1_000)])
            }
            return .file(name, size)
        }
    }

    static func run() {
        let tree = SampleTree([
            .folder("huge", [], items(100_000, "huge")),
            .folder("wide", [], items(5_000, "wide")),
            .folder("other", [], items(3_000, "other")),
            .folder("more", [], items(2_500, "more")),
        ])
        let huge = tree.node("huge")

        var browser: BrowserModel!
        var window: NSWindow!
        var view: NSView!
        let open = milliseconds {
            browser = BrowserModel(tree: tree, rootName: "Timing")
            let screen = BrowseView(
                browser: browser, reveal: Reveal { _ in false }, backToStart: {}, rescan: {})
            (window, view) = host(
                AnyView(screen), size: CGSize(width: 980, height: 640), appearance: .aqua)
            _ = bitmap(of: view)
        }
        // `settle` run döngüsünü üç kez 30 ms döndürür / `settle` turns the run loop 3 x 30 ms
        print(String(format: "first screen (root open, includes 90 ms of run loop): %.0f ms", open))
        guard let outline = find(NSOutlineView.self, in: view),
            let scroll = outline.enclosingScrollView
        else {
            fatalError("no outline")
        }

        /// Modeldeki değişikliğin tabloya geçmesi ve çizilmesi
        /// A change of the model reaching the table and being drawn
        func step(_ change: () -> Void) -> Double {
            let rows = outline.numberOfRows
            let revision = browser.revision
            return milliseconds {
                change()
                if browser.revision != revision {
                    // SwiftUI güncellemeyi run döngüsünde uygular
                    // SwiftUI applies the update on the run loop
                    let deadline = Date(timeIntervalSinceNow: 2)
                    while outline.numberOfRows == rows, Date() < deadline {
                        RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.0005))
                    }
                }
                view.layoutSubtreeIfNeeded()
                _ = bitmap(of: scroll)
            }
        }

        print(
            String(
                format: "group the 100,000 item folder, first time: %.2f ms",
                milliseconds { _ = BrowserModel(tree: tree, rootName: "t").grouping(of: huge) }))
        print(
            String(
                format: "open the 100,000 item folder: %.1f ms",
                step { browser.setExpanded(huge, true) }))
        var pages: [Double] = []
        for _ in 0..<20 {
            pages.append(step { browser.showMore(in: huge) })
        }
        report("list 100 more in it", pages)
        for name in ["wide", "other", "more"] {
            let folder = tree.node(name)
            _ = step { browser.setExpanded(folder, true) }
            for _ in 0..<20 {
                _ = step { browser.showMore(in: folder) }
            }
        }
        for number in stride(from: 0, to: 2_000, by: 100) {
            let name = "huge folder \(number)"
            if let folder = browser.grouping(of: huge).items.first(where: {
                tree.name(of: $0.node) == name
            })?.node {
                _ = step { browser.setExpanded(folder, true) }
            }
        }
        print("rows in the list: \(outline.numberOfRows), folders open: \(browser.expanded.count)")

        let clip = scroll.contentView
        let bottom = outline.frame.height - clip.bounds.height
        func scrolling(_ name: String, by distance: CGFloat, steps: Int, draw: Bool) {
            var times: [Double] = []
            var y: CGFloat = 0
            clip.scroll(to: NSPoint(x: 0, y: 0))
            for _ in 0..<steps {
                y = y + distance > bottom ? 0 : y + distance
                times.append(
                    milliseconds {
                        clip.scroll(to: NSPoint(x: 0, y: y))
                        scroll.reflectScrolledClipView(clip)
                        outline.layoutSubtreeIfNeeded()
                        if draw {
                            _ = bitmap(of: scroll)
                        }
                    })
            }
            report(name, times)
        }
        scrolling(
            "scroll step of 3 rows, rows prepared",
            by: 3 * (outline.rowHeight + outline.intercellSpacing.height), steps: 300, draw: false)
        scrolling(
            "scroll step of 3 rows, whole list redrawn",
            by: 3 * (outline.rowHeight + outline.intercellSpacing.height), steps: 300, draw: true)
        scrolling("jump of a page, rows prepared", by: clip.bounds.height, steps: 300, draw: false)
        scrolling(
            "jump of a page, whole list redrawn", by: clip.bounds.height, steps: 300, draw: true)

        var near: [Double] = []
        clip.scroll(to: .zero)
        view.layoutSubtreeIfNeeded()
        for number in 0..<200 {
            near.append(
                milliseconds {
                    outline.selectRowIndexes([1 + number % 15], byExtendingSelection: false)
                    RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0))
                    view.layoutSubtreeIfNeeded()
                })
        }
        report("select a visible row, as with the arrow keys", near)

        var selections: [Double] = []
        for row in stride(from: 1, to: min(outline.numberOfRows, 4_000), by: 40) {
            selections.append(
                milliseconds {
                    outline.selectRowIndexes([row], byExtendingSelection: false)
                    outline.scrollRowToVisible(row)
                    RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0))
                    view.layoutSubtreeIfNeeded()
                })
        }
        report("select a row a page away", selections)

        describe(outline)
        window.contentView = nil
    }

    /// VoiceOver'ın ilk satırlarda gördükleri / What VoiceOver gets for the first rows
    private static func describe(_ outline: NSOutlineView) {
        outline.scrollRowToVisible(0)
        outline.layoutSubtreeIfNeeded()
        // Öğeler `NSOutlineRow`'dur; Swift dizisine çevrilemez
        // The elements are `NSOutlineRow`s, which do not bridge to a Swift array
        let rows = outline.value(forKey: "accessibilityRows") as? NSArray ?? []
        for number in 0..<min(rows.count, 4) {
            let element = rows[number]
            // Düzey ve açık olma durumu öznitelik arayüzünden okunur
            // The level and whether a row is open come from the attribute interface
            let object = element as AnyObject
            let level = object.accessibilityAttributeValue(.disclosureLevel)
            let open = object.accessibilityAttributeValue(.disclosing)
            let cell =
                outline.view(atColumn: 0, row: number, makeIfNecessary: true) as? NSTableCellView
            print(
                "accessibility row \(number): level \(level ?? "-"), open \(open ?? "-"), "
                    + "label \"\(cell?.textField?.accessibilityLabel() ?? "")\"")
        }
    }
}
