import AppKit
import BrowseCore
import ChartLayout
import LeasedAccess
import ScanCore
import SwiftUI

/// Grafiklerin tıklama ve süre denetimleri, görünmeyen bir pencerede, uydurma ağaçlarla.
/// Olaylar bu sürecin kuyruğuna konur, oradan alınır ve `hitTest`'in bulduğu görünüme verilir.
///
/// The click and timing checks of the charts, in a window that is not shown, on made-up trees.
/// Events are put in this process's queue, taken from it and given to the view `hitTest` finds.
@MainActor
enum ChartChecks {
    private static var failures = 0

    private static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("chart clicks: FAILED, \(message)")
        }
    }

    /// Bu aracın kendi ayarları; denetimden önce ve sonra silinir
    /// This tool's own settings, removed before and after the checks
    private static func forgetSettings() {
        for key in [ChartKind.storageKey, "detailPanelWidth"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private static let tree = SampleTree([
        .folder(
            "Films", [],
            [
                .folder("Trips", [], [.file("coast.mov", 30_000_000_000)]),
                .file("concert.mp4", 20_000_000_000),
                // Açılınca "Caches"ı listenin görünen yerinin altına iter
                // Opened, it pushes "Caches" below the visible part of the list
                .folder("Stills", [], (0..<20).map { .file("still \($0)", 1_000_000) }),
            ]),
        .folder("Music", [], [.file("songs", 25_000_000_000)]),
        .folder(
            "Caches", [],
            [.file("index", 24_000_000_000)]
                + (0..<60).map { .file("clip \($0)", UInt64(100 - $0) * 1_000_000) }),
        .file("notes.txt", 9_000_000_000),
    ])

    // MARK: Olaylar / Events

    private static func mouse(
        _ type: NSEvent.EventType, _ location: NSPoint, _ window: NSWindow, count: Int = 1
    ) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: count,
            pressure: type == .leftMouseUp ? 0 : 1)!
    }

    /// Basma, sürükleme ve bırakma; izleme döngüsü olmayan görünümler için de
    /// Press, drag and release, also for views without a tracking loop
    private static func press(
        at location: NSPoint, in window: NSWindow, dragTo: NSPoint? = nil, count: Int = 1
    ) {
        NSApp.postEvent(mouse(.leftMouseDown, location, window, count: count), atStart: false)
        if let dragTo {
            NSApp.postEvent(mouse(.leftMouseDragged, dragTo, window), atStart: false)
        }
        NSApp.postEvent(
            mouse(.leftMouseUp, dragTo ?? location, window, count: count), atStart: false)
        func next(_ mask: NSEvent.EventTypeMask) -> NSEvent? {
            NSApp.nextEvent(
                matching: mask, until: Date(timeIntervalSinceNow: 0.05), inMode: .default,
                dequeue: true)
        }
        guard let down = next(.leftMouseDown),
            let hit = window.contentView!.hitTest(down.locationInWindow)
        else {
            expect(false, "the click did not arrive")
            return
        }
        hit.mouseDown(with: down)
        while let event = next(.any) {
            switch event.type {
            case .leftMouseDragged: hit.mouseDragged(with: event)
            case .leftMouseUp: hit.mouseUp(with: event)
            default: NSApp.sendEvent(event)
            }
        }
    }

    private static func key(_ code: Int, _ characters: String, to window: NSWindow) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code))!
        window.firstResponder?.keyDown(with: event)
    }

    private static func arrow(_ key: Int) -> String {
        String(UnicodeScalar(key)!)
    }

    // MARK: Tıklamalar / Clicks

    static func clicks() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
            print("chart clicks: FAILED, timed out")
            exit(1)
        }
        forgetSettings()
        NSApplication.shared.finishLaunching()
        let browser = BrowserModel(tree: tree, rootName: "Clicks")
        let screen = BrowseView(
            browser: browser, reveal: Reveal { _ in false }, backToStart: {}, rescan: {})
        let (window, root) = host(
            AnyView(screen), size: CGSize(width: 1100, height: 720), appearance: .aqua)
        guard let chart = find(ChartView.self, in: root),
            let outline = find(NSOutlineView.self, in: root)
        else {
            print("chart clicks: FAILED, no chart or list")
            exit(1)
        }

        func update() {
            settle(root)
            chart.displayIfNeeded()
            for layer in chart.subviews {
                layer.displayIfNeeded()
            }
        }
        func index(_ node: NodeID) -> Int? {
            chart.scene?.index(of: .item(node))
        }
        func centre(of index: Int) -> NSPoint {
            chart.convert(chart.point(of: index), to: nil)
        }
        func click(_ index: Int?, _ what: String) {
            guard let index else {
                expect(false, "\(what) is not drawn")
                return
            }
            press(at: centre(of: index), in: window)
            update()
        }
        var listed: RowID? {
            (outline.item(atRow: outline.selectedRow) as? OutlineItem)?.id
        }
        func rowOf(_ node: NodeID) -> Int? {
            (0..<outline.numberOfRows).first {
                (outline.item(atRow: $0) as? OutlineItem)?.id == .item(node)
            }
        }
        func move(to index: Int) {
            chart.mouseMoved(with: mouse(.mouseMoved, centre(of: index), window, count: 0))
        }
        update()

        let films = tree.node("Films")
        let trips = tree.node("Films", "Trips")
        let caches = tree.node("Caches")

        // Üzerine gelme çizimi yenilemez / Hover redraws no chart
        var drawn = chart.drawCount
        expect(drawn > 0, "the chart was not drawn")
        for element in chart.scene!.elements.indices {
            move(to: element)
            expect(chart.hovered == element, "hover missed element \(element)")
            expect(!chart.isDrawingDue, "hover asked for the chart to be redrawn")
            update()
        }
        expect(chart.drawCount == drawn, "hover redrew the chart")

        // Düğüm: listede seçilir, üst klasörleri açılır / A node: selected, parents opened
        click(index(trips), "Trips")
        expect(browser.selection == .item(trips), "a click did not select the node")
        expect(listed == .item(trips), "the list does not show the selected node")
        expect(browser.expanded.contains(films), "the parent did not open")
        expect(chart.scene?.folder == trips, "the chart does not show the folder")
        expect(chart.framed == 0, "the folder is not framed at the centre")

        // Ortadaki düğüm üst klasöre / The centre to the parent folder
        click(0, "the centre")
        expect(browser.selection == .item(films), "the centre did not lead to the parent")
        expect(listed == .item(films), "the list did not follow the centre")

        // Listedeki seçim grafikte çerçevelenir, klasör aynıysa yeniden çizilmeden
        // A selection in the list is framed, without a redraw for the same folder
        let concert = tree.node("Films", "concert.mp4")
        if let row = rowOf(concert) {
            drawn = chart.drawCount
            outline.selectRowIndexes([row], byExtendingSelection: false)
            update()
            expect(chart.framed == index(concert) && chart.framed != nil, "the file is not framed")
            expect(chart.drawCount == drawn, "selecting in the same folder redrew the chart")
        } else {
            expect(false, "the list has no row for the file")
        }

        // Grup: listede klasörü açar ve en büyük öğesine kaydırır
        // A group: opens its folder in the list and scrolls to its largest item
        browser.setExpanded(tree.node("Films", "Stills"), true)
        browser.select(.item(caches))
        update()
        outline.scrollRowToVisible(0)
        update()
        let group = chart.scene!.elements.firstIndex { $0.role == .group }
        if let group, case .group(_, let rest) = chart.scene!.elements[group].content {
            click(group, "the group")
            expect(browser.selection == .item(caches), "the group did not select its folder")
            expect(browser.expanded.contains(caches), "the group did not open its folder")
            if let row = rowOf(rest.largest) {
                expect(
                    outline.rows(in: outline.visibleRect).contains(row),
                    "the list did not scroll to the group's largest item")
                // Baştan görünseydi bu denetim bir şey söylemezdi
                // Had it been visible from the top, the check above would say nothing
                expect(outline.visibleRect.minY > 0, "the group's largest item needed no scroll")
            } else {
                expect(false, "the group's largest item is not listed")
            }
        } else {
            expect(false, "there is no group node")
        }

        // Klavye: ilk ok seçiliden başlar, Return basar, grafik yeniden çizilmez
        // The keyboard: the first arrow starts at the selection, Return presses
        browser.select(.item(tree.root))
        update()
        window.makeFirstResponder(chart)
        drawn = chart.drawCount
        key(125, arrow(NSDownArrowFunctionKey), to: window)
        expect(chart.keyboardTarget == 0, "the first arrow did not start at the selection")
        key(125, arrow(NSDownArrowFunctionKey), to: window)
        let target = chart.keyboardTarget.flatMap { chart.scene?.elements[$0].content }
        expect(chart.drawCount == drawn, "moving with the arrows redrew the chart")
        key(36, "\r", to: window)
        update()
        if case .item(let node)? = target {
            expect(browser.selection == .item(node), "Return did not press the focused node")
        } else {
            expect(false, "the second arrow reached no item")
        }
        // Fareyle tıklayınca odak görünmez; Return hiçbir şeye basmaz
        // After a mouse click no focus shows, and Return presses nothing
        browser.select(.item(tree.root))
        update()
        click(index(films), "Films")
        expect(chart.keyboardTarget == nil, "a click left a keyboard focus")
        key(36, "\r", to: window)
        update()
        expect(browser.selection == .item(films), "Return after a click pressed something")

        // Tab ile gelince odak hemen görünür / Coming by Tab the focus shows at once
        window.makeFirstResponder(nil)
        let tab = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
        NSApp.postEvent(tab, atStart: true)
        _ = NSApp.nextEvent(
            matching: .keyDown, until: Date(timeIntervalSinceNow: 1), inMode: .default,
            dequeue: true)
        window.makeFirstResponder(chart)
        expect(chart.keyboardTarget == chart.framed, "no focus showed after Tab")

        // Eski bir erişilebilirlik öğesi başka bir şeye basmaz
        // An old accessibility element presses nothing else
        browser.select(.item(tree.root))
        update()
        let stale = chart.accessibleElements().first {
            $0.accessibilityLabel()?.hasPrefix("Films, ") == true
        }
        expect(stale?.accessibilityPerformPress() == true, "Films cannot be pressed")
        update()
        expect(stale?.accessibilityPerformPress() == false, "an old element could be pressed")
        expect(browser.selection == .item(films), "an old element pressed something else")

        // Ortadaki düğüme art arda tıklamak yukarı çıkar / Quick clicks on the centre climb
        browser.select(.item(trips))
        update()
        press(at: centre(of: 0), in: window)
        update()
        press(at: centre(of: 0), in: window, count: 2)
        update()
        expect(browser.selection == .item(tree.root), "a second quick click did not climb")

        expect(
            chart.accessibleElements().count == chart.scene!.elements.count,
            "not every node is an accessibility element")
        browser.select(.item(tree.root))
        update()
        if let element = chart.accessibleElements().first(where: {
            $0.accessibilityLabel()?.hasPrefix("Music, ") == true
        }) {
            expect(element.accessibilityPerformPress(), "the element cannot be pressed")
            update()
            expect(browser.selection == .item(tree.node("Music")), "pressing did not select")
        } else {
            expect(false, "no accessibility element is called Music")
        }

        // Görünüm seçimi saklanır / The chosen view is remembered
        browser.select(.item(tree.root))
        update()
        if let segments = find(NSSegmentedControl.self, in: root) {
            // Parçalı düğme görünmeyen pencerede fareyi izlemez; seçimi ve işi elle verilir
            // The segmented button tracks no mouse in a window that is not shown: its choice
            // and action are given by hand
            segments.selectedSegment = 1
            segments.sendAction(segments.action, to: segments.target)
            update()
            expect(chart.scene?.kind == .ring, "the ring view did not show")
            expect(
                UserDefaults.standard.string(forKey: ChartKind.storageKey) == "ring",
                "the view was not remembered")
            // Halkada bir yay / An arc of the ring
            click(index(trips), "the arc of Trips")
            expect(browser.selection == .item(trips), "a click did not select the arc")
            expect(chart.scene?.kind == .ring, "the view changed with the folder")
            // Yeni açılan bir ekran saklanan görünümle gelir
            // A screen opened afresh comes up in the stored view
            let again = BrowseView(
                browser: BrowserModel(tree: tree, rootName: "Again"), reveal: Reveal { _ in false },
                backToStart: {}, rescan: {})
            let (second, secondRoot) = host(
                AnyView(again), size: CGSize(width: 1100, height: 720), appearance: .aqua)
            expect(
                find(ChartView.self, in: secondRoot)?.scene?.kind == .ring,
                "a new screen did not open in the remembered view")
            second.contentView = nil
        } else {
            expect(false, "there is no view switch")
        }

        // Ayırıcı: sürüklemek genişletir, çift tıklama geri döndürür
        // The divider: dragging widens, a double click goes back
        if let divider = find(ChartDividerView.self, in: root) {
            let before = chart.bounds.width
            let middle = NSPoint(x: divider.bounds.midX, y: divider.bounds.midY)
            let start = divider.convert(middle, to: nil)
            press(at: start, in: window, dragTo: NSPoint(x: start.x - 90, y: start.y))
            update()
            expect(chart.bounds.width > before + 60, "dragging did not widen the panel")
            let wide = divider.convert(middle, to: nil)
            press(at: wide, in: window, count: 2)
            update()
            expect(abs(chart.bounds.width - before) < 1, "a double click did not reset the width")
        } else {
            expect(false, "there is no divider")
        }

        window.contentView = nil
        forgetSettings()
        afterAMove()
        forgetSettings()
        if failures > 0 {
            exit(1)
        }
        print("chart clicks: ok")
    }

    private final class Count {
        var value = 0
    }

    /// Ekrandaki bir grafiğin altından öğe taşınır: çizim yenilenir, üzerine gelme kalkar, klavye
    /// odağı ve eski erişilebilirlik öğesi gidene basmaz, eski sahne hiçbir şey yapmaz
    ///
    /// An item moves away under a chart on screen: it is drawn again, the hover is gone, neither
    /// the keyboard focus nor an old accessibility element presses what went, and the old scene
    /// does nothing
    private static func afterAMove() {
        let revealed = Count()
        let reveal = Reveal { _ in
            revealed.value += 1
            return true
        }
        let browser = BrowserModel(tree: PictureTree(base: tree), rootName: "Move")
        let screen = BrowseView(browser: browser, reveal: reveal, backToStart: {}, rescan: {})
        let (window, root) = host(
            AnyView(screen), size: CGSize(width: 1100, height: 720), appearance: .aqua)
        defer { window.contentView = nil }
        guard let chart = find(ChartView.self, in: root) else {
            expect(false, "there is no chart to move under")
            return
        }
        func update() {
            settle(root)
            chart.displayIfNeeded()
        }
        update()
        let music = tree.node("Music")
        guard let old = chart.scene, let index = old.index(of: .item(music)),
            let element = chart.accessibleElements().first(where: {
                $0.accessibilityLabel()?.hasPrefix("Music, ") == true
            })
        else {
            expect(false, "Music is not drawn")
            return
        }
        window.makeFirstResponder(chart)
        for _ in old.elements
        where chart.keyboardTarget.map({ old.elements[$0].content }) != .item(music) {
            key(125, arrow(NSDownArrowFunctionKey), to: window)
        }
        expect(chart.keyboardTarget == index, "the arrows did not reach Music")
        chart.mouseMoved(
            with: mouse(
                .mouseMoved, chart.convert(chart.point(of: index), to: nil), window, count: 0))
        expect(chart.hovered == index, "Music was not hovered")
        let drawn = chart.drawCount

        let flow = TrashFlow(
            service: PictureTrashService(),
            measure: { nodes, tree, _ in nodes.reduce(0) { $0 + tree.sizes(of: $1).allocated } })
        flow.review(
            [music], of: browser,
            lease: AccessLease.forTesting(directory: URL(filePath: "/Made Up")))
        wait(flow)
        flow.confirm()
        wait(flow)
        update()

        expect(chart.scene?.index(of: .item(music)) == nil, "the moved item stayed in the chart")
        expect(chart.drawCount > drawn, "the chart was not drawn again after the move")
        expect(chart.hovered == nil, "the hover stayed after the move")
        expect(
            chart.keyboardTarget.map { chart.scene!.elements.indices.contains($0) } == true,
            "the keyboard focus is on nothing after the move")
        expect(!element.accessibilityPerformPress(), "the element of a moved item was pressed")

        // Eski sahne geri konsa da iş yapmaz / Put back, the old scene still does nothing
        let selection = browser.selection
        chart.show(old, scale: 1, framed: nil)
        chart.onAct(index)
        chart.onReveal(index)
        settle(root)
        expect(browser.selection == selection, "the old scene changed the selection")
        expect(revealed.value == 0, "the old scene showed an item in Finder")
    }

    // MARK: Süreler / Timings

    private static func milliseconds(_ work: () -> Void) -> Double {
        let start = ContinuousClock.now
        work()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1_000
            + Double(elapsed.components.attoseconds) / 1e15
    }

    private static func report(_ name: String, _ values: [Double]) {
        let sorted = values.sorted()
        print(
            String(
                format: "%@: median %.2f ms, 95th %.2f ms, max %.2f ms (%d times)", name,
                sorted[sorted.count / 2], sorted[sorted.count * 95 / 100], sorted.last!,
                sorted.count))
    }

    /// 7 klasör, 84 alt klasör ve 1.408 dosya: tam 1.499 yay. Dosyaların yarısı taralı, yarısı
    /// noktalıdır; en pahalı hal budur.
    ///
    /// 7 folders, 84 inner folders and 1,408 files: 1,499 arcs exactly. Half the files are hatched
    /// and half dotted, the dearest case.
    private static func dense(marked: Bool = true) -> SampleTree {
        SampleTree(
            (0..<7).map { outer in
                .folder(
                    "folder \(outer)", [],
                    (0..<12).map { inner in
                        let number = outer * 12 + inner
                        return .folder(
                            "inner \(inner)", [],
                            (0..<(number < 64 ? 17 : 16)).map { file in
                                .file(
                                    "file \(file)", 1_000_000_000,
                                    marked ? file % 2 == 0 ? .mayShareBlocks : .readFailed : [])
                            })
                    })
            })
    }

    /// 2x çözünürlükte, ekran dışı bir arka belleğe çizim
    /// Drawing into an off-screen backing store at 2x
    private static func drawings(_ scene: ChartScene, _ name: String) {
        let width = Int(ceil(scene.size.width)) * 2
        let height = Int(ceil(scene.size.height)) * 2
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 2, y: -2)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }
        var times: [Double] = []
        // İşlemci süresi, yüklü bir Mac'te bekleme süresini saymaz
        // Processor time leaves out the waiting on a busy Mac
        var processor: [Double] = []
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            MainActor.assumeIsolated {
                for _ in 0..<101 {
                    let before = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    times.append(
                        milliseconds {
                            context.clear(CGRect(origin: .zero, size: scene.size))
                            ChartRenderer.draw(scene, in: context)
                            context.flush()
                        })
                    processor.append(
                        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - before) / 1e6)
                }
            }
        }
        print(String(format: "%@, first drawing: %.2f ms", name, times[0]))
        report(name, Array(times.dropFirst()))
        report("    of which processor time", Array(processor.dropFirst()))
    }

    static func timing() {
        // Uygulamada çizim, öndeki uygulamanın ana iş parçacığındadır; bu araç arka plandadır
        // The app draws on the main thread of a front app; this tool is in the background
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        var load = [0.0, 0.0, 0.0]
        getloadavg(&load, 3)
        print(
            String(
                format: "load of the Mac: %.1f %.1f %.1f, %d cores", load[0], load[1], load[2],
                ProcessInfo.processInfo.activeProcessorCount))
        let otherData = "Other data"
        let tree = dense()
        let browser = BrowserModel(tree: tree, rootName: "Timing")
        let ring = ChartScene.make(
            .ring, of: browser, size: CGSize(width: 752, height: 376), text: ChartStyle.text,
            otherDataName: otherData, minimumAngle: 0.001)
        print("arcs: \(ring.elements.count)")
        drawings(ring, "draw \(ring.elements.count) arcs, 752 x 376 at 2x")
        let plain = BrowserModel(tree: dense(marked: false), rootName: "Timing")
        drawings(
            ChartScene.make(
                .ring, of: plain, size: CGSize(width: 752, height: 376), text: ChartStyle.text,
                otherDataName: otherData, minimumAngle: 0.001),
            "draw 1499 arcs without patterns")
        let nodes = ChartScene.make(
            .nodes, of: browser, size: CGSize(width: 752, height: 700), text: ChartStyle.text,
            otherDataName: otherData)
        drawings(nodes, "draw \(nodes.elements.count) nodes, 752 x 700 at 2x")

        let many = SampleTree([
            .folder(
                "huge", [],
                (0..<100_000).map { .file("file \($0)", UInt64(($0 &* 7_919) % 90_000 + 1)) })
        ])
        let big = BrowserModel(tree: many, rootName: "Timing")
        big.select(.item(many.node("huge")))
        for kind in ChartKind.allCases {
            var times: [Double] = []
            for _ in 0..<11 {
                times.append(
                    milliseconds {
                        _ = ChartScene.make(
                            kind, of: big, size: CGSize(width: 352, height: 390),
                            text: ChartStyle.text, otherDataName: otherData)
                    })
            }
            report("lay out a folder of 100,000 items, \(kind.rawValue)", times)
        }

        for kind in ChartKind.allCases {
            let scene = ChartScene.make(
                kind, of: big, size: CGSize(width: 352, height: 390), text: ChartStyle.text,
                otherDataName: otherData)
            var times: [Double] = []
            for step in 0..<101 {
                let size = CGSize(width: 352 + Double(step) * 4, height: 390)
                times.append(milliseconds { _ = scene.resized(to: size, text: ChartStyle.text) })
            }
            report("resize the chart of that folder, \(kind.rawValue)", times)
        }

        var hits: [Double] = []
        for number in 0..<101 {
            let point = CGPoint(x: Double(number) * 7.4, y: 200)
            hits.append(milliseconds { _ = ring.index(at: point) })
        }
        report("find the arc under the pointer", hits)

        let view = ChartView(frame: CGRect(x: 0, y: 0, width: 760, height: 384))
        view.show(ring, scale: 1, framed: nil)
        view.layoutSubtreeIfNeeded()
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        let marks = view.subviews[1]
        let layer = marks.bitmapImageRepForCachingDisplay(in: marks.bounds)!
        var moves: [Double] = []
        for number in 0..<101 {
            let index = (number * 53) % ring.elements.count
            let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: view.convert(view.point(of: index), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0)!
            moves.append(
                milliseconds {
                    view.mouseMoved(with: event)
                    marks.cacheDisplay(in: marks.bounds, to: layer)
                })
        }
        report("hover over an arc, with its layer drawn", moves)
    }
}
