import AppKit
import BrowseCore

/// Seçimi renkle değil gri satır ve 3 puanlık kenarla gösteren satır
/// A row that shows selection as a grey row with a 3 point edge, not a colour
final class ListRowView: NSTableRowView {
    static let edgeWidth: CGFloat = 3

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        Palette.selection.nsColor.setFill()
        bounds.fill(using: .sourceOver)
        NSColor.labelColor.setFill()
        NSRect(x: 0, y: 0, width: Self.edgeWidth, height: bounds.height).fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.height - 0.5 : 0, width: bounds.width, height: 0.5)
            .fill(using: .sourceOver)
    }
}

@MainActor
private func label(secondary: Bool = false) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = .systemFont(ofSize: NSFont.systemFontSize)
    field.textColor = secondary ? .secondaryLabelColor : .labelColor
    field.lineBreakMode = .byTruncatingMiddle
    field.cell?.truncatesLastVisibleLine = true
    return field
}

/// Ad, durum yazısı ve sınırdaki grup satırında "Finder'da Göster". Hücreler kendi yerleşimini
/// hesaplar: Auto Layout her satırda kaydırmayı belirgin biçimde yavaşlatır.
///
/// The name, the state in words and, on a group row at the limit, "Show in Finder". The cells
/// place their own views: Auto Layout in every row slows scrolling noticeably.
final class NameCellView: NSTableCellView {
    private static let spacing: CGFloat = 8

    private let name = label()
    private let state = label(secondary: true)
    /// Yalnızca gereken satırda kurulur / Built only for a row that needs it
    private var finder: NSButton?
    private var reveal: () -> Void = {}

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        textField = name
        state.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        state.lineBreakMode = .byTruncatingTail
        addSubview(name)
        addSubview(state)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func show(
        _ row: ListRow, isRoot: Bool, spoken: String, reveal: @escaping () -> Void
    ) {
        self.reveal = reveal
        let isGroup = row.groupCount > 0
        let title: String
        if isGroup {
            title = Texts.smallerItems(row.groupCount)
        } else if row.states.contains(.otherSystemData) {
            title = Texts.keyed(ItemState.otherSystemData.shortKey)
        } else {
            title = row.name
        }
        name.stringValue = title
        name.textColor = isGroup ? .secondaryLabelColor : .labelColor
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: isRoot ? .medium : .regular)
        toolTip = title

        let states = row.states.filter { $0 != .otherSystemData }.map {
            Texts.keyed($0.shortKey)
        }
        state.stringValue = states.joined(separator: " · ")
        state.isHidden = states.isEmpty
        showButton(isGroup && !row.canShowMore)
        name.setAccessibilityLabel(spoken)
        state.setAccessibilityElement(false)
        needsLayout = true
    }

    private func showButton(_ isShown: Bool) {
        guard isShown else {
            finder?.removeFromSuperview()
            finder = nil
            return
        }
        guard finder == nil else {
            return
        }
        let button = NSButton(
            title: String(localized: "Show in Finder"), target: self,
            action: #selector(showInFinder))
        button.controlSize = .small
        button.bezelStyle = .accessoryBarAction
        addSubview(button)
        finder = button
    }

    /// Dar yerde ad ortadan kısalır; durum yazısı satırın yarısına dek tam kalır
    /// In a narrow row the name shortens in the middle; the state stays whole up to half of it
    override func layout() {
        super.layout()
        let buttonSize = finder?.fittingSize ?? .zero
        let buttonWidth = finder == nil ? 0 : buttonSize.width + Self.spacing
        let available = max(bounds.width - 6 - buttonWidth, 0)
        // Genişlik hücreden alınır: `intrinsicContentSize` hücrenin iç boşluğunu saymaz ve her adı
        // kısalttırır
        // The width comes from the cell: `intrinsicContentSize` leaves out the cell's padding,
        // which shortens every name
        func fullWidth(_ field: NSTextField) -> CGFloat {
            (field.cell?.cellSize.width ?? 0).rounded(.up)
        }
        let stateWidth = state.isHidden ? 0 : min(fullWidth(state), available / 2)
        let stateSpace = state.isHidden ? 0 : stateWidth + Self.spacing
        let nameSize = name.intrinsicContentSize
        let nameWidth = min(fullWidth(name), max(available - stateSpace, 0))
        let y = ((bounds.height - nameSize.height) / 2).rounded()
        name.frame = NSRect(x: 2, y: y, width: nameWidth, height: nameSize.height)

        var x = name.frame.maxX + Self.spacing
        if !state.isHidden {
            let baseline = y + name.lastBaselineOffsetFromBottom
            state.frame = NSRect(
                x: x, y: baseline - state.lastBaselineOffsetFromBottom, width: stateWidth,
                height: state.intrinsicContentSize.height)
            x = state.frame.maxX + Self.spacing
        }
        finder?.frame = NSRect(
            x: x, y: ((bounds.height - buttonSize.height) / 2).rounded(), width: buttonSize.width,
            height: buttonSize.height)
    }

    @objc private func showInFinder() {
        reveal()
    }
}

