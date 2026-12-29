import Foundation
import ScanCore

/// Bir yay. Açılar radyandır: 0 yelpazenin sol ucu, π sağ ucu; üstten saat yönünde artar.
/// One arc. Angles are radians: 0 is the left end of the fan, π the right end, growing
/// clockwise over the top.
public struct ChartArc: Hashable, Sendable {
    public let content: ChartContent
    public let role: ChartRole
    public let size: UInt64
    public let start: Double
    public let end: Double
    /// İç halkadaki üst yayın yeri; ilk halkada yok
    /// The parent arc's position in the ring inside; none in the first ring
    public let parent: Int?
}

/// Yarım halka: gösterilen klasörden en çok 6 halka, 180 derecelik yelpaze. Her klasörde ortak
/// gruplama kuralı uygulanır; `minimumAngle`'dan dar yaylar grup yayına katılır (grupta tek öğe
/// kalacaksa o öğe kendisi çizilir). Boyutu 0 olan öğenin yayı yoktur. Yay sayısı sınırı aşacak
/// halka ve ötesi çizilmez. Koordinatlar sol üstten başlar, y aşağı artar.
///
/// The half ring: at most 6 rings from the shown folder, over 180 degrees. Every folder uses the
/// shared grouping rule; arcs narrower than `minimumAngle` join the group arc (an item that
/// would be alone there is shown itself). Items of size 0 get no arc. A ring that would pass the
/// arc limit, and all rings outside it, are left out. Coordinates start at the top left and y
/// grows downwards.
public struct HalfRingLayout: Sendable {
    public static let minimumAngle = Double.pi / 180
    public static let ringLimit = 6
    public static let arcLimit = 1499
    /// Ortadaki boşluğun dış yarıçapa oranı / The hole's share of the outer radius
    static let holeShare = 0.3

    public let folder: NodeID
    /// Çocukların toplamı / The total of the folder's children
    public let total: UInt64
    /// İçten dışa; her halka başlangıç açısına göre sıralı
    /// Inside out; every ring is sorted by start angle
    public let rings: [[ChartArc]]
    /// Yelpazenin merkezi (alt kenarın ortası) / Centre of the fan (middle of its base)
    public let centre: CGPoint
    public let innerRadius: Double
    public let ringWidth: Double
    private let ringLimit: Int

    public var arcCount: Int {
        rings.reduce(0) { $0 + $1.count }
    }

    /// Yayları verilen alana yerleştirir. Halka genişliği her zaman `ringLimit`'e göre
    /// hesaplanır, böylece sığ bir klasör aynı ölçekte görünür. Klasörde çok küçük öğeler varsa
    /// `.largest` yayı olmayabilir.
    ///
    /// Lays the arcs out in the given area. The ring width is always worked out for `ringLimit`
    /// rings, so a shallow folder keeps the same scale. A folder of very small items may have no
    /// `.largest` arc.
    public init(of folder: NodeID, in tree: some TreeReading, size: CGSize) {
        self.init(of: folder, in: tree, size: size, arcLimit: Self.arcLimit)
    }

    /// Ölçüm ve testler için ayarlanabilir / Tunable for measurements and tests
    package init(
        of folder: NodeID, in tree: some TreeReading, size: CGSize,
        minimumAngle: Double = HalfRingLayout.minimumAngle,
        ringLimit: Int = HalfRingLayout.ringLimit, arcLimit: Int = HalfRingLayout.arcLimit
    ) {
        let ringLimit = max(ringLimit, 1)
        // Çıkarmayla bulunan açı, kabul edilen açıdan bir yuvarlama kadar küçük olabilir
        // An angle got by subtraction can be one rounding step under the accepted one
        let drawnInside = minimumAngle - 1e-9
        var rings: [[ChartArc]] = []
        var total: UInt64 = 0
        var count = 0
        for depth in 0..<ringLimit {
            var ring: [ChartArc] = []
            if depth == 0 {
                let grouping = FolderGrouping(of: folder, in: tree)
                total = grouping.total
                Self.append(
                    grouping, of: folder, to: &ring, from: 0, to: .pi, parent: nil, depth: 0,
                    marksLargest: true, minimumAngle: minimumAngle)
            } else {
                for (index, arc) in rings[depth - 1].enumerated() {
                    guard case .item(let node) = arc.content, arc.end - arc.start >= drawnInside
                    else {
                        continue
                    }
                    Self.append(
                        FolderGrouping(of: node, in: tree), of: node, to: &ring,
                        from: arc.start, to: arc.end, parent: index, depth: depth,
                        marksLargest: depth == 1 && arc.role == .largest,
                        minimumAngle: minimumAngle)
                    if ring.count > arcLimit {
                        break
                    }
                }
            }
            count += ring.count
            if ring.isEmpty || count > arcLimit {
                break
            }
            rings.append(ring)
        }
        self.init(
            folder: folder, total: total, rings: rings, ringLimit: ringLimit, size: size)
    }

