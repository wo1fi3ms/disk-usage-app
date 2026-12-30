import AppKit
import BrowseCore
import ChartLayout
import ScanCore
import SwiftUI

/// Grafiğin görünümü: altta yalnızca klasör, boyut ya da görünüm değişince yenilenen çizim,
/// üstte üzerine gelme, klavye odağı ve seçim katmanı. Olayları ve erişilebilirliği bu taşır.
///
/// The view of a chart: below, a drawing redone only when the folder, size or view changes;
/// above it, the layer of hover, keyboard focus and selection. It takes the events and carries
/// accessibility.
final class ChartView: NSView {
    private let drawing = ChartDrawingView()
    private let marks = ChartMarksView()

    private(set) var scene: ChartScene?
    private var scale = 1.0
    /// Bir öğenin işi; sahne eskiyse hiçbir şey yapılmaz
    /// What an element does; nothing if the scene is out of date
    var onAct: (Int) -> Void = { _ in }
    var onReveal: (Int) -> Void = { _ in }
    /// Taşıma komutunun neyi göstereceği: klavye odağı varsa oradaki öğe
    /// What the move command is to point at: the item with the keyboard focus, if any
    var onAim: (ChartTarget?) -> Void = { _ in }
    /// Escape odağı listeye geri verir / Escape gives the focus back to the list
    var onLeave: () -> Void = {}
    var trash = TrashCommand()

    private var isFocused = false
    private var pressed: Int?
    private var elements: [ChartAccessibilityElement]?

