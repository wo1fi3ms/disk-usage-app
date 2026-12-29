import AppKit
import BrowseCore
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

private func ordinaryDisk() -> SampleTree {
    SampleTree([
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
                        file("coast.mov", "sahil.mov", 26 * gigabyte),
                        file("old town.mov", "eski şehir.mov", 14 * gigabyte),
                    ]),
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
                folder("Updates", "Güncellemeler", [file("next.pkg", "yeni.pkg", 12 * gigabyte)]),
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
    ])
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
    _ select: @MainActor (BrowserModel) -> Void = { _ in }
) -> AnyView {
    let browser = BrowserModel(
        tree: tree, rootName: name, rootIsDisk: true,
        unreadableFolderCount: BrowserModel.unreadableFolders(in: tree), diskUse: diskUse)
    select(browser)
    return AnyView(
        BrowseView(
            browser: browser, reveal: Reveal { _ in false }, backToStart: {}, rescan: {}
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
    let states = statesDisk()
    let edge = edgeDisk()
    let product = CGSize(width: 1280, height: 800)
    let smallest = CGSize(width: 900, height: 520)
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
