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

    private var pressed: Int?
    private var elements: [ChartAccessibilityElement]?

    var hovered: Int? { marks.hovered }
    var framed: Int? { marks.framed }
    var keyboardTarget: Int? { marks.cursor }
    /// Çizim yenilenecek mi; testler bunu sorar / Whether the drawing is due; the tests ask
    var isDrawingDue: Bool { drawing.needsDisplay }
    var drawCount: Int { drawing.drawCount }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(drawing)
        addSubview(marks)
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
            marks.hovered = nil
            marks.cursor = focused.map { next.index(of: $0) ?? framed ?? 0 }
                .flatMap { next.elements.indices.contains($0) ? $0 : nil }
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
    }

    /// Klasör değişince kısa bir geçiş; "Hareketi Azalt" açıksa yok
    /// A short transition on a change of folder; none with Reduce Motion
    private func animate() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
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

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        // İkinci tıklama, ilkinin yeni kurduğu grafikte başka bir şeye denk gelir
        // A second click would land on something else in the chart the first one brought up
        pressed = event.clickCount == 1 ? element(at: event) : nil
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
        } else if [.carriageReturn, .enter, .newline].contains(event.specialKey)
            || event.charactersIgnoringModifiers == " "
        {
            if let target = marks.cursor ?? marks.framed {
                onAct(target)
            }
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
        marks.cursor = next
        marks.needsDisplay = true
        if let element = accessibleElements().first(where: { $0.index == next }) {
            NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
        }
    }

    override func resignFirstResponder() -> Bool {
        marks.cursor = nil
        marks.needsDisplay = true
        return true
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
            element.index = index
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

    /// Öğenin ekrandaki dikdörtgeni / The rectangle of an element on screen
    fileprivate func screenFrame(of index: Int) -> NSRect {
        guard let scene, scene.elements.indices.contains(index), let window else {
            return .zero
        }
        let box = ChartRenderer.path(of: scene.elements[index], fan: scene.fan).boundingBox
        let rect = NSRect(
            x: box.minX * scale + ChartPanel.margin, y: box.minY * scale + ChartPanel.margin,
            width: box.width * scale, height: box.height * scale)
        return window.convertToScreen(convert(rect, to: nil))
    }

    fileprivate func isFramed(_ index: Int) -> Bool {
        marks.framed == index
    }
}

/// Bir düğümün ya da yayın erişilebilirlik öğesi. `AppKit` bunu ana iş parçacığında çağırır.
/// The accessibility element of a node or arc. `AppKit` calls it on the main thread.
final class ChartAccessibilityElement: NSAccessibilityElement {
    nonisolated(unsafe) var index = 0
    nonisolated(unsafe) weak var view: ChartView?

    override func accessibilityFrame() -> NSRect {
        let (view, index) = (view, index)
        return MainActor.assumeIsolated { view?.screenFrame(of: index) ?? .zero }
    }

    override func isAccessibilitySelected() -> Bool {
        let (view, index) = (view, index)
        return MainActor.assumeIsolated { view?.isFramed(index) ?? false }
    }

    override func accessibilityPerformPress() -> Bool {
        let (view, index) = (view, index)
        guard let view else {
            return false
        }
        MainActor.assumeIsolated { view.onAct(index) }
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let (view, index) = (view, index)
        return [
            NSAccessibilityCustomAction(name: String(localized: "Show in Finder")) {
                guard let view else {
                    return false
                }
                MainActor.assumeIsolated { view.onReveal(index) }
                return true
            }
        ]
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
        if let cursor {
            stroke(cursor, of: scene, width: 2, colour: .textColor, dash: [3, 3], context)
        }
        context.restoreGState()
        if let target = hovered ?? cursor, scene.elements.indices.contains(target) {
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
        let outset = scene.kind == .nodes ? 2.5 : 0
        context.addPath(
            ChartRenderer.path(of: scene.elements[index], fan: scene.fan, outset: outset))
        context.setStrokeColor(colour.cgColor)
        context.setLineWidth(width)
        context.setLineDash(phase: 0, lengths: dash)
        context.strokePath()
    }

    /// Tam ad ve boyut; öğenin üstünde, yer yoksa altında
    /// The full name and the size, above the element, or below it without room
    private func tag(_ element: ChartElement, of scene: ChartScene) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSMutableAttributedString(
            string: displayName(ChartStyle.name(of: element)) + "\n",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)])
        text.append(
            NSAttributedString(
                string: ChartStyle.size(element.size, element.mark),
                attributes: [.font: ChartStyle.labelFont]))
        text.addAttributes(
            [.foregroundColor: NSColor.textColor, .paragraphStyle: paragraph],
            range: NSRange(location: 0, length: text.length))
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let room = CGSize(width: max(bounds.width - 20, 40), height: bounds.height)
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
            guard let scene = view?.scene, browser.revision == scene.revision,
                scene.elements.indices.contains(index)
            else {
                return
            }
            switch scene.elements[index].content {
            case .item(let node): reveal(node)
            case .group(let folder, _): reveal(folder)
            }
        }
        view.show(scene, scale: scale, framed: framed)
    }
}
