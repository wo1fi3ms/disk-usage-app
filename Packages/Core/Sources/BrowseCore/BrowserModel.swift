import ChartLayout
import Observation
import ScanCore

/// Bir taramanın gezilmesi: açık klasörler, gruptan açılan sayfalar ve seçim. Liste, ayrıntı
/// paneli ve sonraki grafikler aynı nesneyi paylaşır. Ağaç yalnızca `TreeReading` ile okunur,
/// böylece yerine taşınanları gizleyen bir katman konabilir.
///
/// Browsing one scan: the open folders, the pages opened from groups, and the selection. The
/// list, the detail panel and later the charts share this object. The tree is read through
/// `TreeReading` only, so that a layer which hides moved items can take its place.
@MainActor
@Observable
public final class BrowserModel {
    /// Listenin bir satıra kaydırılması isteği / A request to scroll the list to a row
    public struct ScrollRequest: Equatable, Sendable {
        public let row: RowID
        /// Aynı satır yeniden istenebilsin diye artar / Rises so the same row can be asked again
        public let number: Int
    }

    /// Bir satır etkinleştirilince arayüzün yapacağı iş
    /// What the interface has to do after a row was activated
    public enum Activation: Equatable, Sendable {
        case none
        case revealInFinder(NodeID)
    }

    public let tree: any TreeReading
    /// Kökün adı: diskin adı ya da klasörün adı / The name of the root: of the disk or folder
    public let rootName: String
    public let rootIsDisk: Bool
    public let unreadableFolderCount: Int
    /// Diskin rakamları; yalnızca bütün bir birimde ve ölçüm bitince
    /// The figures of the disk; for a whole volume only, once measured
    public internal(set) var diskUse: DiskUse?

    public private(set) var selection: RowID
    public private(set) var expanded: Set<NodeID>
    /// Açık klasörler ya da sayfalar değişince artar / Rises when open folders or pages change
    public private(set) var revision = 0
    public private(set) var scrollRequest: ScrollRequest?

    @ObservationIgnored private var pages: [NodeID: Int] = [:]
    @ObservationIgnored private var groupings: [NodeID: FolderGrouping] = [:]
    @ObservationIgnored private var expandability: [NodeID: Bool] = [:]
    @ObservationIgnored private var partialGroups: [NodeID: Bool] = [:]

    public init(
        tree: any TreeReading, rootName: String, rootIsDisk: Bool = false,
        unreadableFolderCount: Int = 0, diskUse: DiskUse? = nil
    ) {
        self.diskUse = diskUse
        self.tree = tree
        self.rootName = rootName
        self.rootIsDisk = rootIsDisk
        self.unreadableFolderCount = unreadableFolderCount
        selection = .item(tree.root)
        expanded = [tree.root]
    }

    // MARK: Satırlar / Rows

    /// Klasörün ortak kurala göre ayrılmış çocukları; hesap saklanır
    /// The children of a folder split by the shared rule; the result is kept
    public func grouping(of folder: NodeID) -> FolderGrouping {
        // Sayfalar gözlenmez; bunu okuyan görünüm değişikliği `revision` ile duyar
        // The pages are not observed; a view that reads this hears of a change through `revision`
        _ = revision
        if let grouping = groupings[folder] {
            return grouping
        }
        let grouping = FolderGrouping(of: folder, in: tree, pages: pages[folder] ?? 0)
        groupings[folder] = grouping
        return grouping
    }

    public func pageCount(of folder: NodeID) -> Int {
        pages[folder] ?? 0
    }

    /// Klasörün satırları: öğeler büyükten küçüğe, grup satırı toplamının düştüğü yerde. Eşit
    /// boyutta öğe gruptan önce gelir.
    /// The rows of a folder: items largest first, the group row where its total falls. At equal
    /// size an item comes before the group.
    public func rows(of folder: NodeID) -> [RowID] {
        let grouping = grouping(of: folder)
        var rows = grouping.items.map { RowID.item($0.node) }
        if let group = grouping.group {
            let index =
                grouping.items.firstIndex { $0.size < group.size } ?? grouping.items.count
            rows.insert(.group(folder: folder), at: index)
        }
        return rows
    }

