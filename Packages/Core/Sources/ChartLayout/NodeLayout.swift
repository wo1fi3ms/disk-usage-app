import CoreGraphics
import Foundation
import ScanCore

/// Yerleşimin arayüz çatısı olmadan metin yazabilmesi için dışarıdan verilenler.
/// What the layout is given so that it can place text without a UI framework.
///
/// Bütün etiketler için tek ölçü kullanılır; satır yüksekliği "Ag" metninden alınır.
/// One measure serves every label; the line height is taken from "Ag".
public struct ChartText: Sendable {
    /// Tek satırın kapladığı alan / The area one line of text takes
    public var measure: @Sendable (String) -> CGSize
    /// "N küçük öğe daha" / "N smaller items"
    public var groupName: @Sendable (Int) -> String
    /// Uzunu sığmazsa kullanılır, örneğin "+N" / Used when the long one does not fit, e.g. "+N"
    public var shortGroupName: @Sendable (Int) -> String
    /// Boyutun yazılışları, uzundan kısaya; sığan ilki alınır. `SizeFormat` için
    /// `Int64(clamping:)` kullanın.
    /// The ways to write a size, longest first; the first that fits is taken. Use
    /// `Int64(clamping:)` for `SizeFormat`.
    public var size: @Sendable (UInt64, SizeMark) -> [String]

    public init(
        measure: @escaping @Sendable (String) -> CGSize,
        groupName: @escaping @Sendable (Int) -> String,
        shortGroupName: @escaping @Sendable (Int) -> String,
        size: @escaping @Sendable (UInt64, SizeMark) -> [String]
    ) {
        self.measure = measure
        self.groupName = groupName
        self.shortGroupName = shortGroupName
        self.size = size
    }
}

/// Yerleştirilmiş tek satır. Adlar kısaltılmış olabilir; sayı taşıyan bir metin asla kesilmez,
/// sığmazsa boş kalır.
/// One placed line of text. Names may be shortened; a text carrying a number is never cut and
/// stays empty when it does not fit.
public struct PlacedText: Hashable, Sendable {
    public let text: String
    public let frame: CGRect
}

public struct ChartNode: Hashable, Sendable {
    public let content: ChartContent
    public let role: ChartRole
    /// 0 ortadaki, 1 ve 2 çevresindekiler / 0 is the centre, 1 and 2 are around it
    public let depth: Int
    public let size: UInt64
    public let mark: SizeMark
    public let centre: CGPoint
    public let radius: Double
    public let name: PlacedText
    public let sizeText: PlacedText
    /// Boyut dairenin içinde yazılır; yalnızca büyük dairelerde
    /// The size is written inside the circle; on large circles only
    public let sizeIsInside: Bool
    /// `nodes` içindeki üst düğüm / The parent's position in `nodes`
    public let parent: Int?
    /// Üst düğüme bağlantının kalınlığı; ortadakinde 0
    /// Width of the link to the parent; 0 for the centre
    public let linkWidth: Double
}

/// Düğüm görünümü: ortada klasör, çevresinde en büyük 6 öğesi ve kalanlar için tek grup, o 6
/// öğenin her birinin çevresinde en büyük 2 öğesi. Koordinatlar sol üstten başlar, y aşağı artar.
///
/// Her düğümün, en küçük panelde birbiriyle kesişmeyen sabit bir yuvası vardır; daire ve etiket
/// yuvanın dışına çıkmaz. Büyük panelde yuvaların yeri ve boyu panelle birlikte büyür. Bu yüzden
/// çakışma hiçbir içerikte olmaz. Rastgelelik yoktur.
///
/// Daire alanları boyutla orantılıdır (en küçük yarıçapın altına inmez). Ortadaki dairenin
/// yarıçapı sabittir; en büyük öğe yuvasına sığmayacaksa yalnızca öğeler küçülür.
///
/// Bağlantılar etiketlerin üzerinden geçebilir: görünüm önce bağlantıları, sonra etiketleri
/// zemin halesiyle çizmelidir. Ortadaki daireye isabet `.item(folder)` verir; `role` ile ayırın.
/// Links may pass under labels: the view draws links first, then labels with a halo of the
/// background. A hit on the centre gives `.item(folder)`; tell it apart by its `role`.
///
/// The node view: the folder in the centre, its 6 largest items and one group for the rest
/// around it, and around each of those 6 its 2 largest items. Coordinates start at the top left
/// and y grows downwards.
///
/// Every node has a fixed slot, the slots do not intersect at the smallest panel size, and
/// circle and label stay inside their slot. On a larger panel slot positions and sizes grow with
/// the panel. So nothing overlaps for any content. There is no randomness.
///
/// Circle areas are proportional to size (never below the minimum radius). The centre circle has
/// a fixed radius; if the largest item would not fit its slot, only the items shrink.
public struct NodeLayout: Sendable {
    /// Çizimin en dar ayrıntı sütunu (380) eksi kenar boşlukları; yükseklik çizimin tuvali
    /// The drawing's narrowest detail column (380) less its padding; the drawing's canvas height
    public static let minimumSize = CGSize(width: 352, height: 390)
    public static let firstLevelLimit = 6
    public static let secondLevelLimit = 2

