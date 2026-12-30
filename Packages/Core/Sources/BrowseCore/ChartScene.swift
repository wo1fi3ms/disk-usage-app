import ChartLayout
import Foundation
import ScanCore

/// Çizilen tek bir düğüm ya da yay / One node or arc as drawn
public struct ChartElement: Hashable, Sendable {
    /// Açılar `ChartArc`'taki gibidir / Angles as in `ChartArc`
    public enum Shape: Hashable, Sendable {
        case circle(centre: CGPoint, radius: Double)
        case arc(start: Double, end: Double, inner: Double, outer: Double)
    }

    public let content: ChartContent
    public let role: ChartRole
    /// Düğümde derinlik (ortadaki 0), halkada halka numarası (1'den)
    /// The depth of a node (0 is the centre), or the number of the ring (from 1)
    public let level: Int
    public let shape: Shape
    /// `elements` içindeki üst öğe / The parent's position in `elements`
    public let parent: Int?
    /// Tam ad, listedeki gibi; grupta boş, adını arayüz sayıdan kurar
    /// The full name as in the list; empty for a group, which the interface words from the count
    public let name: String
    public let size: UInt64
    public let mark: SizeMark
    /// Üst klasördeki pay; ortadaki düğümde yok / Share of the parent folder; none for the centre
    public let share: Double?
    public let states: [ItemState]
    /// Yalnızca düğümde: yerleşmiş ad ve boyut / Nodes only: the placed name and size
    public let nameText: PlacedText?
    public let sizeText: PlacedText?
    public let sizeIsInside: Bool
    public let linkWidth: Double

    /// Listenin çubuğuyla aynı tarama / The same hatching the list gives a bar
    public var pattern: UnreadPattern? {
        UnreadPattern(states)
    }

    public var isDotted: Bool {
        states.contains(.mayShareBlocks)
    }

    /// Aynı öğe başka bir boyutta / The same element at another size
    fileprivate func placed(
        _ shape: Shape, nameText: PlacedText?, sizeText: PlacedText?, sizeIsInside: Bool
    ) -> ChartElement {
        ChartElement(
            content: content, role: role, level: level, shape: shape, parent: parent, name: name,
            size: size, mark: mark, share: share, states: states, nameText: nameText,
            sizeText: sizeText, sizeIsInside: sizeIsInside, linkWidth: linkWidth)
    }
}

/// Bir öğeye tıklamanın ya da Return'ün yapacağı iş / What a click or Return on an element does
public enum ChartAction: Equatable, Sendable {
    case reveal(NodeID)
    case openGroup(folder: NodeID, largest: NodeID)
}

/// Grafikte taşıma komutunun işaret ettiği şey: klavye odağındaki, sağ tıklanan ya da VoiceOver'ın
/// üzerinde eylem çalıştırılan düğüm veya yay
///
/// What the move command points at in a chart: the node or arc with the keyboard focus, the one
/// right-clicked, or the one a VoiceOver action runs on
public struct ChartTarget: Equatable, Sendable {
    public let content: ChartContent
    /// Ortadaki düğüm grafiğin klasörüdür / The centre node is the folder of the chart
    public let isCentre: Bool
    /// Okunduğu model ve ağaç / The model and tree it was read from
    let model: Int
    public let treeRevision: Int
    /// İşaret kaydırılıp görünümden çıkmış / The mark has been scrolled out of sight
    public var isOutOfSight = false
}

/// Ok tuşları / The arrow keys
public enum ChartMove: Sendable {
    case left, right, up, down
}

/// Bir klasörün çizilecek hali: ne nerede, hangi adla ve hangi boyutla. Ad, boyut ve durum
/// listenin satırından alınır, böylece grafik listeyle çelişemez. Çizim bilmez.
///
/// What a chart of one folder is made of: what goes where, under which name and size. Names,
/// sizes and states come from the list's rows, so a chart cannot disagree with the list. It
/// knows nothing about drawing.
public struct ChartScene: Sendable {
    /// Grafiğin altında söylenecek / What is said below the chart
    public enum Note: Equatable, Sendable {
        case empty
        case takesNoSpace
        /// Klasörün kendi durumu: okunamadı, iCloud'da, başka birim
        /// The state of the folder itself: not read, in iCloud, another volume
        case state(ItemState)
    }

    /// Yarım halkanın yeri / Where the half ring is
    public struct Fan: Hashable, Sendable {
        public let centre: CGPoint
        public let innerRadius: Double
    }