    public func isExpandable(_ node: NodeID) -> Bool {
        if let known = expandability[node] {
            return known
        }
        let result = tree.flags(of: node).contains(.directory) && !tree.children(of: node).isEmpty
        expandability[node] = result
        return result
    }

    public func row(_ id: RowID) -> ListRow {
        switch id {
        case .item(let node):
            let flags = tree.flags(of: node)
            let size = tree.sizes(of: node).allocated
            return ListRow(
                id: id, name: name(of: node), size: size, share: share(of: node) ?? 1,
                states: ItemState.states(of: flags), kind: kind(of: node),
                isExpandable: isExpandable(node), groupCount: 0, canShowMore: false,
                isLowerBound: flags.contains(.sizeIsLowerBound),
                isSizeUnknown: isSizeUnknown(flags: flags, size: size))
        case .group(let folder):
            let grouping = grouping(of: folder)
            let group = grouping.group
            let size = group?.size ?? 0
            let isPartial = isGroupPartial(in: folder)
            return ListRow(
                id: id, name: "", size: size,
                share: fraction(size, of: tree.sizes(of: folder).allocated),
                states: isPartial ? [.partlyRead] : [], kind: nil, isExpandable: false,
                groupCount: group?.count ?? 0, canShowMore: grouping.canShowMore,
                isLowerBound: isPartial, isSizeUnknown: isPartial && size == 0)
        }
    }

    /// Grupta boyutu eksik bir öğe var mı. Eksiklik yukarı doğru işaretlendiği için yalnızca
    /// işaretli klasörün çocuklarına bakılır.
    ///
    /// Whether the group holds an item with a missing size. A missing size is marked upwards, so
    /// only the children of a marked folder are looked at.
    private func isGroupPartial(in folder: NodeID) -> Bool {
        let grouping = grouping(of: folder)
        if let known = partialGroups[folder] {
            return known
        }
        var result = false
        if grouping.group != nil, tree.flags(of: folder).contains(.sizeIsLowerBound) {
            let listed = Set(grouping.items.map(\.node))
            result = tree.children(of: folder).contains {
                tree.flags(of: $0).contains(.sizeIsLowerBound) && !listed.contains($0)
            }
        }
        partialGroups[folder] = result
        return result
    }

    /// Ekranda görünen ad; kök için verilen ad
    /// The name on screen; the given one for the root
    public func name(of node: NodeID) -> String {
        displayName(node == tree.root ? rootName : tree.name(of: node))
    }

    public func kind(of node: NodeID) -> ItemKind {
        if node == tree.root, rootIsDisk {
            return .disk
        }
        return ItemKind(flags: tree.flags(of: node), name: tree.name(of: node))
    }

    private func share(of node: NodeID) -> Double? {
        guard let parent = tree.parent(of: node) else {
            return nil
        }
        return fraction(tree.sizes(of: node).allocated, of: tree.sizes(of: parent).allocated)
    }

    private func fraction(_ part: UInt64, of whole: UInt64) -> Double {
        whole == 0 ? 0 : min(Double(part) / Double(whole), 1)
    }

    /// Okunamayan, yerelde olmayan ya da başka birim olan ve hiçbir şeyi sayılamayan öğe
    /// An unreadable or non-local item, or another volume, of which nothing was counted
    private func isSizeUnknown(flags: NodeFlags, size: UInt64) -> Bool {
        let isOtherVolume = flags.contains(.mountPoint) && !flags.contains(.otherSystemData)
        return size == 0 && (flags.contains(.sizeIsLowerBound) || isOtherVolume)
    }

    // MARK: Seçim ve açma / Selection and opening

    public func select(_ row: RowID) {
        if selection != row {
            selection = row
        }
    }

    public func setExpanded(_ folder: NodeID, _ isExpanded: Bool) {
        if isExpanded {
            guard isExpandable(folder), expanded.insert(folder).inserted else {
                return
            }
        } else {
            guard expanded.remove(folder) != nil else {
                return
            }
            // Gizlenen seçim kapatılan klasöre çıkar / A hidden selection moves to the folder
            if isInside(selection, folder) {
                selection = .item(folder)
            }
        }
        revision += 1
    }