    var hovered: Int? { marks.hovered }
    var framed: Int? { marks.framed }
    var keyboardTarget: Int? { marks.cursor }
    var tagged: Int? { marks.tagged }
    var dashed: Int? { marks.dashed }
    /// Klavye grafikte ama hiçbir öğe işaretli değil
    /// The keyboard is in the chart and no element is marked
    var isUnplaced: Bool { marks.isUnplaced }
    /// Çizim yenilenecek mi; testler bunu sorar / Whether the drawing is due; the tests ask
    var isDrawingDue: Bool { drawing.needsDisplay }
    var drawCount: Int { drawing.drawCount }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(drawing)
        addSubview(marks)
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(clipChanged), name: name, object: nil)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func layout() {
        super.layout()
        for view in [drawing, marks] as [NSView] where view.frame != bounds {
            view.frame = bounds
            view.needsDisplay = true
        }
        publishAim()
    }

    func show(_ next: ChartScene, scale: Double, framed: Int?) {
        let previous = scene
        let isSame = previous.map { $0.isSamePicture(as: next) } == true && scale == self.scale
        // Aynı resimde de en yeni sahne tutulur: tıklama ona göre yorumlanır
        // The newest scene is kept also for the same picture: clicks are read against it
        scene = next
        self.scale = scale
        drawing.scene = next
        drawing.scale = scale
        marks.scene = next
        marks.scale = scale
        if !isSame {
            let focused = marks.cursor.flatMap { previous?.elements[$0].content }
            let wasMarked = marks.cursor != nil || marks.isUnplaced
            let menued = marks.menuTarget.flatMap { previous?.elements[$0].content }
            marks.hovered = nil
            marks.menuTarget = menued.flatMap { next.index(of: $0) }
            // İşaretli öğe resimde yoksa işaret seçilmemiş bir öğeye atlamaz: seçili olana ya da
            // taşınamayan ortadaki düğüme gider, o da yoksa kalkar
            // When the marked item has left the picture, the mark does not jump to an item nobody
            // chose: it goes to the selected one or to the centre node, which cannot be moved, and
            // otherwise it is taken away
            marks.cursor = focused.flatMap {
                next.index(of: $0) ?? framed
                    ?? next.elements.firstIndex { $0.role == .centre }
            }
            .flatMap { next.elements.indices.contains($0) ? $0 : nil }
            marks.isUnplaced = isFocused && wasMarked && marks.cursor == nil
            pressed = nil
            elements = nil
            if let previous, previous.folder != next.folder {
                animate()
            }
            drawing.needsDisplay = true
            marks.needsDisplay = true
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
        if marks.framed != framed {
            marks.framed = framed
            marks.needsDisplay = true
        }
        publishAim()
    }

    private func setCursor(_ index: Int?) {
        if marks.cursor != index || marks.isUnplaced {
            marks.cursor = index
            marks.isUnplaced = false
            marks.needsDisplay = true
        }
        publishAim()
    }

    /// Komut yalnızca görünen bir odağın gösterdiğine uygulanır
    /// The command applies only to what a visible focus shows
    private func publishAim() {
        guard isFocused, window != nil, let index = marks.cursor,
            var target = scene?.target(of: index)
        else {
            onAim(nil)
            return
        }
        // Kaydırılıp görünmez olan işaret taşınamaz; komut seçime de geçmez
        // A mark scrolled out of sight cannot be moved, and the command does not turn to the
        // selection either
        target.isOutOfSight = !isInSight(index)
        onAim(target)
    }

    /// Panel kayınca ya da boyu değişince işaretin görünüp görünmediği yeniden bildirilir
    /// When the panel scrolls or changes size, whether the mark is in sight is told anew
    @objc private func clipChanged(_ notification: Notification) {
        if isFocused, notification.object as? NSClipView === enclosingScrollView?.contentView {
            publishAim()
        }
    }

    /// Öğenin ortası görünüyor mu / Whether the middle of the element shows
    private func isInSight(_ index: Int) -> Bool {
        let item = viewFrame(of: index)
        return visibleRect.contains(NSPoint(x: item.midX, y: item.midY))
    }

    /// Öğenin görünümün koordinatındaki dikdörtgeni
    /// The rectangle of an element in the view's coordinates
    private func viewFrame(of index: Int) -> NSRect {
        guard let scene, scene.elements.indices.contains(index) else {
            return .zero
        }
        let box = ChartRenderer.path(of: scene.elements[index], fan: scene.fan).boundingBox
        return NSRect(
            x: box.minX * scale + ChartPanel.margin, y: box.minY * scale + ChartPanel.margin,
            width: box.width * scale, height: box.height * scale)
    }

    /// Görünümden çıkan grafik hiçbir şeyi göstermez / A chart taken off screen points at nothing
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            isFocused = false
            setCursor(nil)
        }
    }

    /// Klasör değişince kısa bir geçiş; "Hareketi Azalt" açıksa yok
    /// A short transition on a change of folder; none with Reduce Motion
    private func animate() {
        guard !DisplayOptions.current.reduceMotion else {
            return
        }
        let transition = CATransition()
        transition.type = .fade
        transition.duration = 0.2
        layer?.add(transition, forKey: "folder")
    }

    // MARK: Fare / The mouse

    private func element(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return scene?.index(
            at: CGPoint(
                x: (point.x - ChartPanel.margin) / scale, y: (point.y - ChartPanel.margin) / scale))
    }

    private func hover(_ index: Int?) {
        guard marks.hovered != index else {
            return
        }
        marks.hovered = index
        marks.needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        hover(element(at: event))
    }

    override func mouseExited(with event: NSEvent) {
        hover(nil)
    }

    /// Kaydırınca imlecin altındaki değişir; eski çerçeve ve etiket kalmasın
    /// Scrolling changes what is under the pointer: no old frame and tag stay
    override func scrollWheel(with event: NSEvent) {
        hover(nil)
        super.scrollWheel(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // Fare klavye odağının yerini alır / The mouse takes over from the keyboard focus
        setCursor(nil)
        // Denetim tuşuyla tıklama sağ tıktır; öğeye basmaz
        // A click with Control is a right click; it does not press the element
        if event.modifierFlags.contains(.control) {
            pressed = nil
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        // İkinci tıklama, ilkinin yeni kurduğu grafikte başka bir şeye denk gelir; ortadaki düğüm
        // ise yerinde durur ve art arda tıklanınca yukarı çıkar
        // A second click would land on something else in the chart the first one brought up; the
        // centre node stays in place, and quick clicks on it climb
        let target = element(at: event)
        let isCentre = target.map { scene?.elements[$0].role == .centre } ?? false
        pressed = event.clickCount == 1 || isCentre ? target : nil
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let pressed, element(at: event) == pressed else {
            return
        }
        onAct(pressed)
    }

    // MARK: Klavye / The keyboard

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            return super.keyDown(with: event)
        }
        let move: ChartMove? =
            switch event.specialKey {
            case .leftArrow?: .left
            case .rightArrow?: .right
            case .upArrow?: .up
            case .downArrow?: .down
            default: nil
            }
        if let move {
            moveFocus(move)
        } else if event.specialKey == .tab, !event.modifierFlags.contains(.shift) {
            window?.selectNextKeyView(self)
        } else if event.specialKey == .tab || event.specialKey == .backTab {
            window?.selectPreviousKeyView(self)
        } else if [.carriageReturn, .enter, .newline].contains(event.specialKey)
            || event.charactersIgnoringModifiers == " "
        {
            // Yalnızca görünen odağa basılır; görünümden çıkmışsa önce geri getirilir
            // Only a focus that shows is pressed; one out of sight is first brought back
            if let target = marks.cursor {
                if isInSight(target) {
                    onAct(target)
                } else {
                    focus(target)
                }
            }
        } else if event.charactersIgnoringModifiers == "\u{1b}",
            marks.cursor != nil || marks.hovered != nil || marks.isUnplaced
        {
            // Bir Escape yalnızca bunu kapatır / One Escape closes this only
            hover(nil)
            setCursor(nil)
            onLeave()
        } else {
            super.keyDown(with: event)
        }
    }

    private func moveFocus(_ move: ChartMove) {
        guard let scene else {
            return
        }
        // İlk ok, seçili olandan başlar / The first arrow starts from what is selected
        let next =
            marks.cursor == nil
            ? marks.framed ?? scene.order.first : scene.neighbour(of: marks.cursor, move)
        guard let next else {
            return
        }
        focus(next)
    }

    private func focus(_ index: Int) {
        // Klavye imlecin üzerinde durduğunun yerini alır: tek ad etiketi kalır
        // The keyboard takes over from what the pointer rests on: one name tag stays
        hover(nil)
        setCursor(index)
        // Klavyenin işaretlediği görünür olmalı / What the keyboard marks has to be in sight
        scrollToVisible(viewFrame(of: index))
        publishAim()
        if let element = accessibleElement(at: index) {
            NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
        }
    }

    /// Klavyeyle gelindiyse odak hemen görünür / A focus that came by keyboard shows at once
    override func becomeFirstResponder() -> Bool {
        isFocused = true
        if NSApp.currentEvent?.type == .keyDown {
            if let index = marks.framed ?? scene?.order.first {
                focus(index)
            } else {
                marks.isUnplaced = true
                marks.needsDisplay = true
            }
        }
        return true
    }

    override func resignFirstResponder() -> Bool {
        isFocused = false
        setCursor(nil)
        return true
    }

    // MARK: Sağ tık menüsü / The context menu

    /// Sağ tık seçimi değiştirmez; öğe menü açıkken kesikli çerçeveyle işaretlenir ve komutlar
    /// yalnızca ona uygulanır
    ///
    /// A right click does not change the selection; the item is marked with a dashed frame while
    /// the menu is up, and the commands apply to it alone
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = element(at: event), let scene, let target = scene.target(of: index)
        else {
            return nil
        }
        hover(nil)
        marks.menuTarget = index
        marks.needsDisplay = true

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = MenuTarget(target: target, folder: scene.folder)
            menu.addItem(item)
            return item
        }
        let isUp = target.isCentre && scene.hasEnclosingFolder
        _ = item(
            isUp ? String(localized: "Select Enclosing Folder") : String(localized: "Select"),
            #selector(selectFromMenu))
        _ = item(String(localized: "Show in Finder"), #selector(showFromMenu))
        menu.addItem(.separator())
        let move = item(String(localized: "Move to Trash…"), #selector(moveFromMenu))
        move.keyEquivalent = "\u{8}"
        move.keyEquivalentModifierMask = .command
        let refusal = trash.targetRefusal(target)
        move.isEnabled = refusal == nil
        move.subtitle = refusal?.phrase.map(Texts.phrase)
        return menu
    }

    private func current(_ item: NSMenuItem) -> Int? {
        (item.representedObject as? MenuTarget).flatMap {
            index(of: $0.target.content, in: $0.folder)
        }
    }

    @objc private func selectFromMenu(_ item: NSMenuItem) {
        if let index = current(item) {
            onAct(index)
        }
    }

    @objc private func showFromMenu(_ item: NSMenuItem) {
        if let index = current(item) {
            onReveal(index)
        }
    }

    /// Menü kurulurken okunan hedef gider; eskimişse oturum reddeder
    /// The target read when the menu was built goes; the session refuses a stale one
    @objc private func moveFromMenu(_ item: NSMenuItem) {
        if let target = (item.representedObject as? MenuTarget)?.target {
            trash.askFor(target)
        }
    }

    // MARK: Erişilebilirlik / Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? {
        scene.map { String(localized: "Chart of \($0.folderName)") }
    }

    override func accessibilityChildren() -> [Any]? {
        accessibleElements()
    }

    override nonisolated var accessibilityFocusedUIElement: Any? {
        // `AppKit` bunu ana iş parçacığında sorar / `AppKit` asks it on the main thread
        nonisolated(unsafe) var focused: Any?
        MainActor.assumeIsolated {
            focused = keyboardTarget.flatMap { accessibleElement(at: $0) }
        }
        return focused ?? self
    }

    private func accessibleElement(at index: Int) -> ChartAccessibilityElement? {
        scene?.order.firstIndex(of: index).map { accessibleElements()[$0] }
    }

    /// Her görünen düğüm ya da yay, klavye sırasıyla / Every node or arc, in keyboard order
    func accessibleElements() -> [ChartAccessibilityElement] {
        if let elements {
            return elements
        }
        guard let scene else {
            return []
        }
        let result = scene.order.map { index in
            let element = ChartAccessibilityElement()
            element.content = scene.elements[index].content
            element.folder = scene.folder
            element.view = self
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(spoken(scene.elements[index], in: scene))
            return element
        }
        elements = result
        return result
    }

    private func spoken(_ element: ChartElement, in scene: ChartScene) -> String {
        var parts = [ChartStyle.name(of: element), ChartStyle.size(element.size, element.mark)]
        if let share = element.share, element.mark != .unknown {
            parts.append(String(localized: "\(Texts.percent(share)) of the parent folder"))
        }
        if scene.kind == .ring {
            parts.append(String(localized: "ring \(element.level)"))
        }
        if element.role == .largest {
            parts.append(String(localized: "largest"))
        }
        parts += element.states.filter { $0 != .otherSystemData }.map { Texts.keyed($0.shortKey) }
        return parts.joined(separator: ", ")
    }

    /// Bir erişilebilirlik öğesinin şimdiki yeri; grafik artık onu göstermiyorsa yoktur
    /// Where an accessibility element's item is now; nowhere if the chart no longer shows it
    fileprivate func index(of content: ChartContent, in folder: NodeID) -> Int? {
        guard let scene, scene.folder == folder else {
            return nil
        }
        return scene.index(of: content)
    }

    /// Öğenin ekrandaki dikdörtgeni / The rectangle of an element on screen
    fileprivate func screenFrame(of index: Int) -> NSRect {
        guard let scene, scene.elements.indices.contains(index), let window else {
            return .zero
        }
        return window.convertToScreen(convert(viewFrame(of: index), to: nil))
    }

    fileprivate func isFramed(_ index: Int) -> Bool {
        marks.framed == index
    }

    /// Taşınabilir bir öğenin VoiceOver eylemi; grup ve ortadaki düğümde yoktur
    /// The VoiceOver action of an item that can be moved; there is none for a group or the centre
    fileprivate func moveTarget(of index: Int) -> ChartTarget? {
        scene?.target(of: index).flatMap { trash.targetRefusal($0) == nil ? $0 : nil }
    }
}