    static let centreRadius = 38.0
    static let itemRadius = 20.0
    static let minimumRadius = 5.0
    /// Boyutun içine yazılabildiği en küçük yarıçap / The least radius that can hold its size
    static let insideRadius = 20.0
    static let labelGap = 2.0

    public let folder: NodeID
    /// Yerleşimin yapıldığı boyut; en küçükten küçük olmaz
    /// The size laid out for; never below the minimum
    public let size: CGSize
    /// İlki her zaman ortadaki düğümdür / The first one is always the centre
    public let nodes: [ChartNode]

    /// Bir yuvanın en küçük paneldeki yeri / Where a slot is on the smallest panel
    private struct Slot {
        let x: Double
        let y: Double
        let width: Double
        static let height = 70.0
    }

    /// Saat yönünde: sol üst, sağ üst, sağ, sağ alt, sol alt, sol; sonuncusu grup
    /// Clockwise: top left, top right, right, bottom right, bottom left, left; then the group
    private static let firstSlots = [
        Slot(x: 90, y: 74, width: 80), Slot(x: 182, y: 74, width: 80),
        Slot(x: 218, y: 160, width: 74), Slot(x: 210, y: 240, width: 68),
        Slot(x: 74, y: 240, width: 68), Slot(x: 60, y: 160, width: 74),
        Slot(x: 144, y: 244, width: 64),
    ]

    /// Her birinci düzey yuvanın dışında kalan iki yuva / The two slots outside each first one
    private static let secondSlots = [
        [Slot(x: 0, y: 0, width: 82), Slot(x: 90, y: 0, width: 82)],
        [Slot(x: 180, y: 0, width: 82), Slot(x: 270, y: 0, width: 82)],
        [Slot(x: 280, y: 84, width: 72), Slot(x: 280, y: 236, width: 72)],
        [Slot(x: 270, y: 320, width: 82), Slot(x: 180, y: 320, width: 82)],
        [Slot(x: 90, y: 320, width: 82), Slot(x: 0, y: 320, width: 82)],
        [Slot(x: 0, y: 236, width: 72), Slot(x: 0, y: 84, width: 72)],
    ]

    private struct Pending {
        let content: ChartContent
        let role: ChartRole
        let depth: Int
        let size: UInt64
        let mark: SizeMark
        /// Grubunki yerleşimde metinden gelir / A group's comes from the text at placement
        let name: String
        let slot: Slot
        let parent: Int
    }

    /// Ağaçtan okunan, boyuta bağlı olmayan kısım
    /// What is read from the tree and does not depend on the panel size
    private struct Content: Sendable {
        let folder: NodeID
        let folderName: String
        let folderSize: UInt64
        let folderMark: SizeMark
        let total: UInt64
        let pending: [Pending]
    }

    private let content: Content

    /// `name` verilmezse ağaçtaki ad yazılır / Without `name` the name in the tree is written
    public init(
        of folder: NodeID, in tree: some TreeReading, size: CGSize, text: ChartText,
        name: ((NodeID) -> String)? = nil
    ) {
        self.init(
            Self.content(of: folder, in: tree, name: name ?? { tree.name(of: $0) }),
            size: size, text: text)
    }