    public let kind: ChartKind
    public let folder: NodeID
    /// Sahnenin okuduğu model ve ağaç / The model and tree the scene was read from
    let model: Int
    public let treeRevision: Int
    public let folderName: String
    /// Üstünde klasör var mı; taranan konumun yoktur
    /// Whether there is a folder above; the scanned location has none
    public let hasEnclosingFolder: Bool
    /// Klasörün listedeki boyutu / The size of the folder as the list has it
    public let folderSize: UInt64
    public let folderMark: SizeMark
    /// Yerleşimin boyutu / The size laid out for
    public let size: CGSize
    public let elements: [ChartElement]
    public let fan: Fan?
    public let note: Note?

    private let nodeLayout: NodeLayout?
    private let ringLayout: HalfRingLayout?
    /// Halkanın üstten kırpılan boşluğu / The blank cut off the top of the half ring
    private let ringOffset: Double

    /// Sığ bir klasörde de yarım halkaya bu kadar halkalık yer kalır
    /// A shallow folder still keeps room for this many rings
    static let fewestRings = 3

    /// Daireye bu kadar yakın tıklama da sayılır / A click this close to a circle counts too
    static let slop = 3.0

    /// `otherDataName`, sistemin öbür verisinin listede gösterilen adıdır.
    /// `otherDataName` is the name the list shows for the other data of the system.
    @MainActor
    public static func make(
        _ kind: ChartKind, of browser: BrowserModel, size: CGSize, text: ChartText,
        otherDataName: String
    ) -> ChartScene {
        make(
            kind, of: browser, size: size, text: text, otherDataName: otherDataName,
            minimumAngle: HalfRingLayout.minimumAngle)
    }

    /// Ölçüm için daha küçük yaylar da çizilebilir / Thinner arcs too, for measurements
    @MainActor
    package static func make(
        _ kind: ChartKind, of browser: BrowserModel, size: CGSize, text: ChartText,
        otherDataName: String, minimumAngle: Double
    ) -> ChartScene {
        let folder = browser.shownFolder
        let tree = browser.tree
        func name(_ node: NodeID) -> String {
            tree.flags(of: node).contains(.otherSystemData) ? otherDataName : browser.name(of: node)
        }
        let row = browser.row(.item(folder))

        var elements: [ChartElement] = []
        var fan: Fan?
        var layoutSize = size
        var nodeLayout: NodeLayout?
        var ringLayout: HalfRingLayout?
        var ringOffset = 0.0
        switch kind {
        case .nodes:
            let layout = NodeLayout(of: folder, in: tree, size: size, text: text, name: name)
            nodeLayout = layout
            layoutSize = layout.size
            elements = layout.nodes.map { node in
                let states: [ItemState]
                let share: Double?
                let fullName: String
                switch node.content {
                case .item(let item):
                    let row = browser.row(.item(item))
                    states = row.states
                    share = node.role == .centre ? nil : row.share
                    fullName = name(item)
                case .group(_, let rest):
                    states = node.mark == .exact ? [] : [.partlyRead]
                    share = fraction(rest.size, of: row.size)
                    fullName = ""
                }
                return ChartElement(
                    content: node.content, role: node.role, level: node.depth,
                    shape: .circle(centre: node.centre, radius: node.radius), parent: node.parent,
                    name: fullName, size: node.size, mark: node.mark, share: share, states: states,
                    nameText: node.name, sizeText: node.sizeText, sizeIsInside: node.sizeIsInside,
                    linkWidth: node.linkWidth)
            }
        case .ring:
            let layout = HalfRingLayout(
                of: folder, in: tree, size: size, minimumAngle: minimumAngle)
            ringLayout = layout
            let place = Self.place(layout, width: size.width)
            ringOffset = place.offset
            layoutSize = place.size
            fan = place.fan
            // Bir iç halkanın `elements` içinde başladığı yer
            // Where the ring inside starts in `elements`
            var previous = 0
            for (depth, ring) in layout.rings.enumerated() {
                // Grup yayının eksiği için aynı klasörde tek tek çizilenler
                // What is drawn one by one in the same folder, for the mark of a group arc
                var drawn: [NodeID: Set<NodeID>] = [:]
                for arc in ring {
                    if case .item(let node) = arc.content, let parent = tree.parent(of: node) {
                        drawn[parent, default: []].insert(node)
                    }
                }
                let start = elements.count
                for arc in ring {
                    let mark: SizeMark
                    let states: [ItemState]
                    let share: Double?
                    let fullName: String
                    switch arc.content {
                    case .item(let item):
                        let row = browser.row(.item(item))
                        mark = SizeMark(of: item, in: tree)
                        states = row.states
                        share = row.share
                        fullName = name(item)
                    case .group(let owner, let rest):
                        mark = SizeMark(
                            restOf: owner, drawn: drawn[owner] ?? [], size: rest.size, in: tree)
                        states = mark == .exact ? [] : [.partlyRead]
                        share = fraction(rest.size, of: tree.sizes(of: owner).allocated)
                        fullName = ""
                    }
                    elements.append(
                        ChartElement(
                            content: arc.content, role: arc.role, level: depth + 1,
                            shape: Self.sector(layout, depth, arc.start, arc.end),
                            parent: arc.parent.map { previous + $0 }, name: fullName,
                            size: arc.size, mark: mark, share: share, states: states, nameText: nil,
                            sizeText: nil, sizeIsInside: false, linkWidth: 0))
                }
                previous = start
            }
        }

        let isAlone = kind == .nodes ? elements.count <= 1 : elements.isEmpty
        var note: Note?
        if isAlone {
            let own = row.states.first {
                [
                    .privacyDenied, .permissionDenied, .readFailed, .notLocal, .separateVolume,
                    .partlyRead,
                ].contains($0)
            }
            if let own {
                note = .state(own)
            } else {
                note = tree.children(of: folder).isEmpty ? .empty : .takesNoSpace
            }
        }
        return ChartScene(
            kind: kind, folder: folder, model: browser.serial,
            treeRevision: browser.treeRevision, folderName: name(folder),
            hasEnclosingFolder: tree.parent(of: folder) != nil,
            folderSize: row.size,
            folderMark: SizeMark(of: folder, in: tree), size: layoutSize, elements: elements,
            fan: fan, note: note, nodeLayout: nodeLayout, ringLayout: ringLayout,
            ringOffset: ringOffset)
    }