extension ChartView: NSMenuDelegate {
    func menuDidClose(_ menu: NSMenu) {
        marks.menuTarget = nil
        marks.needsDisplay = true
    }
}

/// Menü satırının gösterdiği öğe / The item a line of the menu is about
private final class MenuTarget {
    let target: ChartTarget
    let folder: NodeID

    init(target: ChartTarget, folder: NodeID) {
        self.target = target
        self.folder = folder
    }
}

/// Bir düğümün ya da yayın erişilebilirlik öğesi. Sıra numarasını değil gösterdiği öğeyi tutar:
/// grafik değişince eski bir öğe başka bir şeye basamaz. `AppKit` bunu ana iş parçacığında çağırır.
///
/// The accessibility element of a node or arc. It holds what it shows, not a position: once the
/// chart changed, an old element cannot press something else. `AppKit` calls it on the main
/// thread.
final class ChartAccessibilityElement: NSAccessibilityElement {
    nonisolated(unsafe) var content: ChartContent?
    nonisolated(unsafe) var folder: NodeID?
    nonisolated(unsafe) weak var view: ChartView?

    /// Görünüm ve öğenin oradaki şimdiki yeri / The view and where the item is in it now
    private func current<Result: Sendable>(
        _ work: @MainActor (ChartView, Int) -> Result
    ) -> Result? {
        let (view, content, folder) = (view, content, folder)
        return MainActor.assumeIsolated {
            guard let view, let content, let folder,
                let index = view.index(of: content, in: folder)
            else {
                return nil
            }
            return work(view, index)
        }
    }

