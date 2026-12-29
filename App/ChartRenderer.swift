import AppKit
import BrowseCore
import ChartLayout

/// Bir `ChartScene`'i çizer. Koordinatlar yerleşiminkidir: sol üstten, y aşağı. Renkler o anki
/// çizim görünümüne göre çözülür. Yaylar renk başına tek yolda boyanır, böylece 1.499 yay da
/// bir kare süresinde çizilir.
///
/// Draws a `ChartScene` in the coordinates of its layout: from the top left, y down. Colours
/// resolve against the current drawing appearance. Arcs are filled in one path per tone, so that
/// 1,499 of them are drawn within a frame.
@MainActor
enum ChartRenderer {
    static func draw(_ scene: ChartScene, in context: CGContext) {
        switch scene.kind {
        case .nodes: drawNodes(scene, context)
        case .ring: drawRing(scene, context)
        }
    }

    // MARK: Biçimler / Shapes

    /// Bir öğenin dış hattı; `outset` kadar dışarıdan, seçim ve üzerine gelme için
    /// The outline of an element, `outset` points outside it, for the frames
    static func path(of element: ChartElement, fan: ChartScene.Fan?, outset: Double = 0) -> CGPath {
        switch element.shape {
        case .circle(let centre, let radius):
            let radius = radius + outset
            return CGPath(
                ellipseIn: CGRect(
                    x: centre.x - radius, y: centre.y - radius, width: 2 * radius,
                    height: 2 * radius),
                transform: nil)
        case .arc(let start, let end, let inner, let outer):
            return sector(fan?.centre ?? .zero, start, end, inner, outer, gap: 0)
        }
    }

    /// Yarım halkanın bir dilimi; `gap` her kenardan boş bırakılan puandır
    /// A sector of the half ring; `gap` is the room in points left free along each edge
    private static func sector(
        _ centre: CGPoint, _ start: Double, _ end: Double, _ inner: Double, _ outer: Double,
        gap: Double
    ) -> CGPath {
        let inner = inner + gap
        let outer = max(outer - gap, inner)
        // Kenar boyunca eşit boşluk, yarıçapa göre farklı açıdır
        // An even gap along an edge is a different angle at each radius
        let half = (end - start) / 2
        let atOuter = gap == 0 ? 0 : min(gap / outer, half)
        let atInner = gap == 0 ? 0 : min(gap / inner, half)
        let path = CGMutablePath()
        // 0 sol uç, π sağ uç: ekran açısı π fazlasıdır
        // 0 is the left end and π the right: the angle on screen is π more
        path.addArc(
            center: centre, radius: outer, startAngle: start + atOuter + .pi,
            endAngle: end - atOuter + .pi, clockwise: false)
        path.addArc(
            center: centre, radius: inner, startAngle: end - atInner + .pi,
            endAngle: start + atInner + .pi, clockwise: true)
        path.closeSubpath()
        return path
    }

    /// Dolgunun hattı. Yaylar arasında 1 puanlık zemin görünür; ayrıca çizgi çizilmez, çünkü
    /// yüzlerce yayın hattını çizmek dolgudan çok daha uzun sürer.
    ///
    /// The outline that is filled. A point of the background shows between arcs; no line is
    /// stroked, as stroking hundreds of outlines takes far longer than filling.
    private static func body(of element: ChartElement, fan: ChartScene.Fan?) -> CGPath {
        if case .arc(let start, let end, let inner, let outer) = element.shape {
            return sector(fan?.centre ?? .zero, start, end, inner, outer, gap: 0.5)
        }
        return path(of: element, fan: fan)
    }

    /// Dolgunun tonu. Okunamayan, onaylanan çizimdeki gibi açık zeminde taralıdır; en büyük mavi
    /// kalır. Ortadaki taranmaz: içindeki yazı okunmalıdır.
    ///
    /// The tone of the fill. What could not be read is hatched on the light ground, as in the
    /// approved drawing; the largest stays blue. The centre is never hatched: its text must read.
    static func tone(of element: ChartElement) -> Tone {
        if element.role == .largest {
            return Palette.largest
        }
        if element.isHatched, element.role != .centre {
            return Palette.chartRest
        }
        return switch element.role {
        case .centre: Palette.chartCentre
        case .firstLevel: Palette.item
        case .deeperLevel: Palette.chartDeeper
        case .group, .largest: Palette.chartRest
        }
    }

    private static let largestLines = CGColor(
        srgbRed: 0.369, green: 0.369, blue: 0.369, alpha: 1)

