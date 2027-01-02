import AppKit
import BrowseCore
import LeasedAccess
import ScanCore
import SwiftUI
import VolumeInfo

/// Grafiklerin resimleri ve uydurma diskleri. İlk ikisi ürün sayfası içindir: olağan bir diske
/// benzer, Türkçede Türkçe, İngilizcede İngilizce adlarla.
///
/// The pictures of the charts and their made-up disks. The first ones are for the product page:
/// an ordinary-looking disk, with Turkish names in Turkish and English names in English.
private let gigabyte: UInt64 = 1_000_000_000
private let megabyte: UInt64 = 1_000_000

private typealias Item = SampleTree.Item

private var isTurkish: Bool {
    Locale.current.language.languageCode?.identifier == "tr"
}

private func word(_ english: String, _ turkish: String) -> String {
    isTurkish ? turkish : english
}

private func file(_ english: String, _ turkish: String, _ size: UInt64) -> Item {
    .file(word(english, turkish), size)
}

private func folder(_ english: String, _ turkish: String, _ children: [Item]) -> Item {
    .folder(word(english, turkish), [], children)
}

/// `withCopy`: yaz gezisindeki bir filmin APFS kopyası eklenir. Kopya yer tutmadığından diskin
/// toplamları değişmez.
///
/// `withCopy`: adds an APFS copy of one film of the summer trip. A copy takes no space, so the
/// totals of the disk stay the same.
private func ordinaryDisk(withCopy: Bool = false, rootPath: String = "/Made Up") -> SampleTree {
    let coast = 26 * gigabyte
    var copy = Item.file(
        word("coast copy.mov", "sahil kopyası.mov"), 0, [.countedElsewhere, .countedAsCopy])
    copy.length = coast
    return SampleTree(
        [
            folder(
                "Pictures", "Resimler",
                [
                    folder(
                        "Photo library", "Fotoğraf arşivi",
                        [
                            file("originals.bin", "asıllar.bin", 61 * gigabyte),
                            file("previews.bin", "önizlemeler.bin", 14 * gigabyte),
                        ]),
                    folder(
                        "Scans", "Taramalar", [file("albums.zip", "albümler.zip", 9 * gigabyte)]),
                    file("panorama.tif", "panorama.tif", 2 * gigabyte),
                ]),
            folder(
                "Films", "Filmler",
                [
                    folder(
                        "Summer trip", "Yaz gezisi",
                        [
                            .file(
                                word("coast.mov", "sahil.mov"), coast,
                                withCopy ? .mayShareBlocks : []),
                            file("old town.mov", "eski şehir.mov", 14 * gigabyte),
                        ] + (withCopy ? [copy] : [])),
                    folder(
                        "Screen recordings", "Ekran kayıtları",
                        [file("lesson.mov", "ders.mov", 17 * gigabyte)]),
                    file("concert.mp4", "konser.mp4", 8 * gigabyte),
                ]),
            folder(
                "Applications", "Uygulamalar",
                [
                    .folder(
                        word("Film Editor.app", "Film Kurgu.app"), [.package],
                        [.file("contents", 14 * gigabyte)]),
                    .folder(
                        word("Sketchpad.app", "Çizim Defteri.app"), [.package],
                        [.file("contents", 8 * gigabyte)]),
                    .folder(
                        word("Map Atlas.app", "Harita Atlası.app"), [.package],
                        [.file("contents", 6 * gigabyte)]),
                    folder("Utilities", "İzlenceler", [file("tools.bin", "araçlar.bin", gigabyte)]),
                ]),
            folder(
                "Documents", "Belgeler",
                [
                    folder(
                        "Archive", "Arşiv",
                        [
                            file("2023.zip", "2023.zip", 13 * gigabyte),
                            file("2024.zip", "2024.zip", 9 * gigabyte),
                        ]),
                    folder(
                        "Virtual machines", "Sanal makineler",
                        [file("test.img", "deneme.img", 21 * gigabyte)]),
                    file("thesis.pdf", "tez.pdf", 300 * megabyte),
                ]),
            folder(
                "System", "Sistem",
                [
                    folder("Library", "Kitaplık", [file("data.bin", "veri.bin", 19 * gigabyte)]),
                    folder(
                        "Updates", "Güncellemeler", [file("next.pkg", "yeni.pkg", 12 * gigabyte)]),
                ]),
            folder(
                "Downloads", "İndirilenler",
                [
                    folder(
                        "Disk images", "Disk imajları",
                        [file("installer.dmg", "kurulum.dmg", 13 * gigabyte)]),
                    folder(
                        "Compressed", "Sıkıştırılmış",
                        [file("backup.zip", "yedek.zip", 8 * gigabyte)]),
                    file("dataset.csv", "veri kümesi.csv", 3 * gigabyte),
                ]),
            folder("Music", "Müzik", [file("collection.bin", "koleksiyon.bin", 11 * gigabyte)]),
            folder("Projects", "Projeler", [file("builds.bin", "derlemeler.bin", 6 * gigabyte)]),
            folder("Shared", "Paylaşılan", [file("team.bin", "ortak.bin", 3 * gigabyte)]),
            file("sleep image", "uyku görüntüsü", 2 * gigabyte),
        ], rootPath: rootPath)
}