    private init(
        folder: NodeID, total: UInt64, rings: [[ChartArc]], ringLimit: Int, size: CGSize
    ) {
        let width = size.width.isFinite ? max(0, Double(size.width)) : 0
        let height = size.height.isFinite ? max(0, Double(size.height)) : 0
        let radius = min(width / 2, height)
        self.folder = folder
        self.total = total
        self.rings = rings
        self.ringLimit = ringLimit
        centre = CGPoint(x: width / 2, y: (height + radius) / 2)
        innerRadius = radius * Self.holeShare
        ringWidth = (radius - innerRadius) / Double(ringLimit)
    }

    /// Aynı yaylar yeni boyutta; ağaç yeniden okunmaz
    /// The same arcs at a new size, without reading the tree again
    public func resized(to size: CGSize) -> HalfRingLayout {
        HalfRingLayout(
            folder: folder, total: total, rings: rings, ringLimit: ringLimit, size: size)
    }

    /// Bir klasörün yaylarını üst yayın açısına böler. Sınırlar birikimli toplamdan hesaplanır ve
    /// son yay tam üst sınırda biter.
    ///
    /// Splits the parent's angle among a folder's arcs. Edges come from running totals and the
    /// last arc ends exactly on the parent's edge.
    private static func append(
        _ grouping: FolderGrouping, of folder: NodeID, to ring: inout [ChartArc],
        from start: Double, to end: Double, parent: Int?, depth: Int, marksLargest: Bool,
        minimumAngle: Double
    ) {
        guard grouping.total > 0 else {
            return
        }
        let sweep = end - start
        let total = Double(grouping.total)
        var wide = grouping.items.prefix {
            $0.size > 0 && sweep * (Double($0.size) / total) >= minimumAngle
        }.count
        let childCount = grouping.items.count + (grouping.group?.count ?? 0)
        var shown = Array(grouping.items.prefix(wide))
        // Sırada bekleyen ilk öğe / The first item still waiting
        var head = grouping.items.dropFirst(wide).first ?? grouping.groupHead
        // Grupta boyutlu tek öğe kalacaksa kendisi çizilir; boyutu 0 olanlar sayılmaz
        // An item that would be alone in the group is drawn itself; empty items do not count
        if grouping.nonEmptyCount - wide == 1, let single = head {
            shown.append(single)
            wide += 1
            head = nil
        }
        var arcs: [(content: ChartContent, role: ChartRole, size: UInt64)] = []
        var listed: UInt64 = 0
        for (index, item) in shown.enumerated() {
            listed = saturatingSum(listed, item.size)
            let role: ChartRole =
                marksLargest && index == 0 ? .largest : depth == 0 ? .firstLevel : .deeperLevel
            arcs.append((.item(item.node), role, item.size))
        }
        if childCount > wide, grouping.total > listed, let head {
            let rest = ItemGroup(
                count: childCount - wide, size: grouping.total - listed, largest: head.node)
            arcs.append((.group(folder: folder, rest), .group, rest.size))
        }
        var running: UInt64 = 0
        var edge = start
        for (index, arc) in arcs.enumerated() {
            running = saturatingSum(running, arc.size)
            let next =
                index == arcs.count - 1
                ? end : min(end, start + sweep * (Double(running) / total))
            if next > edge {
                ring.append(
                    ChartArc(
                        content: arc.content, role: arc.role, size: arc.size, start: edge,
                        end: next, parent: parent))
                edge = next
            }
        }
    }

    /// Noktanın yayı: uzaklık halkayı verir, açı o halkada ikili aramayla bulunur.
    /// The arc under a point: the distance gives the ring, a binary search over the angle the arc.
    public func position(at point: CGPoint) -> (ring: Int, index: Int)? {
        let x = Double(point.x - centre.x)
        let y = Double(centre.y - point.y)
        let distance = hypot(x, y)
        guard y >= 0, ringWidth > 0, distance >= innerRadius else {
            return nil
        }
        let offset = (distance - innerRadius) / ringWidth
        guard offset < Double(rings.count) else {
            return nil
        }
        let ring = Int(offset)
        let angle = Double.pi - atan2(y, x)
        let arcs = rings[ring]
        // Başlangıcı açıyı geçmeyen son yay / The last arc starting at or before the angle
        var low = 0
        var high = arcs.count
        while low < high {
            let middle = (low + high) / 2
            if arcs[middle].start <= angle {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low > 0 else {
            return nil
        }
        let arc = arcs[low - 1]
        guard angle < arc.end || (angle == .pi && arc.end == .pi) else {
            return nil
        }
        return (ring, low - 1)
    }

    public func hit(at point: CGPoint) -> ChartContent? {
        position(at: point).map { rings[$0.ring][$0.index].content }
    }
}