    /// Dolgunun üstünde okunan renk / The colour that reads on a fill
    private static func textColour(on tone: Tone) -> NSColor {
        guard let colour = tone.nsColor.usingColorSpace(.sRGB) else {
            return .textColor
        }
        let value =
            UInt32((colour.redComponent * 255).rounded()) << 16
            | UInt32((colour.greenComponent * 255).rounded()) << 8
            | UInt32((colour.blueComponent * 255).rounded())
        return Palette.text(on: value) == 0xFFFFFF
            ? .white : NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1)
    }

    // MARK: Desenler / Patterns

    private static func hatch(_ paths: CGPath, _ colour: CGColor, _ context: CGContext) {
        guard !paths.isEmpty else {
            return
        }
        context.saveGState()
        context.addPath(paths)
        context.clip()
        let box = paths.boundingBox
        var lines: [CGPoint] = []
        // 45 derece, 6 puanda bir / 45 degrees, one in 6 points
        for x in stride(from: box.minX - box.height, through: box.maxX, by: 8.5) {
            lines.append(CGPoint(x: x, y: box.maxY))
            lines.append(CGPoint(x: x + box.height, y: box.minY))
        }
        context.setStrokeColor(colour)
        context.setLineWidth(2.5)
        context.strokeLineSegments(between: lines)
        context.restoreGState()
    }

    private static func dot(_ paths: CGPath, _ context: CGContext) {
        guard !paths.isEmpty else {
            return
        }
        context.saveGState()
        context.addPath(paths)
        context.clip()
        let box = paths.boundingBox
        var dots: [CGRect] = []
        for (row, y) in stride(from: box.minY + 2, through: box.maxY, by: 5).enumerated() {
            let shift = row % 2 == 0 ? 0 : 2.5
            for x in stride(from: box.minX + shift, through: box.maxX, by: 5) {
                dots.append(CGRect(x: x, y: y, width: 1.6, height: 1.6))
            }
        }
        context.setFillColor(Palette.chartPattern.nsColor.cgColor)
        context.fill(dots)
        context.restoreGState()
    }

    /// Dolgular ton başına, desenler tek seferde / Fills by tone, each pattern in one go
    private static func fill(_ scene: ChartScene, _ context: CGContext) {
        var tones: [Tone: CGMutablePath] = [:]
        let hatched = CGMutablePath()
        let hatchedLargest = CGMutablePath()
        let dotted = CGMutablePath()
        for element in scene.elements {
            let path = body(of: element, fan: scene.fan)
            let tone = tone(of: element)
            if let paths = tones[tone] {
                paths.addPath(path)
            } else {
                let paths = CGMutablePath()
                paths.addPath(path)
                tones[tone] = paths
            }
            if element.isHatched, element.role != .centre {
                (element.role == .largest ? hatchedLargest : hatched).addPath(path)
            }
            if element.isDotted, element.role != .centre {
                dotted.addPath(path)
            }
        }
        for (tone, paths) in tones {
            context.addPath(paths)
            context.setFillColor(tone.nsColor.cgColor)
            context.fillPath()
        }
        hatch(hatched, Palette.chartPattern.nsColor.cgColor, context)
        // Mavi her görünümde aynıdır, üstündeki çizgiler de koyu kalır
        // The blue is the same in every appearance, so its lines stay dark
        hatch(hatchedLargest, largestLines, context)
        dot(dotted, context)
    }

    // MARK: Düğüm görünümü / The node view

    private static func drawNodes(_ scene: ChartScene, _ context: CGContext) {
        // Önce bağlantılar; etiketler zemin halesiyle üstlerinden geçer
        // Links first; labels pass over them with a halo of the background
        context.saveGState()
        context.setLineCap(.round)
        for element in scene.elements {
            guard let parent = element.parent,
                case .circle(let end, _) = element.shape,
                case .circle(let start, _) = scene.elements[parent].shape
            else {
                continue
            }
            let control = CGPoint(
                x: (start.x + end.x) / 2 + (end.y - start.y) * 0.1,
                y: (start.y + end.y) / 2 - (end.x - start.x) * 0.1)
            context.move(to: start)
            context.addQuadCurve(to: end, control: control)
            let tone = element.role == .largest ? Palette.largest : Palette.item
            context.setStrokeColor(tone.nsColor.withAlphaComponent(0.5).cgColor)
            context.setLineWidth(element.linkWidth)
            context.strokePath()
        }
        context.restoreGState()

        fill(scene, context)

        let background = Palette.background.nsColor
        for element in scene.elements {
            let tone = tone(of: element)
            let isCentre = element.role == .centre
            if let name = element.nameText {
                if isCentre {
                    write(name, colour: textColour(on: tone), context)
                } else {
                    write(name, colour: .textColor, halo: background, context)
                }
            }
            if let size = element.sizeText {
                if element.sizeIsInside {
                    write(
                        size, colour: textColour(on: tone),
                        halo: (element.isHatched || element.isDotted) && !isCentre
                            ? tone.nsColor : nil, context)
                } else {
                    write(size, colour: .textColor, halo: background, context)
                }
            }
        }
    }

    private static func write(
        _ text: PlacedText, colour: NSColor, halo: NSColor? = nil, _ context: CGContext
    ) {
        guard !text.text.isEmpty else {
            return
        }
        let font = ChartStyle.labelFont
        if let halo {
            context.saveGState()
            context.setLineJoin(.round)
            // Artı değer yalnızca çizgiyi çizer; yazı tipi boyunun yüzdesidir
            // A positive value strokes only; it is a percentage of the font size
            (text.text as NSString).draw(
                at: text.frame.origin,
                withAttributes: [
                    .font: font, .strokeColor: halo, .strokeWidth: 4 / font.pointSize * 100,
                ])
            context.restoreGState()
        }
        (text.text as NSString).draw(
            at: text.frame.origin, withAttributes: [.font: font, .foregroundColor: colour])
    }

    // MARK: Yarım halka / The half ring

    private static func drawRing(_ scene: ChartScene, _ context: CGContext) {
        guard let fan = scene.fan else {
            return
        }
        fill(scene, context)

        // Ortadaki boşlukta klasörün toplamı / The folder's total in the hole
        let font = ChartStyle.totalFont
        let forms = ChartStyle.sizes(scene.folderSize, scene.folderMark)
        let room = 2 * fan.innerRadius - 8
        let total =
            forms.first { ChartStyle.measure($0, font).width <= room } ?? forms[forms.count - 1]
        let size = ChartStyle.measure(total, font)
        (total as NSString).draw(
            at: CGPoint(x: fan.centre.x - size.width / 2, y: fan.centre.y - size.height - 2),
            withAttributes: [.font: font, .foregroundColor: NSColor.textColor])
    }
}