    /// Aynı içerik yeni boyutta; ağaç yeniden okunmaz
    /// The same content at a new size, without reading the tree again
    public func resized(to size: CGSize, text: ChartText) -> NodeLayout {
        NodeLayout(content, size: size, text: text)
    }

    private init(_ content: Content, size: CGSize, text: ChartText) {
        self.content = content
        folder = content.folder
        let width = Self.atLeast(Self.minimumSize.width, size.width)
        let height = Self.atLeast(Self.minimumSize.height, size.height)
        self.size = CGSize(width: width, height: height)
        nodes = Self.place(content, width: width, height: height, text: text)
    }

    private static func content(
        of folder: NodeID, in tree: some TreeReading, name: (NodeID) -> String
    ) -> Content {
        let grouping = FolderGrouping(of: folder, in: tree)
        let childCount = grouping.items.count + (grouping.group?.count ?? 0)
        var shown = min(grouping.items.count, Self.firstLevelLimit)
        // Grup tek öğe tutmaz / A group never holds a single item
        if childCount - shown == 1 {
            shown += 1
        }

        var pending: [Pending] = []
        for (index, item) in grouping.items.prefix(shown).enumerated() {
            let position = pending.count + 1
            let isLargest = index == 0 && item.size > 0
            pending.append(
                Pending(
                    content: .item(item.node), role: isLargest ? .largest : .firstLevel,
                    depth: 1, size: item.size, mark: SizeMark(of: item.node, in: tree),
                    name: name(item.node),
                    slot: Self.firstSlots[index], parent: 0))
            guard index < Self.firstLevelLimit else {
                continue
            }
            let inner = Ranking(of: item.node, in: tree, count: Self.secondLevelLimit)
            for (innerIndex, child) in inner.items.enumerated() {
                let isMarked = isLargest && innerIndex == 0 && child.size > 0
                pending.append(
                    Pending(
                        content: .item(child.node), role: isMarked ? .largest : .deeperLevel,
                        depth: 2, size: child.size, mark: SizeMark(of: child.node, in: tree),
                        name: name(child.node),
                        slot: Self.secondSlots[index][innerIndex], parent: position))
            }
        }
        if childCount > shown,
            let head = grouping.items.dropFirst(shown).first ?? grouping.groupHead
        {
            let listed = grouping.items.prefix(shown).reduce(0) { saturatingSum($0, $1.size) }
            let mark = SizeMark(
                restOf: folder, drawn: Set(grouping.items.prefix(shown).map(\.node)),
                size: grouping.total - listed, in: tree)
            pending.append(
                Pending(
                    content: .group(
                        folder: folder,
                        ItemGroup(
                            count: childCount - shown, size: grouping.total - listed,
                            largest: head.node)),
                    role: .group, depth: 1, size: grouping.total - listed, mark: mark,
                    name: "",
                    slot: Self.firstSlots[Self.firstLevelLimit], parent: 0))
        }
        return Content(
            folder: folder, folderName: name(folder),
            folderSize: tree.sizes(of: folder).allocated,
            folderMark: SizeMark(of: folder, in: tree), total: grouping.total, pending: pending)
    }

