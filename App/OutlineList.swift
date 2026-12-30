import AppKit
import BrowseCore
import ScanCore
import SwiftUI

/// Boyuta göre sıralı, klasörleri yerinde açılan liste. `NSOutlineView`, çünkü seçimin kendi
/// çizimi, ok tuşları ve yüz binlerce öğelik klasörler gerekir.
///
/// The list, largest first, with folders that open in place. An `NSOutlineView`, for its own
/// drawing of the selection, the arrow keys and folders of hundreds of thousands of items.
struct OutlineList: NSViewRepresentable {
    let browser: BrowserModel
    let reveal: (NodeID) -> Void
    var trash = TrashCommand()

    func makeCoordinator() -> OutlineCoordinator {
        let coordinator = OutlineCoordinator(browser: browser, reveal: reveal)
        coordinator.trash = trash
        return coordinator
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeView()
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.reveal = reveal
        context.coordinator.trash = trash
        // Okunan her özellik değişince SwiftUI burayı yeniden çağırır
        // Every property read here makes SwiftUI call this again when it changes
        context.coordinator.sync(
            revision: browser.revision, selection: browser.selection,
            scroll: browser.scrollRequest)
        context.coordinator.takeFocus(request: browser.listFocusRequest)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: OutlineCoordinator) {
        coordinator.clear()
    }
}

/// `NSOutlineView` kimliği nesneden alır / `NSOutlineView` takes identity from the object
final class OutlineItem: NSObject {
    let id: RowID

    init(_ id: RowID) {
        self.id = id
    }
}

final class ListOutlineView: NSOutlineView {
    var onLeft: () -> Void = {}
    var onRight: () -> Void = {}
    var onReturn: () -> Void = {}
    /// Sağ tıklanan satırın menüsü / The menu of a right-clicked row
    var menuForRow: (Int) -> NSMenu? = { _ in nil }
    /// Tıklamayı kendisi karşıladıysa `true` / `true` if it took the click itself
    var onClick: (_ row: Int, _ clickCount: Int) -> Bool = { _, _ in false }
    var onNewClick: () -> Void = {}
    var isAfterGroupClick: () -> Bool = { false }
    private var newClickTime: TimeInterval = 0
    /// Klavye odağı çerçevesi; yalnızca odak klavyeyle geldiyse ya da klavye kullanılıyorsa
    /// The frame of the keyboard focus; only while the focus came by keyboard or is used by it
    let focusFrame = FocusFrameView()
    var showsKeyboardFocus: Bool { !focusFrame.isHidden }

    override func becomeFirstResponder() -> Bool {
        let taken = super.becomeFirstResponder()
        if taken, NSApp.currentEvent?.type == .keyDown {
            focusFrame.isHidden = false
        }
        return taken
    }

    override func resignFirstResponder() -> Bool {
        focusFrame.isHidden = true
        return super.resignFirstResponder()
    }

