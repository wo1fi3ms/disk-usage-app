import ScanCore

/// Bir öğe ve ayrılmış boyutu / An item and its allocated size
public struct SizedItem: Hashable, Sendable {
    public let node: NodeID
    public let size: UInt64

    public init(node: NodeID, size: UInt64) {
        self.node = node
        self.size = size
    }
}

/// Tek satırda, tek düğümde ya da tek yayda toplanan öğeler
/// The items folded into one row, node or arc
public struct ItemGroup: Hashable, Sendable {
    public let count: Int
    public let size: UInt64
    /// Gruptaki en büyük öğe; gruba tıklamak listede ona kaydırır
    /// The largest item of the group; clicking the group scrolls the list to it
    public let largest: NodeID

    public init(count: Int, size: UInt64, largest: NodeID) {
        self.count = count
        self.size = size
        self.largest = largest
    }
}

/// Bir klasörün çocuklarının "tek tek" ve "grup" diye ayrılmış hali. Listenin ve iki grafiğin
/// ortak kuralıdır.
///
/// - 20 ya da daha az öğede hepsi ayrıdır.
/// - Daha çoğunda bir öğe, klasörün en az yüzde 1'i VE en az 1.000.000 bayt ise ayrıdır; en çok
///   20 tane. 5'ten azı geçerse en büyük 5 yine ayrıdır.
/// - Kalanlar tek gruptur. Grup hiçbir zaman tek öğe tutmaz.
///
/// The children of a folder split into separate items and one group. The list and both charts
/// share this rule.
///
/// - With 20 items or fewer, all are separate.
/// - With more, an item is separate if it is at least 1 % of the folder AND at least 1,000,000
///   bytes; at most 20 of them. If fewer than 5 pass, the 5 largest are separate anyway.
/// - The rest is one group. A group never holds a single item.
public struct FolderGrouping: Hashable, Sendable {
    public static let ungroupedLimit = 20
    public static let minimumSeparate = 5
    public static let minimumSize: UInt64 = 1_000_000
    public static let pageSize = 100
    /// Bir klasörden en çok listelenen öğe; grupta tek öğe kalacaksa bir fazlası
    /// The most items listed for one folder; one more if a single item would be left over
    public static let listingLimit = 2000

    /// En büyükten küçüğe; eşit boyutlar ada göre / Largest first; equal sizes by name
    public let items: [SizedItem]
    public let group: ItemGroup?
    /// Çocukların toplamı; `items` artı `group`. Klasörün kendi blokları (exFAT, FAT) girmez.
    /// The total of the children: `items` plus `group`. The folder's own blocks (exFAT, FAT)
    /// are not part of it.
    public let total: UInt64

    /// Boyutu 0 olmayan çocuk sayısı / How many children have a size above 0
    let nonEmptyCount: Int
    /// Grubun ilk öğesi, boyutuyla / The first item of the group, with its size
    let groupHead: SizedItem?

    /// Grup açılınca daha çok öğe gelebilir mi / Whether another page would list more items
    public var canShowMore: Bool {
        group != nil && items.count < Self.listingLimit
    }

    /// `pages`, grubun kaç kez 100'er açıldığıdır. Sonuç her zaman bir öncekinin devamıdır:
    /// ilk öğeler aynı sırada kalır.
    ///
    /// `pages` is how often the group was opened by 100 more. A result always continues the
    /// one before: the first items stay in the same order.
    public init(of folder: NodeID, in tree: some TreeReading, pages: Int = 0) {
        let pages = min(max(pages, 0), Self.listingLimit / Self.pageSize)
        let extra = pages * Self.pageSize
        // Bir fazlası, gruba tek öğe kalıp kalmadığı içindir / One more, to spot a group of one
        let wanted = min(Self.listingLimit, Self.ungroupedLimit + extra) + 1
        let ranking = Ranking(of: folder, in: tree, count: wanted)

        var shown = ranking.childCount
        if ranking.childCount > Self.ungroupedLimit {
            let onePercent = ranking.total / 100 + (ranking.total % 100 == 0 ? 0 : 1)
            let threshold = max(onePercent, Self.minimumSize)
            let passing = ranking.items.prefix(Self.ungroupedLimit)
                .prefix { $0.size >= threshold }.count
            shown = min(Self.listingLimit, max(passing, Self.minimumSeparate) + extra)
            shown = min(shown, ranking.childCount)
            if ranking.childCount - shown == 1 {
                shown = ranking.childCount
            }
        }
        items = Array(ranking.items.prefix(shown))
        total = ranking.total
        nonEmptyCount = ranking.nonEmptyCount
        // Sıralama gösterilenden en az bir fazlasını tutar / The ranking holds at least one more
        groupHead = shown < ranking.childCount ? ranking.items[shown] : nil
        if let head = groupHead {
            let listed = items.reduce(0) { saturatingSum($0, $1.size) }
            group = ItemGroup(
                count: ranking.childCount - shown, size: ranking.total - listed, largest: head.node)
        } else {
            group = nil
        }
    }
}

func saturatingSum(_ left: UInt64, _ right: UInt64) -> UInt64 {
    let (sum, overflow) = left.addingReportingOverflow(right)
    return overflow ? .max : sum
}