    /// Halkanın paneldeki yeri. Ölçek hep 6 halkaya göredir; boş kalan dış halkaların yeri
    /// kırpılır.
    ///
    /// Where the half ring sits. The scale is always that of 6 rings; the room of the empty outer
    /// ones is cut off.
    private static func place(
        _ layout: HalfRingLayout, width: CGFloat
    ) -> (offset: Double, size: CGSize, fan: Fan) {
        let height =
            layout.innerRadius
            + Double(max(layout.rings.count, fewestRings)) * layout.ringWidth
        let offset = max(0, layout.centre.y - height)
        return (
            offset, CGSize(width: width, height: layout.centre.y - offset),
            Fan(
                centre: CGPoint(x: layout.centre.x, y: layout.centre.y - offset),
                innerRadius: layout.innerRadius)
        )
    }

    private static func sector(
        _ layout: HalfRingLayout, _ depth: Int, _ start: Double, _ end: Double
    ) -> ChartElement.Shape {
        let inner = layout.innerRadius + Double(depth) * layout.ringWidth
        return .arc(start: start, end: end, inner: inner, outer: inner + layout.ringWidth)
    }

    /// Aynı grafik başka bir boyutta. Ağaç yeniden okunmaz: pencere ya da ayırıcı sürüklenirken
    /// her adımda büyük bir klasörü yeniden sıralamak ana iş parçacığını tutardı.
    ///
    /// The same chart at another size, without reading the tree again: ranking a large folder at
    /// every step of a window or divider drag would hold the main thread.
    public func resized(to size: CGSize, text: ChartText) -> ChartScene {
        if let nodeLayout {
            let layout = nodeLayout.resized(to: size, text: text)
            let placed = zip(elements, layout.nodes).map { element, node in
                element.placed(
                    .circle(centre: node.centre, radius: node.radius), nameText: node.name,
                    sizeText: node.sizeText, sizeIsInside: node.sizeIsInside)
            }
            return ChartScene(
                kind: kind, folder: folder, model: model, treeRevision: treeRevision,
                folderName: folderName,
                hasEnclosingFolder: hasEnclosingFolder, folderSize: folderSize,
                folderMark: folderMark, size: layout.size,
                elements: placed, fan: nil, note: note, nodeLayout: layout, ringLayout: nil,
                ringOffset: 0)
        }
        guard let ringLayout else {
            return self
        }
        let layout = ringLayout.resized(to: size)
        let place = Self.place(layout, width: size.width)
        let placed = elements.map { element in
            guard case .arc(let start, let end, _, _) = element.shape else {
                return element
            }
            return element.placed(
                Self.sector(layout, element.level - 1, start, end), nameText: nil, sizeText: nil,
                sizeIsInside: false)
        }
        return ChartScene(
            kind: kind, folder: folder, model: model, treeRevision: treeRevision,
            folderName: folderName,
            hasEnclosingFolder: hasEnclosingFolder, folderSize: folderSize, folderMark: folderMark,
            size: place.size, elements: placed,
            fan: place.fan, note: note, nodeLayout: nil, ringLayout: layout,
            ringOffset: place.offset)
    }