    /// Grup satırındaki tıklamadan hemen sonraki tıklama, altına kayan açma okuna ya da düğmeye
    /// gitmez. Her yeni tıklama, açma okundaki de, buradan geçer.
    ///
    /// The click right after one on a group row does not reach an arrow or a button that moved
    /// under it. Every new click passes here, one on an arrow too.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, let event = NSApp.currentEvent, event.type == .leftMouseDown else {
            return hit
        }
        if event.clickCount <= 1 {
            // Aynı tıklama için yeniden sorulabilir; bir kez sayılır
            // It can be asked again for the same click; counted once
            if event.timestamp != newClickTime {
                newClickTime = event.timestamp
                onNewClick()
            }
        } else if isAfterGroupClick() {
            return self
        }
        return hit
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        return clicked < 0 ? nil : menuForRow(clicked)
    }

    override func keyDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else {
            return super.keyDown(with: event)
        }
        focusFrame.isHidden = false
        switch event.specialKey {
        // Tablo Sekme'yi kendisi yutar; odak sıradaki görünüme buradan geçer
        // The table swallows Tab itself; the focus moves on to the next view from here
        case .tab? where !event.modifierFlags.contains(.shift): window?.selectNextKeyView(self)
        case .tab?, .backTab?: window?.selectPreviousKeyView(self)
        case .leftArrow?: onLeft()
        case .rightArrow?: onRight()
        case .carriageReturn?, .enter?, .newline?: onReturn()
        default: super.keyDown(with: event)
        }
    }

    /// Seçenek tuşuyla "hepsini aç" milyonlarca satır açabilir; yalnızca tek düzey açılır
    /// "Expand all" with the Option key could open millions of rows; one level only
    override func expandItem(_ item: Any?, expandChildren: Bool) {
        super.expandItem(item, expandChildren: false)
    }

    /// Açma oku seçili satırın kenarına değmesin / Keeps the arrow clear of the selection's edge
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        let frame = super.frameOfOutlineCell(atRow: row)
        return frame.isEmpty ? frame : frame.offsetBy(dx: ListRowView.edgeWidth + 2, dy: 0)
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        if column == 0 {
            frame.origin.x += ListRowView.edgeWidth + 2
            frame.size.width -= ListRowView.edgeWidth + 2
        }
        return frame
    }

    /// Boş alana tıklamak seçimi kaldırmaz / A click on empty space keeps the selection
    override func mouseDown(with event: NSEvent) {
        focusFrame.isHidden = true
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        // Denetim, komut ve üst karakterli tıklamalar tabloya kalır
        // Clicks with Control, Command or Shift are left to the table
        let isPlain = event.modifierFlags.intersection([.control, .command, .shift]).isEmpty
        if clicked < 0 || (isPlain && onClick(clicked, event.clickCount)) {
            window?.makeFirstResponder(self)
            return
        }
        super.mouseDown(with: event)
    }
}

/// Odağı olan görünümün çevresindeki çerçeve / The frame around the view that has the focus
private final class ListScrollView: NSScrollView {
    private var frameOnTop: NSView?

    func add(_ view: NSView) {
        frameOnTop = view
        addSubview(view)
        view.frame = bounds
    }

    // Kaydırma görünümü eklenen görünümü kendisi boyutlandırmaz
    // A scroll view does not resize a view added to it
    override func tile() {
        super.tile()
        frameOnTop?.frame = bounds
    }
}

final class FocusFrameView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.keyboardFocusIndicatorColor.withAlphaComponent(1).setStroke()
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        path.lineWidth = 2
        path.stroke()
    }
}

/// Saydam olmayan başlık: kaydırılan satırlar ardından görünmez
/// A header that is not see-through: rows scrolled under it do not show
final class ListHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        Palette.background.nsColor.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }
}