/// Her özel durum bir arada: okunamayan, kısmen okunan, paylaşılan blok, kopya, bağ, sıfır
/// Every special state at once: unreadable, partly read, shared blocks, copy, link, zero
private func statesDisk() -> SampleTree {
    SampleTree(
        [
            .folder(
                "Library", [.sizeIsLowerBound],
                [
                    .folder(
                        "Mail", [.privacyDenied, .sizeIsLowerBound],
                        [.file("index", 30 * gigabyte)]),
                    .folder("Caches", [], [.file("pages", 24 * gigabyte)]),
                    .folder("Containers", [.privacyDenied, .sizeIsLowerBound]),
                ]),
            .folder(
                "Workshop", [],
                [
                    .file("clones.img", 28 * gigabyte, .mayShareBlocks),
                    .file("clones copy.img", 0, [.countedElsewhere, .countedAsCopy]),
                    .file("render.mov", 9 * gigabyte),
                ]),
            .folder(
                "Old archive", [.permissionDenied, .sizeIsLowerBound],
                [
                    .file("part", 26 * gigabyte)
                ]),
            .folder("Backup drive", [.mountPoint]),
            .folder("Films", [], [.file("a.mov", 18 * gigabyte), .file("b.mov", 7 * gigabyte)]),
            .file("notes.txt", 2 * megabyte),
        ], flags: [.sizeIsLowerBound])
}

/// Tam Disk Erişimi olmadan taranmış bir diske benzer: kullanılanın yaklaşık %60'ı bulunmuş, en
/// büyük klasörlerin çoğu "en az"
/// Like a disk scanned without Full Disk Access: about 60 % of what is used was found, and most of
/// the largest folders are "at least"
private func partlyReadDisk() -> SampleTree {
    func partly(_ english: String, _ turkish: String, _ children: [Item]) -> Item {
        .folder(word(english, turkish), [.sizeIsLowerBound], children)
    }
    func denied(_ english: String, _ turkish: String) -> Item {
        .folder(word(english, turkish), [.privacyDenied, .sizeIsLowerBound])
    }
    return SampleTree(
        [
            partly(
                "Users", "Kullanıcılar",
                [
                    partly(
                        "Home", "Ev",
                        [
                            partly(
                                "Library", "Kitaplık",
                                [
                                    partly(
                                        "Containers", "Kapsayıcılar",
                                        [
                                            file("apps.bin", "uygulamalar.bin", 22 * gigabyte),
                                            denied("Mail", "Posta"),
                                        ]),
                                    partly(
                                        "Application Support", "Uygulama Desteği",
                                        [
                                            file("data.bin", "veri.bin", 27 * gigabyte),
                                            denied("Calendars", "Takvimler"),
                                        ]),
                                    folder(
                                        "Caches", "Önbellekler",
                                        [file("pages", "sayfalar", 11 * gigabyte)]),
                                    denied("Messages", "Mesajlar"),
                                ]),
                            partly(
                                "Pictures", "Resimler",
                                [
                                    file("exports.zip", "dışa aktarılan.zip", 9 * gigabyte),
                                    denied("Photo library", "Fotoğraf arşivi"),
                                ]),
                            folder(
                                "Films", "Filmler",
                                [file("trip.mov", "gezi.mov", 31 * gigabyte)]),
                            denied("Documents", "Belgeler"),
                            denied("Desktop", "Masaüstü"),
                        ])
                ]),
            folder(
                "Applications", "Uygulamalar",
                [file("apps.bin", "uygulamalar.bin", 38 * gigabyte)]),
            partly(
                "System", "Sistem",
                [
                    file("data.bin", "veri.bin", 24 * gigabyte),
                    denied("Protected", "Korunan"),
                ]),
            partly(
                "Library", "Kitaplık",
                [
                    file("shared.bin", "ortak.bin", 17 * gigabyte),
                    denied("Restricted", "Kısıtlı"),
                ]),
            partly(
                "private", "private",
                [
                    file("var.bin", "var.bin", 8 * gigabyte),
                    .folder("root", [.permissionDenied, .sizeIsLowerBound]),
                ]),
        ], flags: [.sizeIsLowerBound])
}

