import AppKit
import BrowseCore
import FileAccess
import LeasedAccess
import ScanCore
import SwiftUI
import Synchronization
import VolumeInfo

/// Akışın tamamı klavyeyle: uygulamanın gerçek menü çubuğu kurulur, pencere görünmeden tutulur ve
/// tuşlar AppKit'in sırasıyla verilir: pencerenin kısayolları, menü, odaktaki görünüm. Tarama ve
/// taşıma sahtedir; hiçbir dosyaya dokunulmaz. Her ekranda erişilebilirlik ağacı da gezilir.
///
/// The whole flow with the keyboard: the real menu bar of the app is built, the window is kept
/// out of sight and keys are given in AppKit's order: the window's key equivalents, the menu, the
/// view with the focus. The scan and the move are stand-ins; no file is touched. The
/// accessibility tree is walked on every screen too.
struct KeysApp: App {
    @NSApplicationDelegateAdaptor(KeysDelegate.self) private var delegate

    var body: some Scene {
        Window(Text(verbatim: "Keys"), id: "keys") { EmptyView() }
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            .commands { KeyChecks.commands }
        // Menüdeki "Ayarlar…" için; hiç açılmaz / For "Settings…" in the menu; it is never opened
        Settings { EmptyView() }
    }
}

final class KeysDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ana kuyruğun bir bloğundan çalışsa iç içe dönen döngü o kuyruğu boşaltmazdı
        // Run from a block of the main queue, the nested run loop would not drain that queue
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in
            MainActor.assumeIsolated { KeyChecks.run() }
        }
    }
}

/// Test bırakana dek bitmeyen tarama / A scan that does not end until the check lets it
final class HeldScan: RunningScan {
    let number = 1
    let progress = AsyncStream<ScanProgress> { $0.finish() }
    private let gate: AsyncStream<Void>
    let open: AsyncStream<Void>.Continuation

    init() {
        (gate, open) = AsyncStream.makeStream()
    }

    func tree() async throws(ScanError) -> any TreeReading {
        for await _ in gate {
            break
        }
        return PictureTree()
    }

    func cancel() {
        open.finish()
    }
}

final class Scans: Sendable {
    private let last = Mutex<HeldScan?>(nil)

    func begin() -> HeldScan {
        let scan = HeldScan()
        last.withLock { $0 = scan }
        return scan
    }

    func finish() {
        last.withLock { $0?.open.yield() }
    }
}

struct HeldStarter: ScanStarting {
    let scans: Scans

    func start(_ lease: AccessLease) throws(ScanError) -> any RunningScan {
        scans.begin()
    }
}

struct MadeUpPicker: LocationAccess {
    @MainActor
    func selectLocation() async -> AccessLease? {
        .forTesting(directory: URL(filePath: "/Made Up"))
    }
}

private final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}

@MainActor
enum KeyChecks {
    static let scans = Scans()
    static let session: SessionModel = {
        var environment = SessionEnvironment()
        environment.starter = HeldStarter(scans: scans)
        environment.picker = MadeUpPicker()
        environment.inspect = { path in
            ScanTarget(
                path: path,
                volume: VolumeLocation(
                    mountPoint: path == "/" ? "/" : "/Volumes/Made Up", isLocal: true))
        }
        let disks = Sample.disks
        environment.listDisks = { disks }
        environment.measure = { _ in nil }
        environment.mountPoints = { ["/", "/Volumes/Made Up", "/Volumes/Spare"] }
        let explained = Flag()
        environment.introMemory = IntroMemory(
            wasShown: { _ in explained.isSet }, markShown: { _ in explained.set() })
        environment.trash = PictureTrashService()
        environment.measureFreed = { _, _, _ in 0 }
        return SessionModel(environment: environment)
    }()