/// Üst klasördeki pay. Okunamayan taralı, blok paylaşabilen noktalı çizilir.
/// The share of the parent. Unreadable is hatched, may share blocks is dotted.
final class ShareBarView: NSView {
    var share = 0.0
    var tone = Palette.item
    var isHatched = false
    var isDotted = false
    /// Boyutu bilinmeyen okunamayan öğe: desen bütün yolu kaplar
    /// An unreadable item of unknown size: the pattern covers the whole track
    var fillsTrack = false

    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: 0, y: (bounds.height - 8) / 2, width: bounds.width, height: 8)
        let shape = NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3)
        Palette.track.nsColor.setFill()
        shape.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            NSColor.secondaryLabelColor.setStroke()
            shape.stroke()
        }

        var filled = track
        // Sıfır olmayan pay en az iki puan görünür / A share above zero shows at least two points
        filled.size.width =
            fillsTrack ? track.width : share > 0 ? max(track.width * share, 2) : 0
        guard filled.width > 0 else {
            return
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        shape.addClip()
        NSBezierPath(rect: filled).addClip()
        if !fillsTrack {
            tone.nsColor.setFill()
            filled.fill()
        }
        if isHatched {
            hatch(filled, color: fillsTrack ? tone.nsColor : Palette.background.nsColor)
        } else if isDotted {
            dot(filled)
        }
    }

    private func hatch(_ rect: NSRect, color: NSColor) {
        let lines = NSBezierPath()
        lines.lineWidth = 1.5
        var x = rect.minX - rect.height
        while x < rect.maxX {
            lines.move(to: NSPoint(x: x, y: rect.minY))
            lines.line(to: NSPoint(x: x + rect.height, y: rect.maxY))
            x += 4
        }
        color.setStroke()
        lines.stroke()
    }

    private func dot(_ rect: NSRect) {
        Palette.background.nsColor.setFill()
        var x = rect.minX + 1.5
        while x < rect.maxX {
            NSBezierPath(ovalIn: NSRect(x: x, y: rect.midY - 1, width: 2, height: 2)).fill()
            x += 4
        }
    }
}

final class BarCellView: NSTableCellView {
    let bar = ShareBarView()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        addSubview(bar)
        // Pay adın etiketinde okunur / The share is read with the name
        setAccessibilityElement(false)
        bar.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func layout() {
        super.layout()
        bar.frame = NSRect(x: 2, y: 0, width: max(bounds.width - 8, 0), height: bounds.height)
    }
}

final class SizeCellView: NSTableCellView {
    private let size = label(secondary: true)

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        textField = size
        size.alignment = .right
        size.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        size.lineBreakMode = .byTruncatingHead
        addSubview(size)
        size.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func show(_ text: String) {
        size.stringValue = text
    }

    override func layout() {
        super.layout()
        let height = size.intrinsicContentSize.height
        size.frame = NSRect(
            x: 0, y: ((bounds.height - height) / 2).rounded(), width: max(bounds.width - 8, 0),
            height: height)
    }
}