    /// Gruptan 100 öğe daha listeler. Grup kalmazsa seçim ilk yeni öğeye geçer.
    /// Lists 100 more items of the group. If no group is left, the selection moves to the first
    /// new item.
    public func showMore(in folder: NodeID) {
        let before = grouping(of: folder)
        guard before.canShowMore, let head = before.group?.largest else {
            return
        }
        addPages(1, to: folder)
        if selection == .group(folder: folder), grouping(of: folder).group == nil {
            selection = .item(head)
        }
        revision += 1
    }

    private func addPages(_ count: Int, to folder: NodeID) {
        pages[folder, default: 0] += count
        groupings[folder] = nil
        partialGroups[folder] = nil
    }

    /// Return tuşu ve grup satırına tıklama / The Return key, and a click on a group row
    public func activate(_ row: RowID) -> Activation {
        guard case .group(let folder) = row else {
            return .none
        }
        select(row)
        guard grouping(of: folder).canShowMore else {
            return .revealInFinder(folder)
        }
        showMore(in: folder)
        return .none
    }

    /// Sağ ok: kapalı klasörü açar, açıksa ilk satırına geçer
    /// Right arrow: opens a closed folder, or moves to the first row of an open one
    public func moveRight() {
        guard case .item(let node) = selection, isExpandable(node) else {
            return
        }
        if !expanded.contains(node) {
            setExpanded(node, true)
        } else if let first = rows(of: node).first {
            selection = first
            requestScroll(to: first)
        }
    }

    /// Sol ok: açık klasörü kapatır, kapalıysa ya da dosyaysa üst klasöre geçer
    /// Left arrow: closes an open folder, or moves to the parent from a closed one or a file
    public func moveLeft() {
        let parent: NodeID?
        switch selection {
        case .item(let node):
            if expanded.contains(node), isExpandable(node) {
                setExpanded(node, false)
                return
            }
            parent = tree.parent(of: node)
        case .group(let folder):
            parent = folder
        }
        if let parent {
            selection = .item(parent)
            requestScroll(to: selection)
        }
    }

    /// Öğeyi seçer, üst klasörlerini açar ve gerekiyorsa gruptan listeler. Listeleme sınırının
    /// ötesindeki öğe için grup satırı seçilir.
    /// Selects an item, opens the folders above it and lists it from the group if need be. For an
    /// item beyond the listing limit the group row is selected.
    public func reveal(_ node: NodeID) {
        let row = open(downTo: node)
        selection = row
        requestScroll(to: row)
    }

    /// Grafikte bir gruba tıklamak: klasör açılır ve seçili kalır, liste gruptaki en büyük
    /// öğeye kaydırır.
    /// A click on a group of a chart: the folder opens and stays selected, and the list scrolls
    /// to the largest item of the group.
    public func openGroup(in folder: NodeID, largest: NodeID) {
        _ = open(downTo: folder)
        setExpanded(folder, true)
        selection = .item(folder)
        requestScroll(to: list(largest, in: folder) ? .item(largest) : .group(folder: folder))
    }

    /// Kökten düğüme kadar klasörleri açar; düğümün ya da onu tutan grubun satırını verir
    /// Opens the folders from the root down to the node; returns its row, or that of the group
    /// holding it
    private func open(downTo node: NodeID) -> RowID {
        var chain = [node]
        while let parent = tree.parent(of: chain[chain.count - 1]) {
            chain.append(parent)
        }
        var row = RowID.item(tree.root)
        for child in chain.reversed().dropFirst() {
            guard let folder = tree.parent(of: child) else {
                break
            }
            setExpanded(folder, true)
            guard list(child, in: folder) else {
                return .group(folder: folder)
            }
            row = .item(child)
        }
        return row
    }

    /// Öğeyi klasörünün listesine getirir; sınırın ötesindeyse `false`. Sırası bir kez bulunur:
    /// büyük bir klasörü her sayfa için yeniden sıralamak ana iş parçacığını tutar.
    ///
    /// Brings an item into the listing of its folder; `false` if it is beyond the limit. Its rank
    /// is found once: ranking a large folder again for every page holds up the main thread.
    private func list(_ node: NodeID, in folder: NodeID) -> Bool {
        let current = grouping(of: folder)
        if current.items.contains(where: { $0.node == node }) {
            return true
        }
        guard current.canShowMore else {
            return false
        }
        let everything = FolderGrouping(of: folder, in: tree, pages: .max)
        guard let index = everything.items.firstIndex(where: { $0.node == node }) else {
            return false
        }
        let missing = index + 1 - current.items.count
        addPages(
            (missing + FolderGrouping.pageSize - 1) / FolderGrouping.pageSize, to: folder)
        revision += 1
        return true
    }