private let edgeNames = String(repeating: "very long folder name ", count: 11)

private func edgeDisk() -> SampleTree {
    SampleTree([
        .folder("Empty", []),
        .folder("One item", [], [.file("only.bin", 5 * gigabyte)]),
        .folder("All zero", [], [.file("a", 0), .file("b", 0), .file("c", 0)]),
        .folder("Locked", [.privacyDenied, .sizeIsLowerBound]),
        .folder(
            edgeNames, [],
            [.folder(edgeNames, [], [.file(edgeNames + ".bin", 40 * gigabyte)])]),
        .folder(
            "Many", [],
            (0..<60).map { .file("file \($0).bin", UInt64(200 - 3 * $0) * 100 * megabyte) }),
    ])
}

@MainActor
private func chart(
    _ tree: SampleTree, kind: ChartKind, diskUse: DiskUse? = nil,
    name: String = word("Main disk", "Ana disk"),
    panelWidth: Double = 0, canTrash: Bool = false,
    _ select: @MainActor (BrowserModel) -> Void = { _ in }
) -> AnyView {
    let browser = BrowserModel(
        tree: tree, rootName: name, rootIsDisk: true,
        unread: UnreadFolders(in: tree), diskUse: diskUse)
    select(browser)
    // Sürüklenmiş ayırıcı; kayıt alanına yazılır, diske değil. 0: sürüklenmedi
    // A dragged divider; goes to the registration domain, not to disk. 0: not dragged
    UserDefaults.standard.register(defaults: ["detailPanelWidth": panelWidth])
    let trash =
        canTrash ? TrashCommand(refusal: { browser.selectionRefusal }) : TrashCommand()
    return AnyView(
        BrowseView(
            browser: browser, reveal: Reveal { _ in false }, backToStart: {}, rescan: {},
            trash: trash
        )
        .environment(\.chartKindOverride, kind))
}

private func ordinaryUse(_ tree: SampleTree) -> DiskUse {
    let capacity = VolumeCapacity(total: 494_400_000_000, free: 171_300_000_000)
    let found = tree.sizes(of: tree.root).allocated
    let other: UInt64 = 7_900_000_000
    return DiskUse(
        capacity: capacity, used: capacity.used, found: found,
        unseen: .notSeen(bytes: capacity.used - found - other, isAtLeast: false), other: other,
        purgeable: 2 * gigabyte)
}

/// Kullanılanın bu kadarı bulunmuş bir disk / A disk of whose used space this much was found
private func partlyUse(_ tree: SampleTree) -> DiskUse {
    let found = tree.sizes(of: tree.root).allocated
    let used = found * 10 / 6
    let capacity = VolumeCapacity(total: 494_400_000_000, free: 494_400_000_000 - used)
    let other: UInt64 = 7_900_000_000
    return DiskUse(
        capacity: capacity, used: used, found: found,
        unseen: .notSeen(bytes: used - found - other, isAtLeast: false), other: other,
        purgeable: 2 * gigabyte)
}