    override func accessibilityFrame() -> NSRect {
        current { $0.screenFrame(of: $1) } ?? .zero
    }

    override func isAccessibilitySelected() -> Bool {
        current { $0.isFramed($1) } ?? false
    }

    override func isAccessibilityFocused() -> Bool {
        current { $0.keyboardTarget == $1 } ?? false
    }

    override func accessibilityPerformPress() -> Bool {
        current { view, index in
            view.onAct(index)
            return true
        } ?? false
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions = [
            NSAccessibilityCustomAction(name: String(localized: "Show in Finder")) { [weak self] in
                self?.current { view, index in
                    view.onReveal(index)
                    return true
                } ?? false
            }
        ]
        if current({ $0.moveTarget(of: $1) != nil }) == true {
            actions.append(
                NSAccessibilityCustomAction(name: String(localized: "Move to Trash…")) {
                    [weak self] in
                    self?.current { view, index in
                        guard let target = view.moveTarget(of: index) else {
                            return false
                        }
                        view.trash.askFor(target)
                        return true
                    } ?? false
                })
        }
        return actions
    }
}

/// Grafiğin kendisi / The chart itself
private final class ChartDrawingView: NSView {
    var scene: ChartScene?
    var scale = 1.0
    private(set) var drawCount = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        DisplayOptions.observe(self, #selector(displayOptionsChanged))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
    }