    private func requestScroll(to row: RowID) {
        scrollRequest = ScrollRequest(row: row, number: (scrollRequest?.number ?? 0) + 1)
    }

    private func isInside(_ row: RowID, _ folder: NodeID) -> Bool {
        var current: NodeID?
        switch row {
        case .item(let node): current = tree.parent(of: node)
        case .group(let parent): current = parent
        }
        while let node = current {
            if node == folder {
                return true
            }
            current = tree.parent(of: node)
        }
        return false
    }

    // MARK: Ayrıntı ve vurgu / Detail and highlight

    /// Panelin ve grafiklerin gösterdiği klasör: seçili klasör, ya da seçili dosyanın veya
    /// grubun klasörü
    /// The folder the panel and charts show: the selected folder, or the folder of the selected
    /// file or group
    public var shownFolder: NodeID {
        switch selection {
        case .item(let node):
            tree.flags(of: node).contains(.directory) ? node : tree.parent(of: node) ?? node
        case .group(let folder):
            folder
        }
    }

    /// "En büyük" diye vurgulananlar: gösterilen klasörün en büyük öğesi ve onun en büyüğü
    /// What is marked as largest: the largest item of the shown folder, and the largest in that
    public var highlighted: Set<NodeID> {
        var result: Set<NodeID> = []
        var folder = shownFolder
        for _ in 0..<2 {
            guard isExpandable(folder), let first = grouping(of: folder).items.first,
                first.size > 0
            else {
                break
            }
            result.insert(first.node)
            folder = first.node
        }
        return result
    }

    public var detail: ItemDetail {
        let node: NodeID
        var group: ItemDetail.SelectedGroup?
        switch selection {
        case .item(let selected):
            node = selected
        case .group(let folder):
            node = folder
            group = grouping(of: folder).group.map {
                ItemDetail.SelectedGroup(
                    count: $0.count, size: $0.size, isLowerBound: isGroupPartial(in: folder))
            }
        }
        let flags = tree.flags(of: node)
        let sizes = tree.sizes(of: node)
        // Uzunluk yalnızca dosyanındır; klasörünki seyrek ve iCloud dosyalarıyla şişer. Başka
        // yerde sayılan dosya toplamlara 0 ekler ama uzunluğu kendinindir.
        // Only a file has a length to show; that of a folder is blown up by sparse and iCloud
        // files. A file counted elsewhere adds 0 to the totals but its length is its own.
        var fileSize: UInt64?
        if flags.isDisjoint(with: [.directory, .symbolicLink, .special]) {
            fileSize =
                flags.contains(.countedElsewhere)
                ? tree.identity(of: node).dataLength : sizes.logical
        }
        return ItemDetail(
            node: node, name: name(of: node), kind: kind(of: node), allocated: sizes.allocated,
            fileSize: fileSize,
            lengthNote: fileSize.flatMap {
                LengthNote(length: $0, allocated: sizes.allocated, flags: flags)
            },
            share: isSizeUnknown(flags: flags, size: sizes.allocated) ? nil : share(of: node),
            states: ItemState.states(of: flags),
            isLowerBound: flags.contains(.sizeIsLowerBound),
            isSizeUnknown: isSizeUnknown(flags: flags, size: sizes.allocated),
            path: tree.path(of: node), selectedGroup: group)
    }

    /// Okunamayan klasör sayısı. Eksik boyut yukarı doğru işaretlendiği için yalnızca işaretli
    /// klasörlere girmek yeter.
    /// How many folders could not be read. A missing size is marked upwards, so only the marked
    /// folders have to be entered.
    public nonisolated static func unreadableFolders(in tree: some TreeReading) -> Int {
        var count = 0
        var pending = [tree.root]
        while let folder = pending.popLast() {
            let flags = tree.flags(of: folder)
            if !flags.isDisjoint(with: .unreadable) {
                count += 1
            }
            for child in tree.children(of: folder) {
                let flags = tree.flags(of: child)
                if flags.contains(.directory), flags.contains(.sizeIsLowerBound) {
                    pending.append(child)
                }
            }
        }
        return count
    }
}