    private static func fraction(_ part: UInt64, of whole: UInt64) -> Double {
        whole == 0 ? 0 : min(Double(part) / Double(whole), 1)
    }

    /// Ekranda aynı görünür mü; aynıysa yeniden çizilmez
    /// Whether it looks the same on screen; if so it is not drawn again
    public func isSamePicture(as other: ChartScene) -> Bool {
        kind == other.kind && folder == other.folder && size == other.size
            && elements == other.elements && fan == other.fan && note == other.note
            && folderName == other.folderName && folderSize == other.folderSize
            && folderMark == other.folderMark
    }

    public var hasLargest: Bool {
        elements.contains { $0.role == .largest }
    }

    /// Noktadaki öğe. Düğümde ad ve boyut yazısı da hedeftir.
    /// The element at a point. The name and size of a node are targets too.
    public func index(at point: CGPoint) -> Int? {
        if let ringLayout {
            let inLayout = CGPoint(x: point.x, y: point.y + ringOffset)
            guard let found = ringLayout.position(at: inLayout) else {
                return nil
            }
            return ringLayout.rings.prefix(found.ring).reduce(found.index) { $0 + $1.count }
        }
        if let index = nodeLayout?.index(at: point, slop: Self.slop) {
            return index
        }
        return elements.firstIndex {
            [$0.nameText, $0.sizeText].contains { text in
                guard let text, !text.text.isEmpty else {
                    return false
                }
                return text.frame.contains(point)
            }
        }
    }

    public func index(of content: ChartContent) -> Int? {
        elements.firstIndex { $0.content.isSameTarget(as: content) }
    }

    public func target(of index: Int) -> ChartTarget? {
        guard elements.indices.contains(index) else {
            return nil
        }
        let element = elements[index]
        return ChartTarget(
            content: element.content, isCentre: element.role == .centre, model: model,
            treeRevision: treeRevision)
    }

    /// Listedeki seçimin grafikteki karşılığı. Kendi düğümü ya da yayı olmayan bir öğe seçiliyse
    /// onu tutan grup çerçevelenir.
    ///
    /// What stands for the list's selection. If the selected item has no node or arc of its own,
    /// the group that holds it is framed.
    @MainActor
    public func framedIndex(in browser: BrowserModel) -> Int? {
        let owner: NodeID?
        switch browser.selection {
        case .item(let node):
            if let index = elements.firstIndex(where: { $0.content == .item(node) }) {
                return index
            }
            owner = browser.tree.parent(of: node)
        case .group(let folder):
            owner = folder
        }
        guard owner == folder else {
            return nil
        }
        return elements.firstIndex {
            if case .group(let groupOwner, _) = $0.content {
                return groupOwner == folder && $0.level == 1
            }
            return false
        }
    }

    /// Ortadaki düğüm üst klasöre götürür. Ağaç sahneden sonra değiştiyse hiçbir şey yapılmaz:
    /// öğe artık yerinde olmayabilir.
    ///
    /// The centre node leads to the parent folder. Nothing is done if the tree changed after the
    /// scene was made: the item may be gone.
    @MainActor
    public func action(for index: Int, in browser: BrowserModel) -> ChartAction? {
        guard elements.indices.contains(index), browser.treeRevision == treeRevision else {
            return nil
        }
        let element = elements[index]
        switch element.content {
        case .item(let node):
            return .reveal(
                element.role == .centre ? browser.tree.parent(of: node) ?? node : node)
        case .group(let owner, let group):
            return .openGroup(folder: owner, largest: group.largest)
        }
    }

    // MARK: Klavye sırası / The keyboard order