@MainActor
final class OutlineCoordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private static let nameColumn = NSUserInterfaceItemIdentifier("name")
    private static let barColumn = NSUserInterfaceItemIdentifier("share")
    private static let sizeColumn = NSUserInterfaceItemIdentifier("size")

    private let browser: BrowserModel
    var reveal: (NodeID) -> Void
    var trash = TrashCommand()
    let outline = ListOutlineView()

    private var items: [RowID: OutlineItem] = [:]
    /// Tabloya verilmiş satırlar; yeniden yüklenene dek değişmez
    /// The rows handed to the table; unchanged until reloaded
    private var children: [NodeID: [OutlineItem]] = [:]
    private var pages: [NodeID: Int] = [:]
    private var expanded: Set<NodeID> = []
    private var highlighted: Set<NodeID> = []
    private var scrolled = 0
    private var focusRequest = 0
    private var treeRevision = 0
    /// Tabloya en son verilen öncü satır; değişince ona kaydırılır
    /// The lead row last given to the table; it is scrolled to when it changes
    private var syncedLead: RowID?
    /// Son tıklama bir grup satırındaydı / The last click was on a group row
    private var clickedGroup = false
    /// Modelden tabloya aktarırken tablonun bildirimleri geri gönderilmez
    /// While the model is applied to the table, its notifications are not sent back
    private var isApplying = false

    init(browser: BrowserModel, reveal: @escaping (NodeID) -> Void) {
        self.browser = browser
        self.reveal = reveal
    }

    func makeView() -> NSScrollView {
        // Ad sütunu en dar haliyle başlar ve yalnızca büyür; dar pencerede Boyut taşmaz
        // The name column starts at its narrowest and only grows; Size stays in a narrow window
        column(Self.nameColumn, String(localized: "Name"), width: 140, minimum: 140)
        column(Self.barColumn, String(localized: "Share of parent"), width: 100, minimum: 100)
        column(Self.sizeColumn, String(localized: "Size"), width: 128, minimum: 128)
        outline.tableColumns[2].headerCell.alignment = .right
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.allowsColumnReordering = false
        outline.allowsColumnResizing = false
        outline.allowsMultipleSelection = true
        outline.style = .plain
        outline.rowSizeStyle = .custom
        outline.rowHeight = 32
        outline.intercellSpacing = NSSize(width: 4, height: 0)
        outline.indentationPerLevel = 16
        outline.backgroundColor = Palette.background.nsColor
        outline.autoresizesOutlineColumn = false
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.onClick = { [weak self] row, clickCount in
            self?.click(row: row, clickCount: clickCount) ?? false
        }
        outline.onNewClick = { [weak self] in self?.clickedGroup = false }
        outline.isAfterGroupClick = { [weak self] in self?.clickedGroup ?? false }
        outline.doubleAction = #selector(doubleClicked)
        outline.onLeft = { [weak self] in self?.browser.moveLeft() }
        outline.onRight = { [weak self] in self?.browser.moveRight() }
        outline.onReturn = { [weak self] in self?.returnPressed() }
        outline.menuForRow = { [weak self] row in self?.menu(for: row) }
        outline.setAccessibilityLabel(String(localized: "Contents by size"))
        if let header = outline.headerView {
            outline.headerView = ListHeaderView(frame: header.frame)
        }
        DisplayOptions.observe(self, #selector(displayOptionsChanged))

        let scroll = ListScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = Palette.background.nsColor
        scroll.add(outline.focusFrame)

        isApplying = true
        outline.reloadData()
        // Tablo satırları tembel okur; kök yüklenmeden açılamaz ve seçilemez
        // The table loads its rows lazily; the root cannot be opened or selected before that
        _ = outline.item(atRow: 0)
        isApplying = false
        // Eski bir kaydırma isteği yeni kurulan listede yinelenmez
        // An old scroll request is not replayed in a list that is set up anew
        scrolled = browser.scrollRequest?.number ?? 0
        treeRevision = browser.treeRevision
        focusRequest = browser.listFocusRequest
        sync(revision: browser.revision, selection: browser.selection, scroll: nil)
        DispatchQueue.main.async { [outline] in
            outline.window?.makeFirstResponder(outline)
        }
        return scroll
    }

    private func column(
        _ identifier: NSUserInterfaceItemIdentifier, _ title: String, width: CGFloat,
        minimum: CGFloat
    ) {
        let column = NSTableColumn(identifier: identifier)
        column.title = title
        column.width = width
        column.minWidth = minimum
        column.resizingMask =
            identifier == Self.nameColumn ? .autoresizingMask : []
        outline.addTableColumn(column)
    }

    func clear() {
        outline.dataSource = nil
        outline.delegate = nil
        outline.target = nil
        items = [:]
        children = [:]
    }

    /// Komut ya da kapanan bir panel odağı listeye geri istediğinde
    /// When a command or a closed panel asks for the focus to be back in the list
    func takeFocus(request: Int) {
        guard request != focusRequest else {
            return
        }
        focusRequest = request
        DispatchQueue.main.async { [outline] in
            outline.window?.makeFirstResponder(outline)
        }
    }

    @objc private func displayOptionsChanged() {
        outline.enumerateAvailableRowViews { view, _ in
            (view.view(atColumn: 1) as? BarCellView)?.bar.needsDisplay = true
        }
    }

    // MARK: Modelden tabloya / From the model to the table

    func sync(revision: Int, selection: RowID, scroll: BrowserModel.ScrollRequest?) {
        isApplying = true
        defer { isApplying = false }

        let selected = browser.selectedRows
        // Ağaç değiştiyse liste baştan kurulur ve kaydırıldığı yerde kalır
        // With a changed tree the list is built anew and stays where it was scrolled to
        var origin: NSPoint?
        if treeRevision != browser.treeRevision {
            treeRevision = browser.treeRevision
            origin = outline.enclosingScrollView?.contentView.bounds.origin
            rebuild()
        }
        // Sayfası değişen klasörler yeniden yüklenir / Folders with new pages are reloaded
        for (folder, count) in pages where browser.pageCount(of: folder) != count {
            pages[folder] = nil
            children[folder] = nil
            if let item = items[.item(folder)] {
                outline.reloadItem(item, reloadChildren: true)
            }
        }
        // Üstten alta: bir klasör ancak üstü açıkken açılabilir
        // From the top down: a folder can only be opened once the one above it is open
        for folder in browser.expanded.sorted(by: { depth($0) < depth($1) }) {
            if let item = items[.item(folder)], !outline.isItemExpanded(item) {
                outline.expandItem(item)
            }
        }
        for folder in expanded.subtracting(browser.expanded) {
            if let item = items[.item(folder)], outline.isItemExpanded(item) {
                outline.collapseItem(item)
            }
        }
        expanded = browser.expanded

        let wanted = IndexSet(
            selected.compactMap { items[$0].map { outline.row(forItem: $0) } }.filter { $0 >= 0 })
        if !wanted.isEmpty, wanted != outline.selectedRowIndexes {
            outline.selectRowIndexes(wanted, byExtendingSelection: false)
        }
        if let item = items[selection] {
            let row = outline.row(forItem: item)
            if row >= 0, selection != syncedLead, origin == nil {
                outline.scrollRowToVisible(row)
            }
            if row >= 0 {
                syncedLead = selection
            }
        }
        if let scroll, scroll.number != scrolled, let item = items[scroll.row] {
            scrolled = scroll.number
            let row = outline.row(forItem: item)
            if row >= 0 {
                outline.scrollRowToVisible(row)
            }
        }
        if let origin {
            restore(origin)
        }
        refreshHighlight()
    }

    private func rebuild() {
        // Tablo öğeleri tutmaz; yeniden yüklenene dek eskiler yaşamalı
        // The table does not retain its items; the old ones must live until it has reloaded
        let old = items
        defer { withExtendedLifetime(old) {} }
        items = [:]
        children = [:]
        pages = [:]
        expanded = []
        highlighted = browser.highlighted
        outline.reloadData()
        _ = outline.item(atRow: 0)
    }

    private func restore(_ origin: NSPoint) {
        guard let clip = outline.enclosingScrollView?.contentView else {
            return
        }
        outline.tile()
        let kept = clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size))
        clip.scroll(to: kept.origin)
        outline.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Mavi çubuklar seçime bağlıdır / The blue bars depend on the selection
    private func refreshHighlight() {
        let next = browser.highlighted
        guard next != highlighted else {
            return
        }
        highlighted = next
        outline.enumerateAvailableRowViews { view, row in
            guard let item = outline.item(atRow: row) as? OutlineItem else {
                return
            }
            let listRow = browser.row(item.id)
            if let cell = view.view(atColumn: 1) as? BarCellView {
                configure(cell, listRow)
            }
            // "En büyük" sözü de taşınır / The word "largest" moves along
            (view.view(atColumn: 0) as? NameCellView)?.speak(spoken(listRow))
        }
    }

    private func depth(_ node: NodeID) -> Int {
        var depth = 0
        var current = node
        while let parent = browser.tree.parent(of: current) {
            depth += 1
            current = parent
        }
        return depth
    }

    private func item(_ id: RowID) -> OutlineItem {
        if let item = items[id] {
            return item
        }
        let item = OutlineItem(id)
        items[id] = item
        return item
    }

    private func rows(of folder: NodeID) -> [OutlineItem] {
        if let rows = children[folder] {
            return rows
        }
        let rows = browser.rows(of: folder).map(item)
        children[folder] = rows
        pages[folder] = browser.pageCount(of: folder)
        return rows
    }

    // MARK: Kullanıcıdan modele / From the user to the model

    private var selectedID: RowID? {
        (outline.item(atRow: outline.selectedRow) as? OutlineItem)?.id
    }

    private func returnPressed() {
        if case .revealInFinder(let folder) = browser.activate(browser.selection) {
            reveal(folder)
        }
    }

    // MARK: VoiceOver eylemleri / VoiceOver actions

    /// Grup satırına basmak Return gibidir: daha fazlasını listeler ya da Finder'da gösterir
    /// A press on a group row is as Return: it lists more, or shows the folder in Finder
    private func press(_ id: RowID) -> Bool {
        guard case .group = id, isInModel(id) else {
            return false
        }
        if case .revealInFinder(let folder) = browser.activate(id) {
            reveal(folder)
        }
        return true
    }

    /// Satırın eylemleri; kök ve grup satırında taşıma yoktur
    /// The actions of a row; the root and a group row offer no move
    private func actions(for id: RowID) -> [NSAccessibilityCustomAction] {
        guard case .item(let node) = id else {
            return [
                NSAccessibilityCustomAction(
                    name: browser.row(id).canShowMore
                        ? String(localized: "List More") : String(localized: "Show in Finder")
                ) { [weak self] in
                    MainActor.assumeIsolated { self?.press(id) ?? false }
                }
            ]
        }
        var actions = [
            NSAccessibilityCustomAction(name: String(localized: "Show in Finder")) { [weak self] in
                MainActor.assumeIsolated {
                    self?.reveal(node)
                    return self != nil
                }
            }
        ]
        if node != browser.tree.root {
            actions.append(
                NSAccessibilityCustomAction(name: String(localized: "Move to Trash…")) {
                    [weak self] in
                    MainActor.assumeIsolated { self?.move(id) ?? false }
                })
        }
        return actions
    }

    /// Sağ tık gibi: seçimin dışındaki satır önce tek seçim olur. Kapalıysa nedeni söylenir.
    /// As a right click: a row outside the selection is selected first. If the command is off,
    /// the reason is said.
    private func move(_ id: RowID) -> Bool {
        guard isInModel(id), let item = items[id], case let row = outline.row(forItem: item),
            row >= 0
        else {
            return false
        }
        selectIfOutside(id, at: row)
        if let refusal = trash.refusal() {
            if let phrase = refusal.phrase {
                Announcer.say(Texts.phrase(phrase))
            }
            return false
        }
        trash.ask()
        return true
    }

    private func selectIfOutside(_ id: RowID, at row: Int) {
        if !browser.selectedRows.contains(id) {
            outline.selectRowIndexes([row], byExtendingSelection: false)
            browser.select(id)
        }
    }

    // MARK: Bağlam menüsü / Context menu

    /// Seçimin dışındaki bir satıra sağ tıklamak önce onu seçer
    /// A right click on a row outside the selection selects it first
    func menu(for row: Int) -> NSMenu? {
        guard let item = outline.item(atRow: row) as? OutlineItem, isInModel(item.id) else {
            return nil
        }
        selectIfOutside(item.id, at: row)
        let menu = NSMenu()
        menu.autoenablesItems = false
        if browser.selectedRows.count == 1, case .item = item.id {
            let finder = NSMenuItem(
                title: String(localized: "Show in Finder"), action: #selector(showSelection),
                keyEquivalent: "")
            finder.target = self
            menu.addItem(finder)
        }
        let move = NSMenuItem(
            title: String(localized: "Move to Trash…"), action: #selector(moveToTrash),
            keyEquivalent: "\u{8}")
        move.keyEquivalentModifierMask = .command
        move.target = self
        let refusal = trash.refusal()
        move.isEnabled = refusal == nil
        move.subtitle = refusal?.phrase.map(Texts.phrase)
        menu.addItem(move)
        return menu
    }

    @objc private func showSelection() {
        if case .item(let node) = browser.selection {
            reveal(node)
        }
    }

    @objc private func moveToTrash() {
        trash.ask()
    }

    /// Grup satırının her tıklaması 100 öğe daha getirir, hızlı art arda olanlar da. İlk
    /// tıklama satırı kaydırır; aynı yere gelen ikincisi altına giren klasörü açmaz.
    ///
    /// Every click on a group row lists 100 more, also in quick succession. The first click moves
    /// the row; a second one in the same place does not open the folder that moved under it.
    private func click(row: Int, clickCount: Int) -> Bool {
        guard let item = outline.item(atRow: row) as? OutlineItem,
            case .group(let folder) = item.id
        else {
            return clickedGroup && clickCount > 1
        }
        clickedGroup = true
        guard isInModel(item.id) else {
            return true
        }
        // Satır yerindeyken seçilir; yoksa liste onu izleyip yeni gelenleri geçer
        // Selected where it is; otherwise the list follows it past what was just listed
        outline.selectRowIndexes([row], byExtendingSelection: false)
        browser.select(item.id)
        browser.showMore(in: folder)
        return true
    }

    /// Tablo modelin gerisinde olabilir: tükenmiş grubun satırı seçilmez
    /// The table can be behind the model: the row of a used-up group is not selected
    private func isInModel(_ id: RowID) -> Bool {
        guard case .group(let folder) = id else {
            return true
        }
        return browser.grouping(of: folder).group != nil
    }

    @objc private func doubleClicked() {
        guard let item = outline.item(atRow: outline.clickedRow) as? OutlineItem,
            case .item(let node) = item.id, browser.isExpandable(node)
        else {
            return
        }
        browser.setExpanded(node, !browser.expanded.contains(node))
    }

    /// Komut tuşuyla tıklamak seçimi kaldırmaz: panel ve tuşlar hep bir satıra bağlıdır
    /// A Command-click does not deselect: the panel and the keys always belong to a row
    func outlineView(
        _ outlineView: NSOutlineView,
        selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet
    ) -> IndexSet {
        proposedSelectionIndexes.isEmpty
            ? outlineView.selectedRowIndexes : proposedSelectionIndexes
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplying else {
            return
        }
        let rows = outline.selectedRowIndexes.compactMap {
            (outline.item(atRow: $0) as? OutlineItem)?.id
        }.filter(isInModel)
        // Son seçilen öncüdür; kaldırıldıysa eskisi, o da yoksa ilki
        // The row selected last leads; if one was taken out, the old lead, else the first
        let last = selectedID.flatMap { rows.contains($0) ? $0 : nil }
        guard let lead = last ?? (rows.contains(browser.selection) ? browser.selection : rows.first)
        else {
            return
        }
        syncedLead = lead
        browser.select(rows, lead: lead)
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        userChanged(notification, isExpanded: true)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        userChanged(notification, isExpanded: false)
    }

    private func userChanged(_ notification: Notification, isExpanded: Bool) {
        guard !isApplying,
            let item = notification.userInfo?["NSObject"] as? OutlineItem,
            case .item(let folder) = item.id
        else {
            return
        }
        if isExpanded {
            expanded.insert(folder)
        } else {
            expanded.remove(folder)
        }
        browser.setExpanded(folder, isExpanded)
    }

    // MARK: NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? OutlineItem else {
            return 1
        }
        guard case .item(let node) = item.id, browser.isExpandable(node) else {
            return 0
        }
        return rows(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item = item as? OutlineItem, case .item(let node) = item.id else {
            return self.item(.item(browser.tree.root))
        }
        return rows(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = item as? OutlineItem, case .item(let node) = item.id else {
            return false
        }
        return browser.isExpandable(node)
    }

    // MARK: NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let view = ListRowView()
        if let id = (item as? OutlineItem)?.id {
            view.onPress = { [weak self] in self?.press(id) ?? false }
            view.setAccessibilityCustomActions(actions(for: id))
        }
        return view
    }

    func outlineView(
        _ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any
    ) -> NSView? {
        guard let item = item as? OutlineItem, let identifier = tableColumn?.identifier else {
            return nil
        }
        let row = browser.row(item.id)
        let reused = outlineView.makeView(withIdentifier: identifier, owner: self)
        switch identifier {
        case Self.nameColumn:
            let cell = reused as? NameCellView ?? NameCellView(identifier: identifier)
            var folder: NodeID?
            if case .group(let parent) = item.id {
                folder = parent
            }
            cell.show(
                row, isRoot: item.id == .item(browser.tree.root), spoken: spoken(row)
            ) { [weak self] in
                if let folder {
                    self?.reveal(folder)
                }
            }
            let id = item.id
            cell.offer(actions(for: id)) { [weak self] in self?.press(id) ?? false }
            return cell
        case Self.barColumn:
            let cell = reused as? BarCellView ?? BarCellView(identifier: identifier)
            configure(cell, row)
            return cell
        default:
            let cell = reused as? SizeCellView ?? SizeCellView(identifier: identifier)
            cell.show(
                Texts.size(
                    row.size, isLowerBound: row.isLowerBound, isUnknown: row.isSizeUnknown))
            return cell
        }
    }

    private func configure(_ cell: BarCellView, _ row: ListRow) {
        let bar = cell.bar
        bar.share = row.share
        if case .item(let node) = row.id, highlighted.contains(node) {
            bar.tone = Palette.largest
        } else {
            bar.tone = row.groupCount > 0 ? Palette.group : Palette.item
        }
        bar.pattern = UnreadPattern(row.states)
        bar.isDotted = row.states.contains(.mayShareBlocks)
        bar.fillsTrack = bar.pattern != nil && row.isSizeUnknown
        bar.needsDisplay = true
    }

    /// VoiceOver'ın okuduğu: ad, boyut, üst klasördeki pay ve durum. Düzeyi ve klasörün açık mı
    /// olduğunu `NSOutlineView` kendisi bildirir.
    /// What VoiceOver reads: name, size, share of the parent and state. The level and whether a
    /// folder is open are reported by `NSOutlineView` itself.
    private func spoken(_ row: ListRow) -> String {
        var parts: [String] = []
        if row.groupCount > 0 {
            parts.append(Texts.smallerItems(row.groupCount))
        } else if row.states.contains(.otherSystemData) {
            parts.append(Texts.keyed(ItemState.otherSystemData.shortKey))
        } else {
            parts.append(row.name)
        }
        parts.append(
            Texts.size(row.size, isLowerBound: row.isLowerBound, isUnknown: row.isSizeUnknown))
        if row.id != .item(browser.tree.root), !row.isSizeUnknown {
            parts.append(String(localized: "\(Texts.percent(row.share)) of the parent folder"))
        }
        if case .item(let node) = row.id, highlighted.contains(node) {
            parts.append(String(localized: "largest"))
        }
        parts += row.states.filter { $0 != .otherSystemData }.map { Texts.keyed($0.shortKey) }
        if row.groupCount > 0 {
            parts.append(
                row.canShowMore
                    ? String(localized: "press Return to list more")
                    : String(localized: "press Return to show in Finder"))
        }
        return parts.joined(separator: ", ")
    }
}