    private static func place(
        _ content: Content, width: Double, height: Double, text: ChartText
    ) -> [ChartNode] {
        let scaleX = width / minimumSize.width
        let scaleY = height / minimumSize.height
        let scale = min(scaleX, scaleY)
        let pending = content.pending
        // Satır yüksekliği yazı tipinden gelir; daire kalan yere sığar
        // The line height comes from the font; the circle takes what is left of the slot
        let lineHeight = Double(text.measure("Ag").height)
        let maximumRadius =
            max(
                minimumRadius,
                min(itemRadius, (Slot.height - labelGap - 2 * lineHeight) / 2)) * scale
        let centreRadius = Self.centreRadius * scale
        // Yarıçap = çarpan x boyutun karekökü / Radius = factor x square root of the size
        let largest = pending.map(\.size).max() ?? 0
        var factor = 0.0
        if largest > 0 {
            factor = min(
                maximumRadius / Double(largest).squareRoot(),
                centreRadius / Double(max(content.total, largest)).squareRoot())
        }

        func placed(_ string: String, midX: Double, top: Double) -> PlacedText {
            let lineWidth = string.isEmpty ? 0 : Double(text.measure(string).width)
            return PlacedText(
                text: string,
                frame: CGRect(
                    x: midX - lineWidth / 2, y: top, width: lineWidth, height: lineHeight))
        }
        // Sayı taşıyan metin kesilmez: ilk sığan seçilir
        // A text with a number is never cut: the first one that fits is taken
        func whole(_ options: [String], width: Double) -> String {
            options.first { Double(text.measure($0).width) <= width } ?? ""
        }

        let centre = CGPoint(x: width / 2, y: height / 2)
        // Merkezdeki iki satır dairenin içine sığacak genişlikte
        // Two lines at the centre, as wide as the circle allows
        let chord = 2 * max(0, centreRadius * centreRadius - lineHeight * lineHeight).squareRoot()
        var nodes = [
            ChartNode(
                content: .item(content.folder), role: .centre, depth: 0, size: content.folderSize,
                mark: content.folderMark, centre: centre, radius: centreRadius,
                name: placed(
                    LabelFitting.fit(content.folderName, width: chord, measure: text.measure),
                    midX: centre.x, top: centre.y - lineHeight),
                sizeText: placed(
                    whole(text.size(content.folderSize, content.folderMark), width: chord),
                    midX: centre.x, top: centre.y),
                sizeIsInside: true, parent: nil, linkWidth: 0)
        ]
        for node in pending {
            let slot = node.slot
            let slotWidth = slot.width * scaleX
            let midX = (slot.x + slot.width / 2) * scaleX
            let slotTop = (slot.y + Slot.height / 2) * scaleY - Slot.height / 2 * scale
            let circle = CGPoint(x: midX, y: slotTop + maximumRadius)
            let radius = min(
                maximumRadius,
                max(minimumRadius * scale, factor * Double(node.size).squareRoot()))
            let top = circle.y + radius + labelGap
            let share = content.total > 0 ? Double(node.size) / Double(content.total) : 0
            let name: String
            if case .group(_, let rest) = node.content {
                name = whole(
                    [text.groupName(rest.count), text.shortGroupName(rest.count)], width: slotWidth)
            } else {
                name = LabelFitting.fit(node.name, width: slotWidth, measure: text.measure)
            }
            // Büyük dairede boyut içeri yazılır, sığmazsa adın altına
            // On a large circle the size goes inside, else below the name
            let forms = text.size(node.size, node.mark)
            var inside = ""
            if radius >= insideRadius {
                let half = lineHeight / 2
                let width = 2 * max(0, radius * radius - half * half).squareRoot() - 4
                inside = whole(forms, width: width)
            }
            let sizeText =
                inside.isEmpty
                ? placed(whole(forms, width: slotWidth), midX: midX, top: top + lineHeight)
                : placed(inside, midX: midX, top: circle.y - lineHeight / 2)
            nodes.append(
                ChartNode(
                    content: node.content, role: node.role, depth: node.depth, size: node.size,
                    mark: node.mark, centre: circle, radius: radius,
                    name: placed(name, midX: midX, top: top), sizeText: sizeText,
                    sizeIsInside: !inside.isEmpty,
                    parent: node.parent, linkWidth: 1.5 + 9 * min(1, share)))
        }
        return nodes
    }

    private static func atLeast(_ minimum: CGFloat, _ value: CGFloat) -> Double {
        value.isFinite ? Double(max(minimum, value)) : Double(minimum)
    }

    /// Noktayı içeren dairenin `nodes` içindeki yeri. `slop` küçük daireler için pay bırakır.
    /// The position in `nodes` of the circle holding the point. `slop` widens small targets.
    public func index(at point: CGPoint, slop: Double = 0) -> Int? {
        var best: (index: Int, distance: Double)?
        for (index, node) in nodes.enumerated() {
            let distance =
                Double(hypot(point.x - node.centre.x, point.y - node.centre.y)) - node.radius
            if distance <= slop, best.map({ distance < $0.distance }) ?? true {
                best = (index, distance)
            }
        }
        return best?.index
    }

    public func hit(at point: CGPoint, slop: Double = 0) -> ChartContent? {
        index(at: point, slop: slop).map { nodes[$0].content }
    }
}