    /// Düğümler listedeki sırayla: ortadaki, sonra her öğe ve içindekiler; grup, toplamının
    /// düştüğü yerde. Yaylar halka halka.
    ///
    /// Nodes in the order of the list: the centre, then each item and what is in it; the group
    /// where its total falls. Arcs ring by ring.
    public var order: [Int] {
        guard kind == .nodes, !elements.isEmpty else {
            return Array(elements.indices)
        }
        var blocks = elements.indices.filter { elements[$0].level == 1 }.map { index in
            [index] + elements.indices.filter { elements[$0].parent == index }
        }
        if let position = blocks.firstIndex(where: { elements[$0[0]].role == .group }) {
            let group = blocks.remove(at: position)
            let size = elements[group[0]].size
            let target = blocks.firstIndex { elements[$0[0]].size < size } ?? blocks.count
            blocks.insert(group, at: target)
        }
        return [0] + blocks.flatMap { $0 }
    }

    /// Ok tuşuyla gidilecek öğe / Where an arrow key leads
    public func neighbour(of index: Int?, _ move: ChartMove) -> Int? {
        let order = order
        guard let index, elements.indices.contains(index) else {
            return order.first
        }
        if kind == .nodes {
            let position = order.firstIndex(of: index) ?? 0
            let step = move == .left || move == .up ? -1 : 1
            return order[min(max(position + step, 0), order.count - 1)]
        }
        let element = elements[index]
        switch move {
        case .left, .right:
            let next = index + (move == .left ? -1 : 1)
            return elements.indices.contains(next) && elements[next].level == element.level
                ? next : index
        case .down:
            return element.parent ?? index
        case .up:
            if let child = elements.firstIndex(where: { $0.parent == index }) {
                return child
            }
            // Altında yay yoksa dış halkadaki en yakını / Without one below, the nearest outside
            let outer = elements.indices.filter { elements[$0].level == element.level + 1 }
            return outer.min {
                abs(elements[$0].middle - element.middle)
                    < abs(elements[$1].middle - element.middle)
            } ?? index
        }
    }
}

extension ChartElement {
    fileprivate var middle: Double {
        guard case .arc(let start, let end, _, _) = shape else {
            return 0
        }
        return (start + end) / 2
    }
}

extension ChartContent {
    /// Aynı hedef mi; grubun sayısı ve boyutu değişse de grup aynı klasörünkidir
    /// The same target; a group is that of its folder even when its count and size change
    fileprivate func isSameTarget(as other: ChartContent) -> Bool {
        switch (self, other) {
        case (.item(let first), .item(let second)): first == second
        case (.group(let first, _), .group(let second, _)): first == second
        default: false
        }
    }
}

extension ChartAction {
    /// Seçim tek yerde, `BrowserModel`'de durur / The selection lives in `BrowserModel` only
    @MainActor
    public func perform(on browser: BrowserModel) {
        switch self {
        case .reveal(let node):
            browser.reveal(node)
        case .openGroup(let folder, let largest):
            browser.openGroup(in: folder, largest: largest)
        }
    }
}

/// Sahne yalnızca klasör, görünüm ya da ağaç değişince ağaçtan yeniden kurulur; yalnız boyut
/// değiştiyse yeniden yerleştirilir. Ağacı değiştiren `treeRevision`'ı artırır, böylece gitmiş
/// bir öğe grafikte kalmaz. Listede klasör açmak grafiği değiştirmez.
///
/// A scene is made from the tree again only when the folder, view or tree changes; on a new size
/// alone it is placed again. Whoever replaces the tree raises `treeRevision`, so that no item
/// that is gone stays in a chart. Opening a folder in the list changes nothing in a chart.
@MainActor
public final class ChartSceneCache {
    private struct Key: Equatable {
        let kind: ChartKind
        let folder: NodeID
        let treeRevision: Int
    }

    /// Yeni bir tarama yeni bir modeldir, ağaç sürümü yine 0'dan başlar. Zayıf başvuru: bırakılan bir
    /// modelin adresi yenisine verilebilir.
    ///
    /// A new scan is a new model, whose tree revision starts from 0 again. A weak reference: a new one
    /// may get the address of one that was freed.
    private weak var model: BrowserModel?
    private var key: Key?
    private var size = CGSize.zero
    private var scene: ChartScene?

    public init() {}

    public func scene(
        _ kind: ChartKind, of browser: BrowserModel, size: CGSize, text: ChartText,
        otherDataName: String
    ) -> ChartScene {
        let next = Key(
            kind: kind, folder: browser.shownFolder, treeRevision: browser.treeRevision)
        let kept = model === browser && next == key ? scene : nil
        if let kept, size == self.size {
            return kept
        }
        let made =
            kept?.resized(to: size, text: text)
            ?? ChartScene.make(
                kind, of: browser, size: size, text: text, otherDataName: otherDataName)
        model = browser
        key = next
        self.size = size
        scene = made
        return made
    }
}