    @objc func displayOptionsChanged() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let scene, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        drawCount += 1
        context.saveGState()
        context.translateBy(x: ChartPanel.margin, y: ChartPanel.margin)
        context.scaleBy(x: scale, y: scale)
        ChartRenderer.draw(scene, in: context)
        context.restoreGState()
    }
}

/// Seçim çerçevesi, üzerine gelme, klavye odağı ve ad etiketi
/// The selection frame, hover, keyboard focus and the name tag
private final class ChartMarksView: NSView {
    var scene: ChartScene?
    var scale = 1.0
    var framed: Int?
    var hovered: Int?
    var cursor: Int?
    /// Sağ tık menüsü açık olan / The one the context menu is up for
    var menuTarget: Int?
    var isUnplaced = false
    /// Kesikli çerçeveli tek öğe: komutların uygulanacağı
    /// The one element with the dashed frame: what the commands apply to
    var dashed: Int? { menuTarget ?? cursor }
    /// Etiketi yazılan: komutun hedefi, o yoksa imlecin üzerindeki
    /// The one that is named: the target of a command, or else what the pointer is on
    var tagged: Int? { dashed ?? hovered }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let scene, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        context.saveGState()
        context.translateBy(x: ChartPanel.margin, y: ChartPanel.margin)
        context.scaleBy(x: scale, y: scale)
        // Seçim renkle değil metin rengi çerçeveyle / Selection is a frame, not a colour
        if let framed {
            stroke(framed, of: scene, width: 2, colour: .textColor, context)
        }
        if let hovered, hovered != framed {
            stroke(
                hovered, of: scene, width: 1.5,
                colour: NSColor.textColor.withAlphaComponent(0.6), context)
        }
        // Kesikli çizgi düz çerçeveden kalındır: seçili öğede de görünür
        // The dashed line is thicker than the solid frame, so it shows on the selected item too
        if let dashed {
            stroke(dashed, of: scene, width: 3.5, colour: .textColor, dash: [4, 3], context)
        }
        context.restoreGState()
        // Öğe işaretli değilken klavyenin grafikte olduğu çerçeveyle gösterilir
        // With no element marked, a frame tells that the keyboard is in the chart
        if isUnplaced {
            context.saveGState()
            context.setStrokeColor(NSColor.textColor.cgColor)
            context.setLineWidth(2)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.stroke(bounds.insetBy(dx: 2, dy: 2))
            context.restoreGState()
        }
        if let target = tagged, scene.elements.indices.contains(target) {
            tag(scene.elements[target], of: scene)
        }
    }

    private func stroke(
        _ index: Int, of scene: ChartScene, width: Double, colour: NSColor, dash: [CGFloat] = [],
        _ context: CGContext
    ) {
        guard scene.elements.indices.contains(index) else {
            return
        }
        // Daire çerçevesi dairenin dışında, yay çerçevesi kenarında
        // Outside a circle, on the edge of an arc
        let outset = scene.kind == .nodes ? 1.5 : 0
        context.addPath(
            ChartRenderer.path(of: scene.elements[index], fan: scene.fan, outset: outset))
        context.setStrokeColor(colour.cgColor)
        context.setLineWidth(width)
        context.setLineDash(phase: 0, lengths: dash)
        context.strokePath()
    }

    /// Etiket grafiği örtmesin: dar kalır ve ad üç satırı geçerse ortasından kısalır. Tam ad
    /// panelde ve listede okunur.
    ///
    /// The tag is not to cover the chart: it stays narrow, and a name of more than three lines
    /// is cut in the middle. The panel and the list give the whole name.
    static let tagWidth: CGFloat = 280
    static let tagLines = 3

    static func shortened(_ name: String, font: NSFont, width: CGFloat) -> String {
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let limit = NSLayoutManager().defaultLineHeight(for: font) * CGFloat(tagLines) + 1
        func fits(_ text: String) -> Bool {
            (text as NSString).boundingRect(
                with: CGSize(width: width, height: 10_000),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes
            ).height <= limit
        }
        if fits(name) {
            return name
        }
        let characters = Array(name)
        func cut(_ kept: Int) -> String {
            String(characters.prefix((kept + 1) / 2)) + "…" + String(characters.suffix(kept / 2))
        }
        // Sığan en uzun hâl ikiye bölerek aranır / The longest that fits, found by halving
        var low = 2
        var high = characters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(cut(middle)) {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return cut(low)
    }

    /// Ad ve boyut; öğenin üstünde, yer yoksa altında
    /// The name and the size, above the element, or below it without room
    private func tag(_ element: ChartElement, of scene: ChartScene) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let width = min(max(bounds.width - 20, 40), Self.tagWidth)
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let name = Self.shortened(
            displayName(ChartStyle.name(of: element)), font: font, width: width)
        let text = NSMutableAttributedString(
            string: name + "\n", attributes: [.font: font])
        text.append(
            NSAttributedString(
                string: ChartStyle.size(element.size, element.mark),
                attributes: [.font: ChartStyle.labelFont]))
        text.addAttributes(
            [.foregroundColor: NSColor.textColor, .paragraphStyle: paragraph],
            range: NSRange(location: 0, length: text.length))
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let room = CGSize(width: width, height: bounds.height)
        let measured = text.boundingRect(with: room, options: options).size
        let size = CGSize(width: ceil(measured.width) + 12, height: ceil(measured.height) + 8)

        let target = ChartRenderer.path(of: element, fan: scene.fan).boundingBox
        let top = target.minY * scale + ChartPanel.margin
        let bottom = target.maxY * scale + ChartPanel.margin
        let middle = target.midX * scale + ChartPanel.margin
        var y = top - size.height - 4
        if y < 1 {
            y = min(bottom + 4, bounds.height - size.height - 1)
        }
        let x = min(max(middle - size.width / 2, 1), max(bounds.width - size.width - 1, 1))
        let box = NSRect(x: x, y: max(y, 1), width: size.width, height: size.height)

        let background = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        Palette.background.nsColor.setFill()
        background.fill()
        NSColor.textColor.withAlphaComponent(0.25).setStroke()
        background.lineWidth = 1
        background.stroke()
        text.draw(with: box.insetBy(dx: 6, dy: 4), options: options)
    }
}