    private static var failures = 0
    static var window: NSWindow!
    static var root: NSView!
    private static var shown: [String] = []
    static var said: [String] = []

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("key checks: FAILED, \(message)")
        }
    }

    static func pass(_ seconds: Double = 0.15) {
        let end = Date(timeIntervalSinceNow: seconds)
        repeat {
            root.layoutSubtreeIfNeeded()
            window.attachedSheet?.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        } while Date() < end
    }

    static func wait(_ message: String, until condition: () -> Bool) {
        let end = Date(timeIntervalSinceNow: 5)
        while !condition(), Date() < end {
            pass(0.05)
        }
        expect(condition(), message)
        pass()
    }

    // MARK: Tuşlar / Keys

    enum Key {
        case up, down, left, right, enter, escape, space, tab, delete
        case letter(String)

        var characters: String {
            switch self {
            case .up: String(UnicodeScalar(NSUpArrowFunctionKey)!)
            case .down: String(UnicodeScalar(NSDownArrowFunctionKey)!)
            case .left: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
            case .right: String(UnicodeScalar(NSRightArrowFunctionKey)!)
            case .enter: "\r"
            case .escape: "\u{1b}"
            case .space: " "
            case .tab: "\t"
            // Donanımdaki silme tuşunun komutla verdiği karakter; menü bununla eşleşir
            // What the hardware delete key gives with Command; the menu matches this one
            case .delete: "\u{8}"
            case .letter(let letter): letter
            }
        }

        var code: UInt16 {
            switch self {
            case .up: 126
            case .down: 125
            case .left: 123
            case .right: 124
            case .enter: 36
            case .escape: 53
            case .space: 49
            case .tab: 48
            case .delete: 51
            case .letter: 0
            }
        }
    }

    private static func event(
        _ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags, in target: NSWindow,
        isRepeat: Bool = false
    ) -> NSEvent {
        let made = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: isRepeat, keyCode: code)!
        // `NSApp.currentEvent` bu tuş olsun diye kuyruktan geçer
        // Through the queue, so that `NSApp.currentEvent` is this key
        NSApp.postEvent(made, atStart: true)
        return NSApp.nextEvent(
            matching: .keyDown, until: Date(timeIntervalSinceNow: 1), inMode: .default,
            dequeue: true) ?? made
    }

    static func press(_ key: Key, _ flags: NSEvent.ModifierFlags = []) {
        let target = window.attachedSheet ?? window!
        // Donanım, üst karakterle Sekme için ayrı bir karakter verir
        // The hardware gives a character of its own for Tab with Shift
        var characters = key.characters
        if case .tab = key, flags.contains(.shift) {
            characters = "\u{19}"
        }
        let event = event(characters, key.code, flags, in: target)
        if flags.contains(.command) {
            refreshMenus()
        }
        if !target.performKeyEquivalent(with: event),
            !(flags.contains(.command) && NSApp.mainMenu!.performKeyEquivalent(with: event))
        {
            target.sendEvent(event)
        }
        pass()
    }

    /// Esc'yi `press` gibi kısayol olarak sormadan pencereye verir: tuşu AppKit dağıtır, önce
    /// odaktaki görünüme, o almazsa pencerenin görünümlerine kısayol olarak. `NSApp.sendEvent`
    /// etkinleşemeyen bu süreçte hiçbir pencereye tuş ulaştırmaz.
    ///
    /// Gives Esc to the window without asking for a key equivalent first, as `press` does: AppKit
    /// delivers it, to the view with the focus and, if that does not take it, to the views of the
    /// window as a key equivalent. `NSApp.sendEvent` delivers a key to no window in this process,
    /// which cannot become active.
    static func sendEscape(isRepeat: Bool = false) {
        window.sendEvent(
            event(Key.escape.characters, Key.escape.code, [], in: window, isRepeat: isRepeat))
        pass()
    }

    // MARK: Menü / The menu

    /// `AppKit` menüyü açmadan ve bir kısayolu denemeden önce yapar; `SwiftUI` o an tazeler
    /// What `AppKit` does before it opens a menu or tries a key equivalent; `SwiftUI` refreshes it
    /// then
    static func refreshMenus() {
        // İlk çağrı `SwiftUI`'ye sorar, yanıtı bir sonraki turda menüye yazılır
        // The first call asks `SwiftUI`; the answer is in the menu after another turn
        for _ in 0..<2 {
            for case let menu? in (NSApp.mainMenu?.items ?? []).map(\.submenu) {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
            }
            pass()
        }
    }

    private static func item(_ menu: String, _ title: String) -> NSMenuItem? {
        refreshMenus()
        let found = NSApp.mainMenu?.items.first { $0.submenu?.title == menu }?.submenu
        return found?.items.first { $0.title == title }
    }

    /// Kısayol karakterlerinin tuş kodları; `[` Türkçe düzende aynı tuşta `ğ` olur
    /// The key codes of the shortcut characters; `[` is `ğ` on the same key of a Turkish layout
    private static let codes: [String: CGKeyCode] = [
        "o": 31, "r": 15, "u": 32, "1": 18, "2": 19, "0": 29, "[": 33, "ğ": 33, "]": 30, "ü": 30,
        "\u{8}": 51,
        String(UnicodeScalar(NSLeftArrowFunctionKey)!): 123,
        String(UnicodeScalar(NSRightArrowFunctionKey)!): 124,
    ]

    /// Satırın kendi kısayoluna sistemin ürettiği bir tuş olayıyla basar
    /// Presses the item's own key equivalent with a key event made by the system
    private static func shortcut(_ menu: String, _ title: String) {
        guard let item = item(menu, title), let code = codes[item.keyEquivalent] else {
            expect(false, "there is no key for \(menu) > \(title)")
            return
        }
        expect(item.isEnabled, "\(menu) > \(title) is off")
        let pressed = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        var flags: CGEventFlags = []
        for (modifier, flag) in [
            (NSEvent.ModifierFlags.command, CGEventFlags.maskCommand),
            (.shift, .maskShift), (.option, .maskAlternate), (.control, .maskControl),
        ] where item.keyEquivalentModifierMask.contains(modifier) {
            flags.insert(flag)
        }
        pressed.flags = flags
        let event = NSEvent(cgEvent: pressed)!
        if !window.performKeyEquivalent(with: event) {
            expect(
                NSApp.mainMenu!.performKeyEquivalent(with: event),
                "nothing takes the key of \(menu) > \(title)")
        }
        pass()
    }

    // MARK: Erişilebilirlik / Accessibility

    private static let controls: Set<String> = [
        "AXButton", "AXRadioButton", "AXRadioGroup", "AXCheckBox", "AXPopUpButton", "AXSplitter",
        "AXLink", "AXImage", "AXOutline", "AXTable", "AXList", "AXProgressIndicator",
        "AXMenuButton",
        "AXDisclosureTriangle", "AXTextField", "AXBusyIndicator",
    ]

    static func words(_ element: AnyObject) -> String {
        let value = (element as? NSObject).flatMap {
            $0.responds(to: NSSelectorFromString("accessibilityValue"))
                ? $0.value(forKey: "accessibilityValue") as? String : nil
        }
        let label: String? = element.accessibilityLabel?() ?? nil
        let title: String? = element.accessibilityTitle?() ?? nil
        return [label, title, value].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    }

    private static func walk(
        _ element: AnyObject, depth: Int, parent: String, screen: String, into lines: inout [String]
    ) {
        let role = element.accessibilityRole?()?.rawValue ?? "-"
        let name = words(element)
        lines.append(String(repeating: "  ", count: depth) + "\(role) \(name)")
        if controls.contains(role), name.isEmpty {
            // Ayırıcının değeri sayıdır, adı etiketidir; öbürlerinin bir adı olmalı
            // Every control needs a name
            expect(false, "\(screen): a \(role) has no name")
        }
        guard depth < 40, role != "AXScrollBar", let children = element.accessibilityChildren?()
        else {
            return
        }
        for child in children {
            walk(child as AnyObject, depth: depth + 1, parent: name, screen: screen, into: &lines)
        }
    }

    private static var trees: [String] = []

    static func audit(_ screen: String) {
        var lines = ["== \(screen)"]
        let view = window.attachedSheet?.contentView ?? root!
        walk(view, depth: 0, parent: "", screen: screen, into: &lines)
        expect(lines.count > 3, "\(screen): the accessibility tree is empty")
        trees.append(lines.joined(separator: "\n"))
    }

    static func elements(_ role: String, in element: AnyObject? = nil) -> [AnyObject] {
        let element = element ?? window.attachedSheet?.contentView ?? root!
        var found: [AnyObject] = []
        if element.accessibilityRole?()?.rawValue == role {
            found.append(element)
        }
        for child in element.accessibilityChildren?() ?? [] {
            found += elements(role, in: child as AnyObject)
        }
        return found
    }

    static func button(_ name: String) -> AnyObject? {
        elements("AXButton").first { words($0).hasPrefix(name) }
    }

    // MARK: Akış / The flow

    private static var browser: BrowserModel? {
        if case .browsing(let browser) = session.screen { browser } else { nil }
    }

    private static var outline: NSOutlineView? { find(NSOutlineView.self, in: root) }
    private static var chart: ChartView? { find(ChartView.self, in: root) }

    static var isListFocused: Bool {
        outline.map { window.firstResponder === $0 } == true
    }

    private static var screenName: String {
        switch session.screen {
        case .start: "start"
        case .explainingAccess: "intro"
        case .scanning: "scanning"
        case .browsing: "browsing"
        case .problem: "problem"
        }
    }

    static func run() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
            print("key checks: FAILED, timed out")
            exit(1)
        }
        for key in [ChartKind.storageKey, "detailPanelWidth"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // SwiftUI erişilebilirlik ağacını yalnızca sorulunca kurar; bu sürecin kendi ayarıdır
        // SwiftUI builds its accessibility tree only when asked for; a setting of this process
        NSApp.accessibilitySetValue(
            true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        Announcer.say = { said.append($0) }

        var view = RootView(
            session: session,
            reveal: Reveal { path in
                shown.append(path)
                return !path.hasSuffix("Harbour.mov")
            },
            openTrash: {}, opener: SettingsOpener { _ in true })
        view.updates = updates
        view.updateActions = updateActions
        let hosting = NSHostingView(
            rootView: view.environment(\.controlActiveState, .key))
        hosting.frame = CGRect(x: 0, y: 0, width: 1100, height: 720)
        hosting.sizingOptions = []
        window = NSWindow(
            contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.contentView = hosting
        root = hosting
        // Sayfa yalnızca sıraya alınmış bir pencerede açılır; görünmez ve tıklanmaz
        // A sheet opens on a window that is ordered in only; it is unseen and takes no click
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        pass(0.5)

        updatesOnTheStartScreen()
        settingsAtTheStart()
        startAndScan()
        settingsDuringAScan()
        listAndCharts()
        voiceOver()
        chartMenu()
        scrolledAway()
        markStays()
        moving()
        panels()
        groupStaysPut()
        settingsWithAResult()
        selectionStaysInSight()
        leaving()
        settingsQuestionFallsAway()

        if let folder = CommandLine.arguments.dropFirst(2).first {
            try? trees.joined(separator: "\n\n").write(
                to: URL(filePath: folder).appending(path: "accessibility.txt"), atomically: true,
                encoding: .utf8)
        }
        if failures > 0 {
            exit(1)
        }
        print("key checks: ok")
        exit(0)
    }

    private static func startAndScan() {
        wait("no disks on the start screen") { !session.disks.isEmpty }
        audit("start")

        // Return başlangıç diskini tarar; ilk kez açıklama gelir
        // Return scans the startup disk; the first time the explanation comes
        press(.enter)
        wait("Return did not scan the startup disk, \(screenName)") { screenName == "intro" }
        audit("intro")
        // Açıklama ekranı taramanın iptali değildir / The explanation is not a cancelled scan
        pass(0.4)
        expect(!said.contains("Scan cancelled"), "a cancel was said over the explanation")
        press(.escape)
        wait("Escape did not leave the explanation") { screenName == "start" }
        press(.enter)
        wait("no explanation again") { screenName == "intro" }
        press(.enter, .command)
        wait("Command-Return did not scan, \(screenName)") { screenName == "scanning" }
        audit("scanning")
        expect(said.last?.hasPrefix("Scanning ") == true, "the start of the scan was not said")
        press(.escape)
        wait("Escape did not cancel the scan") { screenName == "start" }
        wait("the cancel was not said") { said.last == "Scan cancelled" }

        press(.enter)
        wait("Return did not scan, \(screenName)") { screenName == "scanning" }
        scans.finish()
        wait("the scan did not end in a result") { screenName == "browsing" }
        wait("the end of the scan was not said") { said.last?.hasPrefix("Scan finished.") == true }
        wait("the list does not have the focus after a scan") { isListFocused }
    }

    private static func listAndCharts() {
        guard let browser, let outline else {
            expect(false, "there is no list")
            return
        }
        audit("result")
        let tree = browser.tree
        let rows = browser.rows(of: tree.root)
        press(.down)
        expect(browser.selection == rows[0], "Down did not select the first item")
        press(.right)
        expect(browser.expanded.count == 2, "Right did not open the folder")
        press(.left)
        expect(browser.expanded.count == 1, "Left did not close the folder")

        shortcut("View", "Ring")
        wait("the key did not switch to the ring") { chart?.scene?.kind == .ring }
        audit("result, ring")
        shortcut("View", "Nodes")
        wait("the key did not switch back to the nodes") { chart?.scene?.kind == .nodes }

        // Sekme sırası: liste, görünüm seçici, grafik ve geri
        // The Tab order: list, view switch, chart and back
        window.makeFirstResponder(outline)
        var seen: [String] = []
        for _ in 0..<6 {
            press(.tab)
            let name = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            seen.append(name)
            if window.firstResponder === chart {
                break
            }
        }
        expect(window.firstResponder === chart, "Tab did not reach the chart: \(seen)")
        guard let chart else {
            return
        }
        expect(chart.keyboardTarget != nil, "the chart shows no focus after Tab")
        press(.tab, .shift)
        expect(window.firstResponder !== chart, "Shift-Tab did not leave the chart")
        for _ in 0..<6 where !isListFocused {
            press(.tab, .shift)
        }
        expect(isListFocused, "Shift-Tab did not come back to the list")
        expect((outline as? ListOutlineView)?.showsKeyboardFocus == true, "no focus frame on list")
        expect(
            (outline as? ListOutlineView)?.focusFrame.frame.size
                == outline.enclosingScrollView?.bounds.size,
            "the focus frame does not cover the list: \(String(describing: (outline as? ListOutlineView)?.focusFrame.frame)) in \(String(describing: outline.enclosingScrollView?.bounds))"
        )
        expect(browser.chartTarget == nil, "a chart without the focus still aims")

        window.makeFirstResponder(chart)
        press(.right)
        expect(chart.keyboardTarget != nil, "an arrow shows no focus in the chart")
        press(.escape)
        expect(chart.keyboardTarget == nil, "Escape did not drop the focus mark")
        wait("Escape did not give the focus back to the list") { isListFocused }
        expect(browser.chartTarget == nil, "the chart still aims after Escape")
    }

    /// Grafikteki odak `matches` olan öğeye gelene dek aşağı ok
    /// Down arrows until the focus of the chart is on an element that `matches`
    private static func focusInChart(_ matches: (ChartElement) -> Bool) -> ChartElement? {
        guard let chart, let scene = chart.scene else {
            return nil
        }
        window.makeFirstResponder(chart)
        for _ in 0..<(scene.elements.count + 1) {
            if let target = chart.keyboardTarget, matches(scene.elements[target]) {
                return scene.elements[target]
            }
            press(.down)
        }
        return nil
    }

    private static var confirmation: TrashConfirmation? {
        if case .confirming(let confirmation) = session.trash.phase { confirmation } else { nil }
    }

    private static var isIdle: Bool {
        if case .idle = session.trash.phase { true } else { false }
    }

    private static func names(_ actions: [NSAccessibilityCustomAction]?) -> [String] {
        (actions ?? []).map(\.name)
    }

    /// Satırların ve grafik öğelerinin adı ve eylemleri / Names and actions of rows and elements
    private static func voiceOver() {
        guard let outline, let chart, let scene = chart.scene, let browser else {
            return
        }
        for row in 0..<outline.numberOfRows {
            let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NameCellView
            let name = cell?.textField
            expect(name?.accessibilityLabel()?.isEmpty == false, "row \(row) has no name")
            let actions = names(name?.accessibilityCustomActions())
            expect(actions.contains("Show in Finder"), "row \(row) has no Show in Finder action")
            let id = (outline.item(atRow: row) as? OutlineItem)?.id
            expect(
                actions.contains("Move to Trash…")
                    == (id != nil && id != .item(browser.tree.root) && id.map(isItem) == true),
                "the move action of row \(row) is wrong: \(actions)")
        }
        let elements = (chart.accessibilityChildren() ?? []).compactMap {
            $0 as? ChartAccessibilityElement
        }
        expect(elements.count == scene.elements.count, "not every element of the chart is read")
        for element in elements {
            let index = scene.elements.indices.first {
                scene.elements[$0].content == element.content
            }
            guard let index else {
                expect(false, "an element of the chart is not in the scene")
                continue
            }
            let shown = scene.elements[index]
            expect(element.accessibilityLabel()?.isEmpty == false, "an element has no name")
            expect(element.accessibilityRole() == .button, "an element is not a button")
            let actions = names(element.accessibilityCustomActions())
            expect(actions.first == "Show in Finder", "no Show in Finder on \(shown.name)")
            if shown.role == .centre || shown.role == .group {
                expect(!actions.contains("Move to Trash…"), "a move is offered for \(shown.name)")
            }
        }
        expect(
            elements.contains {
                names($0.accessibilityCustomActions()).contains("Move to Trash…")
            },
            "no element of the chart offers a move")
    }

    private static func isItem(_ id: RowID) -> Bool {
        if case .item = id { true } else { false }
    }

    /// Sağ tık menüsü yalnızca tıklanan öğeyedir ve seçimi değiştirmez
    /// The context menu is about the clicked item alone and does not change the selection
    private static func chartMenu() {
        guard let chart, let scene = chart.scene, let browser else {
            return
        }
        let elements = (chart.accessibilityChildren() ?? []).compactMap {
            $0 as? ChartAccessibilityElement
        }
        let before = browser.selection
        var checked: Set<String> = []
        for element in elements {
            guard let shown = scene.elements.first(where: { $0.content == element.content })
            else {
                continue
            }
            let frame = element.accessibilityFrame()
            let point = window.convertPoint(
                fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let click = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                pressure: 1)!
            guard let menu = chart.menu(for: click), let move = menu.items.last else {
                continue
            }
            expect(move.representedObject != nil, "a menu without a target")
            expect(browser.selection == before, "a right click changed the selection")
            checked.insert(String(describing: shown.role))
            expect(menu.items.count == 4, "the context menu has \(menu.items.count) items")
            if shown.role == .centre || shown.role == .group {
                expect(!move.isEnabled, "the menu offers to move \(shown.name)")
                expect(move.subtitle?.isEmpty == false, "no reason for \(shown.name)")
            } else if move.isEnabled {
                expect(move.subtitle?.isEmpty != false, "a reason on an enabled move")
            }
            chart.menuDidClose(menu)
        }
        expect(checked.count >= 2, "the context menu was tried on \(checked) only")
    }

    /// Kaydırılıp ya da pencere küçülüp görünmez olan işaret taşınamaz
    /// A mark scrolled or resized out of sight cannot be moved
    private static func scrolledAway() {
        guard let chart, let scroll = chart.enclosingScrollView,
            let document = scroll.documentView, let browser
        else {
            expect(false, "scrolledAway has no chart to try")
            return
        }
        // Diskin rakamları paneli uzatır / The figures of the disk make the panel long
        let selected = browser.selection
        browser.select(.item(browser.tree.root))
        window.setContentSize(NSSize(width: 1100, height: 520))
        pass(0.4)
        window.makeFirstResponder(chart)
        press(.right)
        press(.right)
        expect(
            browser.chartTarget?.isOutOfSight == false,
            "the chart does not aim with its mark in sight"
        )
        let marked = browser.chartTarget
        let end = max(0, document.frame.height - scroll.contentView.bounds.height)
        expect(
            end > chart.frame.height / 2,
            "the panel does not scroll far enough to try this: \(end), chart \(chart.frame.height)")
        document.scroll(NSPoint(x: 0, y: document.isFlipped ? end : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        pass(0.4)
        expect(browser.chartTarget?.isOutOfSight == true, "a mark out of sight is not told")
        expect(browser.commandRefusal == .markOutOfSight, "a mark out of sight can still be moved")
        press(.delete, .command)
        expect(window.attachedSheet == nil, "⌘⌫ asked about an item out of sight")
        document.scroll(NSPoint(x: 0, y: document.isFlipped ? 0 : end))
        scroll.reflectScrolledClipView(scroll.contentView)
        pass(0.4)
        expect(browser.chartTarget == marked, "a mark back in sight does not aim again")
        // Ok tuşu yeni işareti görünüme getirir / An arrow brings the new mark into sight
        document.scroll(NSPoint(x: 0, y: document.isFlipped ? end : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        pass(0.4)
        press(.left)
        expect(
            chart.keyboardTarget.map { chart.visibleRect.contains(chart.point(of: $0)) } == true,
            "an arrow leaves the mark out of sight")
        expect(browser.chartTarget?.isOutOfSight == false, "the mark in sight is told as hidden")
        press(.escape)

        // Pencere küçülünce de / On a smaller window too
        window.setContentSize(NSSize(width: 1100, height: 720))
        pass(0.4)
        document.scroll(.zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        window.makeFirstResponder(chart)
        press(.right)
        let elements = chart.scene?.elements.indices ?? 0..<0
        let lowest = elements.max { chart.point(of: $0).y < chart.point(of: $1).y }
        for _ in elements where chart.keyboardTarget != lowest {
            press(.right)
        }
        for _ in elements where chart.keyboardTarget != lowest {
            press(.left)
        }
        expect(chart.keyboardTarget == lowest, "the lowest element was not reached")
        expect(browser.chartTarget?.isOutOfSight == false, "the lowest element does not show")
        // Pencere en küçük boyunun altına inmez, grafik de oraya sığar; panelin kaydırma görünümü
        // doğrudan kısaltılır
        // The window goes no lower than its smallest size, where the chart still fits; the scroll
        // view of the panel is shortened itself
        let size = scroll.frame.size
        scroll.setFrameSize(NSSize(width: size.width, height: 150))
        expect(
            chart.keyboardTarget.map { chart.visibleRect.contains(chart.point(of: $0)) } == false,
            "the shorter panel does not hide the mark: \(chart.visibleRect)")
        expect(
            browser.chartTarget?.isOutOfSight == true,
            "a mark hidden by a shorter panel is not told")
        press(.enter)
        expect(
            chart.keyboardTarget.map { chart.visibleRect.contains(chart.point(of: $0)) } == true,
            "Return pressed an element out of sight")
        press(.escape)
        window.setContentSize(NSSize(width: 1100, height: 720))
        browser.select(selected)
        pass(0.4)
    }

    /// Halkada bir klasöre girince işaret seçilmemiş bir öğeye atlamaz; etiket komutun hedefini
    /// adlandırır
    /// Going into a folder in the ring, the mark does not jump to an item nobody chose; the tag
    /// names the target of the command
    private static func markStays() {
        guard let browser else {
            expect(false, "markStays has no chart to try")
            return
        }
        shortcut("View", "Ring")
        wait("the key did not switch to the ring") { chart?.scene?.kind == .ring }
        guard let chart else {
            expect(false, "there is no ring to try")
            return
        }
        let selected = browser.selection
        browser.select(.item(browser.tree.root))
        pass(0.4)
        window.makeFirstResponder(chart)
        press(.right)
        var tries = 0
        var found = false
        while tries < 12, !found {
            if case .item(let node) = browser.chartTarget?.content,
                browser.tree.children(of: node).isEmpty == false
            {
                found = true
            } else {
                press(.right)
                tries += 1
            }
        }
        expect(found, "no folder in the ring to try this with")
        // İmleç başka bir öğenin üzerindeyken de etiket hedefi adlandırır
        // With the pointer on another element the tag still names the target
        if let marked = chart.keyboardTarget,
            let other = chart.scene?.elements.indices.first(where: { $0 != marked })
        {
            let move = NSEvent.mouseEvent(
                with: .mouseMoved, location: chart.convert(chart.point(of: other), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0,
                pressure: 0)!
            chart.mouseMoved(with: move)
            expect(chart.hovered == other, "the pointer is not on another element")
            expect(chart.tagged == marked, "the tag names another element than the mark")
            expect(chart.dashed == marked, "the dashed frame is not on the mark")
        }
        press(.enter)
        pass(0.6)
        expect(
            chart.keyboardTarget == nil && browser.chartTarget == nil,
            "the mark jumped to \(String(describing: chart.keyboardTarget))")
        expect(chart.isUnplaced, "nothing shows that the keyboard is in the chart")
        press(.escape)
        expect(!chart.isUnplaced, "Escape leaves the frame round the chart")
        wait("Escape from the frame did not give the list the keyboard") { isListFocused }
        window.makeFirstResponder(chart)
        press(.right)
        expect(chart.keyboardTarget != nil && !chart.isUnplaced, "an arrow does not mark again")
        press(.escape)
        shortcut("View", "Nodes")
        browser.select(selected)
        pass(0.4)
    }

    private static func moving() {
        guard let browser else {
            return
        }
        let tree = browser.tree
        // Seçim taşınabilir bir klasörde; grafikte başka bir şey işaretli
        // The selection is on a folder that can move; something else is marked in the chart
        browser.select(browser.rows(of: tree.root)[0])
        pass()

        staysPut("the centre") { $0.role == .centre }

        // Sonraki adımlar `Projects` içindekileri arar; taşınan o olmamalı
        // Later steps look for what is inside `Projects`; it is not to be the one that moves
        let needed = RowID.item(Sample.tree.node("Film Archive", "Projects"))
        let selected = browser.selection
        guard
            let marked = focusInChart({ element in
                element.role != .centre && element.role != .group
                    && .item(element.nodeID) != selected && .item(element.nodeID) != needed
                    && element.level == 1
            })
        else {
            expect(false, "no second item in the chart to mark")
            return
        }
        expect(item("File", "Move to Trash…")?.isEnabled == true, "the move is off for an item")
        press(.delete, .command)
        wait("Command-Delete did not open the confirmation") { confirmation != nil }
        expect(
            confirmation?.movable.map(\.item.name) == [marked.name],
            "the confirmation is not about the marked item: \(marked.name)")
        expect(browser.selection == .item(marked.nodeID), "the marked item did not become selected")
        wait("no sheet") { window.attachedSheet != nil }
        audit("confirmation")
        expect(said.last?.hasPrefix("Move ") == true, "the question was not said")
        expect(
            said.last?.contains(marked.name) == true, "the spoken question does not name the item")

        // Ne Return, ne boşluk, ne ⌘⌫ taşımayı onaylar
        // Neither Return nor Space nor ⌘⌫ confirms a move
        pass(1.2)
        press(.delete, .command)
        press(.space)
        expect(!session.trash.isMoving && !isFinished, "a key confirmed the move")
        if isIdle {
            press(.delete, .command)
            wait("no confirmation again") { confirmation != nil }
            wait("no sheet again") { window.attachedSheet != nil }
        }
        press(.enter)
        wait("Return did not cancel the confirmation") { isIdle && window.attachedSheet == nil }
        wait("the list did not get the focus after the sheet") { isListFocused }

        press(.delete, .command)
        wait("Command-Delete on the list did not ask") { confirmation != nil }
        wait("no sheet for the list") { window.attachedSheet != nil }
        press(.escape)
        wait("Escape did not cancel the confirmation") { isIdle && window.attachedSheet == nil }

        press(.delete, .command)
        wait("no sheet to move from") { confirmation != nil && window.attachedSheet != nil }
        pass(1.3)
        // VoiceOver'ın bastığı yol / The way VoiceOver presses it
        expect(
            button("Move to Trash")?.accessibilityPerformPress?() == true,
            "VoiceOver cannot press the move button")
        wait("the move did not end") { isFinished }
        audit("result of a move")
        expect(said.last?.isEmpty == false, "the result was not said")
        press(.enter)
        wait("Return did not close the result") { isIdle && window.attachedSheet == nil }
        wait("the list lost the focus after a move") { isListFocused }
        expect(browser.movedCount == 1, "not one item moved")

        movingTheNamedElement()
    }

    /// Ortadaki düğümde ve grupta komut kapalı, ⌘⌫ hiçbir şey yapmaz. Öğe grafikte yoksa adım
    /// atlanmaz, başarısız sayılır.
    ///
    /// On the centre node and on a group the command is off and ⌘⌫ does nothing. A step whose
    /// element is not in the chart is not skipped: it fails.
    private static func staysPut(_ what: String, _ matches: (ChartElement) -> Bool) {
        guard focusInChart(matches) != nil else {
            expect(false, "the arrows did not reach \(what)")
            return
        }
        expect(item("File", "Move to Trash…")?.isEnabled == false, "a move is on for \(what)")
        expect(
            item("File", "Move to Trash…")?.subtitle?.isEmpty == false,
            "no reason in the File menu for \(what)")
        press(.delete, .command)
        expect(isIdle, "Command-Delete asked to move \(what) or the selection behind it")
        press(.escape)
    }

    /// Grup, altıdan çok öğesi olan bir klasörün grafiğinde vardır
    /// A group is in the chart of a folder with more than six items
    private static func groupStaysPut() {
        guard let browser else {
            expect(false, "there is no result to try a group in")
            return
        }
        let selected = browser.selection
        browser.select(.item(Sample.tree.node("Workshop")))
        pass()
        staysPut("a group") { $0.role == .group }
        browser.select(selected)
        pass()
    }

    /// Sağ tık menüsü ve VoiceOver eylemi, başka bir satır seçili ve başka bir düğüm odaktayken,
    /// yalnızca adı verilen öğeyi sorar
    ///
    /// The context menu and the VoiceOver action ask about the named item alone, while another
    /// row is selected and another node has the focus
    private static func movingTheNamedElement() {
        for way in ["the context menu", "VoiceOver"] {
            guard let browser, let chart else {
                return
            }
            browser.select(.item(browser.tree.root))
            pass()
            guard let scene = chart.scene else {
                return
            }
            let items = scene.elements.filter { $0.role != .centre && $0.role != .group }
            guard
                let focused = focusInChart({ $0.role != .centre && $0.role != .group }),
                let named = items.first(where: { $0.content != focused.content }),
                let element = chart.accessibilityChildren()?
                    .compactMap({ $0 as? ChartAccessibilityElement })
                    .first(where: { $0.content == named.content })
            else {
                let shape = scene.elements.map { "\($0.role) \($0.name)" }
                expect(false, "no two items in the chart for \(way): \(shape)")
                press(.escape)
                return
            }
            if way == "VoiceOver" {
                let action = element.accessibilityCustomActions()?
                    .first { $0.name == "Move to Trash…" }
                expect(action?.handler?() == true, "VoiceOver cannot move from the chart")
            } else {
                let frame = element.accessibilityFrame()
                let click = NSEvent.mouseEvent(
                    with: .rightMouseDown,
                    location: window.convertPoint(
                        fromScreen: NSPoint(x: frame.midX, y: frame.midY)),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: 1)!
                if let menu = chart.menu(for: click), let move = menu.items.last {
                    chart.menuDidClose(menu)
                    menu.performActionForItem(at: menu.index(of: move))
                }
            }
            wait("\(way) did not open the confirmation") { confirmation != nil }
            expect(
                confirmation?.movable.map(\.item.name) == [named.name],
                "\(way) asked about something else than \(named.name)")
            expect(
                browser.selectedRows == [.item(named.nodeID)],
                "\(way) left something else selected")
            wait("no sheet for \(way)") { window.attachedSheet != nil }
            press(.escape)
            wait("Escape did not cancel after \(way)") {
                isIdle && window.attachedSheet == nil
            }
            wait("no focus on the list after \(way)") { isListFocused }
        }
    }

    private static var isFinished: Bool {
        if case .finished = session.trash.phase { true } else { false }
    }

    private static func panels() {
        guard let browser else {
            return
        }
        shown = []
        shortcut("File", "Show in Finder")
        wait("Show in Finder did nothing") { shown.count == 1 }

        // Yok olmuş öğe bunu söyler / A gone item says so
        browser.reveal(Sample.tree.node("Film Archive", "Projects", "Harbour.mov"))
        pass()
        shortcut("File", "Show in Finder")
        wait("a gone item was not told") {
            said.last == "“Harbour.mov” is no longer there. Scan again to update the list."
        }

        let width = chart?.bounds.width ?? 0
        shortcut("View", "Wider Detail Panel")
        wait("the panel did not widen") { (chart?.bounds.width ?? 0) > width + 20 }
        shortcut("View", "Narrower Detail Panel")
        wait("the panel did not narrow") { abs((chart?.bounds.width ?? 0) - width) < 2 }
        shortcut("View", "Wider Detail Panel")
        shortcut("View", "Automatic Panel Width")
        wait("the width did not reset") { abs((chart?.bounds.width ?? 0) - width) < 2 }

        shortcut("View", "Show Unread Folders")
        wait("the unread list did not open") { browser.isUnreadListShown }
        pass(0.3)
        audit("unread list")
        press(.escape)
        wait("Escape did not close the unread list") { !browser.isUnreadListShown }
        wait("the list did not get the focus back") { isListFocused }

        refreshMenus()
        let help = NSApp.mainMenu?.items.last?.submenu
        if let help, let index = help.items.firstIndex(where: { $0.title.hasPrefix("How to") }) {
            help.performActionForItem(at: index)
            pass()
            wait("the guide did not open") { window.attachedSheet != nil }
            audit("guide")
            press(.escape)
            wait("Escape did not close the guide") {
                !session.isGuideShown && window.attachedSheet == nil
            }
        } else {
            expect(false, "there is no guide in the Help menu")
        }
    }

    /// Seçili satır listenin görünen kısmında, başlığın altında kalmadan
    /// The selected row is in the part of the list shown, not under the header
    private static var isSelectionInSight: Bool {
        guard let outline, outline.selectedRow >= 0,
            let clip = outline.enclosingScrollView?.contentView
        else {
            return false
        }
        var seen = outline.visibleRect
        let covered = max(0, clip.bounds.minY + clip.contentInsets.top - seen.minY)
        seen.origin.y += covered
        seen.size.height -= covered
        return seen.contains(outline.rect(ofRow: outline.selectedRow))
    }

    /// Uzun listede aşağıda kalan seçim sonuca dönünce görünür: ⌘⌫ ona uygulanır
    /// A selection far down a long list is in sight after returning to the result: ⌘⌫ acts on it
    private static func selectionStaysInSight() {
        guard let browser else {
            expect(false, "there is no result to return to")
            return
        }
        let selected = browser.selection
        let folder = Sample.tree.node("Workshop", "Build caches")
        browser.reveal(folder)
        browser.setExpanded(folder, true)
        for _ in 0..<3 {
            browser.showMore(in: folder)
        }
        pass()
        // Sondaki bir satır, liste sona dayandığı için kendiliğinden görünürdü
        // A row near the end would be in sight by the list stopping at its end
        let rows = browser.rows(of: folder)
        guard rows.count > 300 else {
            expect(false, "there is no long list: \(rows.count) rows")
            return
        }
        browser.select(rows[rows.count / 2])
        pass()
        expect(
            (outline?.selectedRow ?? 0) > 100 && isSelectionInSight,
            "the list does not show a selection far down")
        shortcut("File", "Back to Start")
        wait("no start screen to return from") { screenName == "start" }
        shortcut("File", "Back to Result")
        wait("the key did not return to the long list") { screenName == "browsing" }
        wait("the list did not get the focus back") { isListFocused }
        expect(isSelectionInSight, "the selection is out of sight after Back to Result")
        browser.setExpanded(folder, false)
        browser.select(selected)
        pass()
    }

    private static func leaving() {
        shortcut("File", "Scan Again")
        wait("Command-R did not rescan") { screenName == "scanning" }
        scans.finish()
        wait("the rescan did not end") { screenName == "browsing" }
        wait("the list lost the focus after a rescan") { isListFocused }

        shortcut("File", "Back to Start")
        wait("the key did not go back to the start") { screenName == "start" }
        // Sonuç saklanır: başlangıçtan ona dönülür / The result is kept: the start leads back
        wait("no way back to the result on the start screen") { button("Back to Result") != nil }
        audit("start, a result kept")
        shortcut("File", "Back to Result")
        wait("the key did not return to the result") { screenName == "browsing" }
        wait("the list did not get the focus back") { isListFocused }
        shortcut("File", "Back to Start")
        wait("the key did not go back to the start again") { screenName == "start" }
        shortcut("File", "Choose Folder…")
        wait("Command-O did not scan a folder") { screenName == "scanning" }
        press(.escape)
        wait("Escape did not cancel the folder scan") { screenName == "start" }
        expect(
            item("File", "Move to Trash…")?.isEnabled == false,
            "a move is on in the menu on the start screen")
    }
}

extension ChartElement {
    /// Denetimlerde öğenin düğümü / The node of an element, for the checks
    fileprivate var nodeID: NodeID {
        switch content {
        case .item(let node): node
        case .group(let folder, _): folder
        }
    }
}