/// Bir öğe Çöp Sepeti'ne taşındıktan sonra, kısmen okunan bir klasör seçiliyken: grafik, okunamayan
/// notları, taşıma düğmesi ve alttaki iki şerit bir arada
/// After one item went to the Trash, with a partly read folder selected: the chart, the notes on
/// what was not read, the move button and the two strips below, all at once
@MainActor
private func chartAfterMove(_ tree: SampleTree, kind: ChartKind) -> AnyView {
    let browser = BrowserModel(
        tree: PictureTree(base: tree), rootName: word("Main disk", "Ana disk"), rootIsDisk: true,
        unread: UnreadFolders(in: tree), diskUse: partlyUse(tree))
    let flow = TrashFlow(
        service: PictureTrashService(),
        measure: { nodes, tree, _ in nodes.reduce(0) { $0 + tree.sizes(of: $1).allocated } / 2 })
    let home = [word("Users", "Kullanıcılar"), word("Home", "Ev")]
    flow.review(
        [tree.node(path: home + [word("Films", "Filmler")])], of: browser,
        lease: AccessLease.forTesting(directory: URL(filePath: "/Made Up")))
    wait(flow)
    flow.confirm()
    wait(flow)
    browser.reveal(tree.node(path: home + [word("Library", "Kitaplık")]))
    return AnyView(
        BrowseView(
            browser: browser, reveal: Reveal { _ in false }, backToStart: {}, rescan: {},
            trash: TrashCommand(refusal: { browser.selectionRefusal })
        )
        .environment(\.chartKindOverride, kind))
}

/// Ayrıntı panelini sonuna kaydırır / Scrolls the detail panel to its end
@MainActor
private func scrollPanelToEnd(_ root: NSView) {
    guard let scroll = find(ChartView.self, in: root)?.enclosingScrollView,
        let document = scroll.documentView
    else {
        print("no panel to scroll")
        return
    }
    let end = max(0, document.frame.height - scroll.contentView.bounds.height)
    document.scroll(NSPoint(x: 0, y: document.isFlipped ? end : 0))
    scroll.reflectScrolledClipView(scroll.contentView)
}

/// Grafiğin üzerine, görünen bir pencere olmadan fareyi götürür
/// Moves the pointer over a chart without a window on screen
@MainActor
private func hover(_ root: NSView, _ pick: (ChartScene) -> Int?) {
    guard let view = find(ChartView.self, in: root), let scene = view.scene,
        let index = pick(scene), let window = view.window,
        let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: view.convert(view.point(of: index), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0)
    else {
        return
    }
    view.mouseMoved(with: event)
}

extension ChartView {
    /// Öğenin ortasında, görünümün koordinatıyla bir nokta
    /// A point in the middle of an element, in the view's coordinates
    func point(of index: Int) -> NSPoint {
        guard let scene else {
            return .zero
        }
        let box = ChartRenderer.path(of: scene.elements[index], fan: scene.fan).boundingBox
        var design = CGPoint(x: box.midX, y: box.midY)
        if case .arc(let start, let end, let inner, let outer) = scene.elements[index].shape,
            let fan = scene.fan
        {
            let angle = (start + end) / 2
            let radius = (inner + outer) / 2
            design = CGPoint(
                x: fan.centre.x - radius * cos(angle), y: fan.centre.y - radius * sin(angle))
        }
        let drawn = (bounds.width - 2 * ChartPanel.margin) / scene.size.width
        return NSPoint(
            x: design.x * drawn + ChartPanel.margin, y: design.y * drawn + ChartPanel.margin)
    }
}