/// `ChartView`'ün SwiftUI'deki yeri / Where `ChartView` sits in SwiftUI
struct ChartCanvas: NSViewRepresentable {
    @Environment(\.chartTrash) private var trash
    let browser: BrowserModel
    let scene: ChartScene
    let scale: Double
    let framed: Int?
    let reveal: @MainActor (NodeID) -> Void

    func makeNSView(context: Context) -> ChartView {
        ChartView(frame: .zero)
    }

    func updateNSView(_ view: ChartView, context: Context) {
        let (browser, reveal) = (browser, reveal)
        view.onAct = { [weak view] index in
            view?.scene?.action(for: index, in: browser)?.perform(on: browser)
        }
        view.onReveal = { [weak view] index in
            guard let scene = view?.scene, browser.treeRevision == scene.treeRevision,
                scene.elements.indices.contains(index)
            else {
                return
            }
            switch scene.elements[index].content {
            case .item(let node): reveal(node)
            case .group(let folder, _): reveal(folder)
            }
        }
        view.trash = trash
        view.onAim = { browser.aimChart($0) }
        view.onLeave = { browser.focusList() }
        view.show(scene, scale: scale, framed: framed)
    }

    static func dismantleNSView(_ view: ChartView, coordinator: ()) {
        view.onAim(nil)
    }
}
