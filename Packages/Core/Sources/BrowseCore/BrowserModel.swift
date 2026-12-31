import ChartLayout
import Foundation
import Observation
import ScanCore
import VolumeInfo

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

    public struct FinderRequest: Equatable, Sendable {
        public let node: NodeID
        public let number: Int
    }

    public enum PanelChange: Equatable, Sendable {
        case wider, narrower, automatic
    }

    public struct PanelRequest: Equatable, Sendable {
        public let change: PanelChange
        public let number: Int
    }

    public struct SelectionSummary: Equatable, Sendable {
        public let count: Int
        public let size: UInt64
        public let isLowerBound: Bool
    }

    /// Taşımadan sonra taşınanları gizleyen ağaç olur / After a move it hides what was moved
    public private(set) var tree: any TreeReading
    /// Kökün adı: diskin adı ya da klasörün adı / The name of the root: of the disk or folder
    public let rootName: String
    public let rootIsDisk: Bool
    public private(set) var unread: UnreadFolders
    /// Taramanın okuyamadıkları; disk rakamlarını açıklar ve rakamlar gibi taşımayla değişmez
    /// What the scan could not read; it explains the disk figures and, like them, does not change
    /// with a move
    public let scannedUnread: UnreadFolders
    public var unreadableFolderCount: Int { unread.count }
    /// Ayrıntı panelinin yerinde okunamayanlar listesi açık mı
    /// Whether the list of unread folders is shown in place of the detail panel
    public var isUnreadListShown = false
    /// Disk yalnızca görüntülenebiliyorsa nedeni / Why the disk can only be viewed, if so
    public let viewOnly: Disk.ViewOnlyReason?
    /// Diskin rakamları; yalnızca bütün bir birimde ve ölçüm bitince
    /// The figures of the disk; for a whole volume only, once measured
    public internal(set) var diskUse: DiskUse?

    /// Panelin ve grafiklerin izlediği satır; `selectedRows` içindedir
    /// The row the panel and charts follow; it is in `selectedRows`
    public private(set) var selection: RowID
    /// Listede seçili bütün satırlar; hiç boş değildir
    /// Every row selected in the list; never empty
    public private(set) var selectedRows: Set<RowID>
    /// Her taramanın modeli ayrıdır: eski bir hedef yenisinde hiçbir şey göstermez
    /// Every scan has a model of its own: an old target shows nothing in a new one
    let serial = BrowserModel.nextSerial()
    private static var serials = 0
    private static func nextSerial() -> Int {
        serials += 1
        return serials
    }

    /// Ağaç değişince artar: liste baştan kurulur / Rises when the tree changes: the list is rebuilt
    public private(set) var treeRevision = 0
    /// Bu taramadan sonra Çöp Sepeti'ne taşınan öğe sayısı ve toplam boyutu
    /// How many items went to the Trash since this scan, and their total size
    public private(set) var movedCount = 0
    public private(set) var movedSize: UInt64 = 0
    public private(set) var movedSizeIsLowerBound = false
    /// Tarandığı hâliyle ağaç ve taşınan en üst düğümler; taşınan boyut bunlardan bulunur
    /// The tree as scanned and the topmost nodes moved; the moved size is worked out from them
    @ObservationIgnored private let scanned: any TreeReading
    @ObservationIgnored private var movedTops: Set<NodeID> = []
    public private(set) var expanded: Set<NodeID>
    /// Açık klasörler ya da sayfalar değişince artar / Rises when open folders or pages change
    public private(set) var revision = 0
    public private(set) var scrollRequest: ScrollRequest?
    /// Klavye odağı grafikteyken orada işaretli olan: taşıma komutu seçime değil buna uygulanır
    /// What is marked in a chart that has the keyboard focus: the move command applies to it and
    /// not to the selection
    public private(set) var chartTarget: ChartTarget?
    /// Listeye odak verilmesi istendikçe artar / Rises each time the list is asked to take focus
    public private(set) var listFocusRequest = 0
    /// Menüden "Finder'da Göster" / "Show in Finder" asked for from a menu
    public private(set) var finderRequest: FinderRequest?
    /// Menüden panel genişliği / The panel width, asked for from a menu
    public private(set) var panelRequest: PanelRequest?

    @ObservationIgnored private var pages: [NodeID: Int] = [:]
    @ObservationIgnored private var groupings: [NodeID: FolderGrouping] = [:]
    @ObservationIgnored private var expandability: [NodeID: Bool] = [:]
    @ObservationIgnored private var partialGroups: [NodeID: Bool] = [:]
    /// Listelenebilecek öğelerin sırası; klasör başına bir kez hesaplanır
    /// The rank of the items that can be listed; worked out once for each folder
    @ObservationIgnored private var ranks: [NodeID: [NodeID: Int]] = [:]

    /// Sonucun elde edildiği an; başlangıç ekranı saklanan sonuç için söyler
    /// When the result was made; the start screen says it for a kept result
    public let scannedAt: Date

    public init(
        tree: any TreeReading, rootName: String, rootIsDisk: Bool = false,
        unread: UnreadFolders = UnreadFolders(), diskUse: DiskUse? = nil,
        viewOnly: Disk.ViewOnlyReason? = nil, scannedAt: Date = Date()
    ) {
        self.scannedAt = scannedAt
        self.diskUse = diskUse
        self.viewOnly = viewOnly
        self.tree = tree
        scanned = tree
        self.rootName = rootName
        self.rootIsDisk = rootIsDisk
        self.unread = unread
        scannedUnread = unread
        selection = .item(tree.root)
        selectedRows = [.item(tree.root)]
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
        select([row], lead: row)
    }

    /// Listede birden çok satır seçmek; `lead` panelin göstereceği satırdır
    /// Selecting several rows in the list; `lead` is the row the panel shows
    public func select(_ rows: [RowID], lead: RowID) {
        let rows = Set(rows).union([lead])
        if selection != lead {
            selection = lead
        }
        if selectedRows != rows {
            selectedRows = rows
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
            dropHiddenSelection(under: folder)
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
        if grouping(of: folder).group == nil, selectedRows.contains(.group(folder: folder)) {
            if selection == .group(folder: folder) {
                select(.item(head))
            } else {
                selectedRows.remove(.group(folder: folder))
            }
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
            select(first)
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
            select(.item(parent))
            requestScroll(to: selection)
        }
    }

    /// Öğeyi seçer, üst klasörlerini açar ve gerekiyorsa gruptan listeler. Listeleme sınırının
    /// ötesindeki öğe için grup satırı seçilir.
    /// Selects an item, opens the folders above it and lists it from the group if need be. For an
    /// item beyond the listing limit the group row is selected.
    public func reveal(_ node: NodeID) {
        let row = open(downTo: node)
        select(row)
        requestScroll(to: row)
    }

    /// Grafikte bir gruba tıklamak: klasör açılır ve seçili kalır, liste gruptaki en büyük
    /// öğeye kaydırır.
    /// A click on a group of a chart: the folder opens and stays selected, and the list scrolls
    /// to the largest item of the group.
    public func openGroup(in folder: NodeID, largest: NodeID) {
        _ = open(downTo: folder)
        setExpanded(folder, true)
        select(.item(folder))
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
        if ranks[folder] == nil {
            let everything = FolderGrouping(of: folder, in: tree, pages: .max)
            ranks[folder] = Dictionary(
                uniqueKeysWithValues: everything.items.enumerated().map { ($1.node, $0) })
        }
        guard let index = ranks[folder]?[node] else {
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

    /// Kapanan klasörün içinde kalan seçim bırakılır: görünmeyen bir öğe taşınmak üzere seçili
    /// kalmamalıdır. Görünür seçim kalmazsa klasörün kendisi seçilir.
    ///
    /// What was selected inside a closed folder is dropped: an item out of sight must not stay
    /// selected to be moved. If nothing visible is left, the folder itself is selected.
    private func dropHiddenSelection(under folder: NodeID) {
        let hidden = selectedRows.filter { isInside($0, folder) }
        guard !hidden.isEmpty else {
            return
        }
        let visible = selectedRows.subtracting(hidden)
        if visible.isEmpty {
            select(.item(folder))
        } else if hidden.contains(selection) {
            let lead = visible.contains(.item(folder)) ? .item(folder) : visible.min(by: inOrder)!
            select(Array(visible), lead: lead)
        } else {
            selectedRows = visible
        }
    }

    private func inOrder(_ first: RowID, _ second: RowID) -> Bool {
        func key(_ row: RowID) -> (UInt64, Int) {
            switch row {
            case .item(let node): (tree.identity(of: node).inode, 0)
            case .group(let folder): (tree.identity(of: folder).inode, 1)
            }
        }
        return key(first) < key(second)
    }

    // MARK: Taşıma / Moving

    /// Seçili öğeler, grup satırları hariç / The selected items, without group rows
    public var selectedItems: [NodeID] {
        selectedRows.compactMap { row in
            if case .item(let node) = row { node } else { nil }
        }
        // Büyükten küçüğe, onay penceresindeki sırayla
        // Largest first, the order of the confirmation
        .sorted { first, second in
            let sizes = (tree.sizes(of: first).allocated, tree.sizes(of: second).allocated)
            return sizes.0 != sizes.1
                ? sizes.0 > sizes.1 : tree.path(of: first) < tree.path(of: second)
        }
    }

    /// Seçim için taşıma komutunun ağaçtan bilinen kapalı olma nedeni
    /// Why the command is off for the selection, as far as the tree tells
    public var selectionRefusal: TrashRefusal? {
        if let viewRefusal {
            return viewRefusal
        }
        var refusals: [TrashRefusal] = []
        for row in selectedRows {
            guard case .item(let node) = row else {
                refusals.append(.groupRow)
                continue
            }
            if let refusal = itemRefusal(node) {
                refusals.append(refusal)
            }
        }
        // Hangi satırın önce geldiğine bağlı olmasın / Not to depend on which row comes first
        let order: [TrashRefusal] = [.scannedLocation, .groupRow, .mountPoint, .otherSystemData]
        // Liste ayrıntı panelinin yerindeyken neyin seçili olduğu yazmaz: taşınmaz. Kalıcı bir
        // neden varsa o söylenir.
        // With the list in place of the detail panel, what is selected is not written: no move. A
        // lasting reason is told first.
        return order.first(where: refusals.contains)
            ?? (isUnreadListShown ? .unreadListShown : nil)
    }

    private var viewRefusal: TrashRefusal? {
        switch viewOnly {
        case .format(let name): .viewOnlyFormat(name)
        case .readOnly: .readOnlyDisk
        case nil: nil
        }
    }

    /// Tek bir öğenin ağaçtan bilinen reddi / What the tree alone refuses a single item for
    private func itemRefusal(_ node: NodeID) -> TrashRefusal? {
        if node == tree.root {
            .scannedLocation
        } else if isOtherSystemData(node) {
            .otherSystemData
        } else if tree.flags(of: node).contains(.mountPoint) {
            .mountPoint
        } else {
            nil
        }
    }

    /// Grafikte işaretli olan şeyin reddi. Grup ve ortadaki düğüm hiçbir zaman taşınmaz; eski bir
    /// ağaçtan kalan hedef de.
    ///
    /// Why what is marked in a chart cannot be moved. A group and the centre node never are, nor a
    /// target left from an earlier tree.
    public func refusal(of target: ChartTarget) -> TrashRefusal? {
        if let viewRefusal {
            return viewRefusal
        }
        guard isCurrent(target) else {
            return .notAvailable
        }
        if target.isOutOfSight {
            return .markOutOfSight
        }
        guard case .item(let node) = target.content else {
            return .groupRow
        }
        if let refusal = itemRefusal(node) {
            return refusal
        }
        if target.isCentre {
            return .chartCentre
        }
        return isUnreadListShown ? .unreadListShown : nil
    }

    /// Menü komutu ve ⌘⌫ neyi taşırdı: grafikte işaretli olan varsa onu, yoksa seçimi
    /// What the menu command and ⌘⌫ would move: what a chart marks, or else the selection
    public var commandRefusal: TrashRefusal? {
        if let chartTarget {
            refusal(of: chartTarget)
        } else {
            selectionRefusal
        }
    }

    /// Hedef bu modelin şimdiki ağacından mı okundu
    /// Whether the target was read from the tree this model has now
    private func isCurrent(_ target: ChartTarget) -> Bool {
        target.model == serial && target.treeRevision == treeRevision
    }

    public func aimChart(_ target: ChartTarget?) {
        if chartTarget != target {
            chartTarget = target
        }
    }

    // MARK: Menüden istekler / Requests from the menus

    public func focusList() {
        listFocusRequest += 1
    }

    /// "Finder'da Göster" neyi gösterir: grafikte işaretli olanı, yoksa seçimi. Grubun klasörü
    /// gösterilir.
    ///
    /// What "Show in Finder" shows: what a chart marks, or else the selection. A group shows its
    /// folder.
    public var finderNode: NodeID {
        if let chartTarget, !chartTarget.isOutOfSight, isCurrent(chartTarget) {
            return switch chartTarget.content {
            case .item(let node): node
            case .group(let folder, _): folder
            }
        }
        return switch selection {
        case .item(let node): node
        case .group(let folder): folder
        }
    }

    public func showInFinder() {
        finderRequest = FinderRequest(node: finderNode, number: (finderRequest?.number ?? 0) + 1)
    }

    public func changePanel(_ change: PanelChange) {
        panelRequest = PanelRequest(change: change, number: (panelRequest?.number ?? 0) + 1)
    }

    private func isOtherSystemData(_ node: NodeID) -> Bool {
        var current: NodeID? = node
        while let folder = current {
            if tree.flags(of: folder).contains(.otherSystemData) {
                return true
            }
            current = tree.parent(of: folder)
        }
        return false
    }

    /// Birden çok satır seçiliyse sayıları ve toplam boyutları; iç içe olan bir kez sayılır
    /// With several rows selected, how many and their total size; what is nested counts once
    public var multipleSelection: SelectionSummary? {
        guard selectedRows.count > 1 else {
            return nil
        }
        let folders = Set(selectedItems)
        var size: UInt64 = 0
        var isLowerBound = false
        for row in selectedRows {
            let node: NodeID
            let bytes: UInt64
            let isPartial: Bool
            switch row {
            case .item(let item):
                node = item
                bytes = tree.sizes(of: item).allocated
                isPartial = tree.flags(of: item).contains(.sizeIsLowerBound)
            case .group(let folder):
                if folders.contains(folder) {
                    continue
                }
                node = folder
                bytes = grouping(of: folder).group?.size ?? 0
                isPartial = isGroupPartial(in: folder)
            }
            if tree.isEnclosed(node, in: folders) {
                continue
            }
            let (sum, overflow) = size.addingReportingOverflow(bytes)
            size = overflow ? .max : sum
            isLowerBound = isLowerBound || isPartial
        }
        return SelectionSummary(count: selectedRows.count, size: size, isLowerBound: isLowerBound)
    }

    /// Onay ve sonuç pencerelerinin gösterdiği öğe / The item as the sheets show it
    func trashItem(_ node: NodeID) -> TrashItem {
        var location: [String] = []
        var current = node
        while let parent = tree.parent(of: current) {
            location.append(name(of: parent))
            current = parent
        }
        let flags = tree.flags(of: node)
        let size = tree.sizes(of: node).allocated
        return TrashItem(
            node: node, name: name(of: node), location: location.reversed(),
            path: tree.path(of: node), size: size,
            isLowerBound: flags.contains(.sizeIsLowerBound),
            isSizeUnknown: isSizeUnknown(flags: flags, size: size))
    }

    /// Taşınanlar çıkmış ağaç ve ondan hesaplananlar
    /// The tree without what was moved, and what is worked out from it
    struct Removal: Sendable {
        fileprivate let nodes: [NodeID]
        fileprivate let tree: any RemovableTree
        fileprivate let unread: UnreadFolders
    }

    /// Ağacı ana iş parçacığının dışında hazırlar: büyük bir klasörde uzun sürebilir
    /// Makes the tree off the main thread: with a large folder it can take a while
    nonisolated static func removal(of nodes: [NodeID], from tree: any TreeReading) -> Removal? {
        guard !nodes.isEmpty, let removable = tree as? any RemovableTree else {
            return nil
        }
        let after = removable.removing(nodes)
        return Removal(
            nodes: nodes, tree: after, unread: UnreadFolders(in: after))
    }

    /// Taşınanları ağaçtan çıkarır. Toplamlar ve seçim izler; disk rakamları taramanınki kalır.
    /// Takes what was moved out of the tree. Totals and selection follow; the disk figures stay
    /// those of the scan.
    func apply(_ removal: Removal) {
        guard let removable = tree as? any RemovableTree else {
            return
        }
        let asked = Set(removal.nodes)
        let tops = asked.filter { removable.contains($0) && !tree.isEnclosed($0, in: asked) }
        for node in tops where node != tree.root {
            movedCount += 1
            // Klasörle birlikte giden, önceden taşınmış öğe yeniden sayılmaz
            // What was moved before and lies inside this folder is not counted again
            movedTops = movedTops.filter { !scanned.isEnclosed($0, in: [node]) }
            movedTops.insert(node)
            movedSizeIsLowerBound =
                movedSizeIsLowerBound || tree.flags(of: node).contains(.sizeIsLowerBound)
        }
        let after = removal.tree
        // Taranan boyutlar toplanır: sabit bağların ve kopyaların ortak verisi orada tek bir adda
        // durur, adlar hangi sırayla taşınırsa taşınsın bir kez sayılır
        // The sizes as scanned are added up: there the data shared by hard links and copies sits
        // at one name, so it counts once in whatever order the names are moved
        movedSize = movedTops.reduce(0) { total, node in
            let (sum, overflow) = total.addingReportingOverflow(scanned.sizes(of: node).allocated)
            return overflow ? .max : sum
        }
        // Seçim gittiyse ilk duran üst klasöre çıkar; ağaç değişmeden bulunur
        // A selection that went moves up to the first folder that stays
        var lead = selection
        if case .item(let node) = lead, !after.contains(node) {
            var current = node
            while !after.contains(current), let parent = tree.parent(of: current) {
                current = parent
            }
            lead = .item(current)
        }
        tree = after
        groupings = [:]
        partialGroups = [:]
        expandability = [:]
        expanded = expanded.filter { after.contains($0) && ($0 == after.root || isExpandable($0)) }
        pages = pages.filter { after.contains($0.key) }
        func stays(_ row: RowID) -> Bool {
            switch row {
            case .item(let node): after.contains(node)
            case .group(let folder): after.contains(folder) && grouping(of: folder).group != nil
            }
        }
        if !stays(lead), case .group(let folder) = lead {
            lead = .item(after.contains(folder) ? folder : after.root)
        }
        // Gruba düşüp görünmez olan satır seçili kalmaz; panelin izlediği satır grup satırına
        // geçer
        // A row that fell into the group and is not seen does not stay selected; the one the
        // panel follows passes to the group row
        func isListed(_ row: RowID) -> Bool {
            guard case .item(let node) = row, let parent = after.parent(of: node) else {
                return true
            }
            return self.rows(of: parent).contains(row)
        }
        if case .item(let node) = lead, let parent = after.parent(of: node), !isListed(lead) {
            lead = grouping(of: parent).group != nil ? .group(folder: parent) : .item(parent)
        }
        let rows = selectedRows.filter { stays($0) && isListed($0) }
        // Seçili satırlardan biri gittiyse seçim tek satıra iner
        // With a selected row gone, the selection becomes a single row
        if rows.count == selectedRows.count, rows.contains(lead) {
            select(Array(rows), lead: lead)
        } else {
            select(lead)
        }
        // Okunamayanlar ve sıralar eski ağaca aittir; liste, içindeki seçimle birlikte kapanır
        // The unread folders and the ranks belong to the old tree; the list closes, and with it
        // what was chosen in it
        unread = removal.unread
        ranks = [:]
        isUnreadListShown = false
        chartTarget = nil
        revision += 1
        treeRevision += 1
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
}