@MainActor
func chartPictures() -> [Picture] {
    let ordinary = ordinaryDisk()
    // Yeni ürün resimlerinde yol görünür: açılış diskinin kökü
    // The new product pictures show the path: the root of the startup disk
    let copied = ordinaryDisk(withCopy: true, rootPath: "/")
    let startup = ordinaryDisk(rootPath: "/")
    let states = statesDisk()
    let edge = edgeDisk()
    let partly = partlyReadDisk()
    let product = CGSize(width: 1280, height: 800)
    let smallest = CGSize(width: 900, height: 520)
    // Web sayfasında yaklaşık 1000 piksel genişlikte okunabilsin diye
    // So that it stays readable about 1000 pixels wide on a web page
    let small = CGSize(width: 1000, height: 780)
    let wide = CGSize(width: 2000, height: 1100)
    var pictures: [Picture] = []

    func add(
        _ name: String, _ size: CGSize = CGSize(width: 980, height: 640),
        prepare: @escaping @MainActor (NSView) -> Void = { _ in },
        _ view: @escaping @MainActor () -> AnyView
    ) {
        pictures.append(Picture(name: "chart-\(name)", size: size, view: view, prepare: prepare))
    }

    for kind in ChartKind.allCases {
        let suffix = kind.rawValue
        add("product-\(suffix)", product) {
            chart(ordinary, kind: kind, diskUse: ordinaryUse(ordinary)) {
                $0.setExpanded(ordinary.node(word("Pictures", "Resimler")), true)
            }
        }
        add("product-copy-\(suffix)", CGSize(width: 1280, height: 900)) {
            chart(copied, kind: kind, diskUse: ordinaryUse(copied), canTrash: true) {
                $0.reveal(
                    copied.node(
                        word("Films", "Filmler"), word("Summer trip", "Yaz gezisi"),
                        word("coast copy.mov", "sahil kopyası.mov")))
            }
        }
        // Ayırıcı sürüklenmiş, grafikteki adlar kısalmasın diye
        // The divider is dragged, so that no name in the chart is shortened
        add("product-small-\(suffix)", small) {
            chart(
                startup, kind: kind, diskUse: ordinaryUse(startup), panelWidth: 512,
                canTrash: true
            ) {
                $0.setExpanded(startup.node(word("Pictures", "Resimler")), true)
            }
        }
        add("smallest-\(suffix)", smallest) {
            chart(ordinary, kind: kind, diskUse: ordinaryUse(ordinary))
        }
        add("wide-\(suffix)", wide) {
            chart(ordinary, kind: kind, diskUse: ordinaryUse(ordinary))
        }
        add("states-\(suffix)", product) {
            chart(states, kind: kind) { $0.setExpanded(states.node("Library"), true) }
        }
        add("file-selected-\(suffix)", product) {
            chart(states, kind: kind) { $0.reveal(states.node("Workshop", "render.mov")) }
        }
        add("file-in-group-\(suffix)", product) {
            chart(edge, kind: kind) { $0.reveal(edge.node("Many", "file 30.bin")) }
        }
        add("many-\(suffix)", product) {
            chart(edge, kind: kind) { $0.select(.item(edge.node("Many"))) }
        }
        add("partly-\(suffix)", product) {
            chart(partly, kind: kind, diskUse: partlyUse(partly))
        }
        add("partly-smallest-\(suffix)", smallest) {
            chart(partly, kind: kind, diskUse: partlyUse(partly))
        }
        add("partly-smallest-end-\(suffix)", smallest, prepare: scrollPanelToEnd) {
            chart(partly, kind: kind, diskUse: partlyUse(partly))
        }
        add("moved-smallest-\(suffix)", smallest) { chartAfterMove(partly, kind: kind) }
        add("moved-smallest-end-\(suffix)", smallest, prepare: scrollPanelToEnd) {
            chartAfterMove(partly, kind: kind)
        }
        add("several-\(suffix)", smallest) {
            chart(ordinary, kind: kind) {
                let films = ordinary.node(word("Films", "Filmler"))
                let music = ordinary.node(word("Music", "Müzik"))
                $0.select([.item(films), .item(music)], lead: .item(films))
            }
        }
        add(
            "hover-\(suffix)", product,
            prepare: { view in
                hover(view) { scene in
                    scene.elements.firstIndex { $0.role == .group }
                        ?? scene.elements.indices.last
                }
            },
            {
                chart(ordinary, kind: kind)
            })
        add(
            "hover-long-\(suffix)", smallest,
            prepare: { view in
                hover(view) { scene in
                    scene.elements.firstIndex { $0.level == 1 }
                }
            },
            {
                chart(edge, kind: kind) { $0.select(.item(edge.node(edgeNames))) }
            })
        for folderName in ["Empty", "One item", "All zero", "Locked"] {
            add("\(folderName.filter { $0 != " " }.lowercased())-\(suffix)", smallest) {
                chart(edge, kind: kind) { $0.select(.item(edge.node(folderName))) }
            }
        }
    }
    return pictures
}
