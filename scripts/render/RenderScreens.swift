import AppKit
import BrowseCore
import ScanCore
import SwiftUI

/// Resimlerde Finder'a gidilmez / The pictures never go to Finder
private let noFinder = Reveal { _ in false }

struct Picture {
    let name: String
    /// `nil` ise görünümün kendi boyu / The view's own size if `nil`
    var size: CGSize? = CGSize(width: 980, height: 640)
    let view: @MainActor () -> AnyView
    /// Çizimden hemen önce / Just before drawing
    var prepare: @MainActor (NSView) -> Void = { _ in }
    /// Yalnızca bu resimde açık ekran ayarı / A display setting on for this picture only
    var options = DisplayOptions()
}

@MainActor
func browse(
    isLooking: Bool = false, isDisk: Bool = true, unseen: DiskUse.Unseen? = nil,
    _ select: @escaping @MainActor (BrowserModel) -> Void
) -> AnyView {
    let tree = Sample.tree
    let browser = BrowserModel(
        tree: tree, rootName: isDisk ? "Made-up HD" : "Made Up", rootIsDisk: isDisk,
        unread: UnreadFolders(in: tree),
        diskUse: isDisk ? Sample.diskUse(unseen) : nil)
    select(browser)
    return AnyView(
        BrowseView(
            browser: browser, reveal: noFinder, backToStart: {}, rescan: isLooking ? nil : {},
            withdrawChoice: isLooking ? {} : nil))
}

@MainActor
func openBoth(_ browser: BrowserModel) {
    browser.setExpanded(Sample.tree.node("Film Archive"), true)
    browser.setExpanded(Sample.tree.node("Workshop"), true)
}

@MainActor
private func problem(_ problem: Problem, kept: Bool = false) -> Picture {
    Picture(name: "problem-\(problem)\(kept ? "-kept" : "")".filter { $0 != " " }) {
        AnyView(
            ProblemView(
                problem: problem, retry: problem.canRetry ? {} : nil,
                backToResult: kept ? {} : nil, chooseFolder: {}, backToStart: {}))
    }
}

@MainActor
private func scanning(_ name: String, _ status: ScanStatus) -> Picture {
    Picture(name: "scanning-\(name)") {
        AnyView(ScanningView(status: status, cancel: {}))
    }
}

/// Disk sayısına ve pencere boyuna göre başlangıç / The start screen by disk count and window size
@MainActor
private func start(disks count: Int, _ name: String, _ size: CGSize) -> Picture {
    Picture(name: "start-\(count)-disks-\(name)", size: size) {
        AnyView(StartView(disks: Sample.disks(count), scan: { _ in }, chooseFolder: {}))
    }
}

/// Bellekte bir sonuç saklanırken başlangıç; `daysAgo` kadar gün önce 01:45'te taranmış
/// The start screen with a result kept, scanned at 01:45 that many days ago
@MainActor
private func keptStart(
    disks count: Int, _ name: String, _ size: CGSize, daysAgo: Int = 0,
    rootName: String = "Made-up HD"
) -> Picture {
    Picture(name: "start-kept-\(count)-disks-\(name)", size: size) {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: Date())!
        let kept = BrowserModel(
            tree: Sample.tree, rootName: rootName, rootIsDisk: true,
            scannedAt: calendar.date(bySettingHour: 1, minute: 45, second: 0, of: day)!)
        return AnyView(
            StartView(
                disks: Sample.disks(count), scan: { _ in }, chooseFolder: {}, keptResult: kept))
    }
}

@MainActor
private func startPictures() -> [Picture] {
    let smallest = CGSize(width: 900, height: 520)
    return (1...5).map { start(disks: $0, "wide", CGSize(width: 1440, height: 900)) }
        + (2...3).map { start(disks: $0, "smallest", smallest) }
        + [
            keptStart(disks: 1, "wide", CGSize(width: 1440, height: 900)),
            keptStart(disks: 2, "default", CGSize(width: 980, height: 640)),
            keptStart(disks: 2, "smallest", smallest, daysAgo: 1),
            keptStart(
                disks: 3, "smallest", smallest, daysAgo: 9,
                rootName: "A made-up folder with a very long name that goes on and on and on "
                    + "until it has to be shortened in the middle of the row"),
            keptStart(disks: 5, "smallest", smallest),
        ]
}

@MainActor
private func pictures() -> [Picture] {
    let tree = Sample.tree
    return [
        Picture(name: "start") {
            AnyView(StartView(disks: Sample.disks, scan: { _ in }, chooseFolder: {}))
        },
        // Açıklama görüldükten sonra: bağlantı yok / After the explanation was seen: no link
        Picture(name: "start-explained") {
            AnyView(
                StartView(
                    disks: Sample.disks, scan: { _ in }, chooseFolder: {}, showsGuideLink: false))
        },
        scanning("preparing", ScanStatus(title: "")),
        scanning(
            "disk",
            ScanStatus(
                title: "Made-up HD", items: 1_284_000, bytes: 441_000_000_000,
                folder: ["Workshop", "Build caches", "objects"], fraction: 0.62)),
        scanning(
            "folder",
            ScanStatus(
                title: "Film Archive", items: 812, bytes: 31_000_000_000, folder: ["Projects"],
                fraction: nil)),
        scanning(
            "finishing",
            ScanStatus(
                title: "Made-up HD", items: 2_000_000, bytes: 700_000_000_000, folder: [],
                fraction: 0.99, isFinishing: true)),
        Picture(name: "result-root") { browse { openBoth($0) } },
        Picture(name: "result-disk-smallest", size: CGSize(width: 900, height: 520)) {
            browse { openBoth($0) }
        },
        Picture(name: "result-disk-shared", size: CGSize(width: 900, height: 520)) {
            browse(unseen: .sharedBlocks) { openBoth($0) }
        },
        Picture(name: "result-disk-mismatch", size: CGSize(width: 900, height: 520)) {
            browse(
                unseen: .mismatch(volumeUsed: 974_300_000_000, counted: 1_210_000_000_000)
            ) { openBoth($0) }
        },
        Picture(name: "result-folder-scan") { browse(isDisk: false) { openBoth($0) } },
        Picture(name: "result-sparse") {
            browse {
                openBoth($0)
                $0.reveal(tree.node("Workshop", "virtual machine.img"))
            }
        },
        Picture(name: "result-checking-choice", size: CGSize(width: 900, height: 520)) {
            browse(isLooking: true) { openBoth($0) }
        },
        Picture(name: "result-folder-selected") {
            browse {
                openBoth($0)
                $0.select(.item(tree.node("Film Archive")))
            }
        },
        Picture(name: "result-unreadable") {
            browse {
                openBoth($0)
                $0.reveal(tree.node("Workshop", "Locked notes"))
            }
        },
        Picture(name: "result-hard-link") {
            browse {
                openBoth($0)
                $0.reveal(tree.node("Workshop", "second name.dmg"))
            }
        },
        Picture(name: "result-copy") {
            browse {
                openBoth($0)
                $0.reveal(tree.node("Film Archive", "Orchard copy.mov"))
            }
        },
        Picture(name: "result-group-selected", size: CGSize(width: 980, height: 760)) {
            browse {
                openBoth($0)
                let folder = tree.node("Workshop", "Build caches")
                $0.setExpanded(folder, true)
                $0.select(.group(folder: folder))
            }
        },
        Picture(
            name: "result-group-limit",
            view: {
                browse {
                    let folder = tree.node("Workshop", "Build caches")
                    $0.reveal(folder)
                    $0.setExpanded(folder, true)
                    for _ in 0..<20 {
                        $0.showMore(in: folder)
                    }
                    $0.select(.group(folder: folder))
                }
            },
            prepare: { view in
                if let outline = find(NSOutlineView.self, in: view), outline.selectedRow >= 0 {
                    outline.scrollRowToVisible(
                        min(outline.selectedRow + 6, outline.numberOfRows - 1))
                }
            }),
        Picture(name: "result-other-system-data", size: CGSize(width: 900, height: 520)) {
            browse {
                $0.reveal(tree.node("Data", "swap"))
                $0.select(.item(tree.node("Data")))
            }
        },
        problem(.emptyFolder),
        problem(.privacyDenied),
        problem(.permissionDenied),
        problem(.unreadable),
        problem(.notDownloaded),
        problem(.folderGone),
        problem(.diskEjected),
        problem(.diskRenamed),
        problem(.networkVolume, kept: true),
        problem(.notAFolder),
        problem(.memoryLimit),
        problem(.stuckWorkers),
        problem(.cannotOpen(code: 5)),
        problem(.scanFailed(code: 24)),
        problem(.downloadsNotOff),
    ] + startPictures() + trashPictures() + permissionPictures() + chartPictures()
        + polishPictures() + settingsPictures()
}

/// Ekran görünmeden yüksek karşıtlıklı görünüm istenemez: `NSAppearance(named:)` düz görünümü
/// geri verir. Tonlar uygulamanın kendi yüksek karşıtlık yolundan seçtirilir; sistemin kendi
/// renkleri (yazı, ayırıcı) bu resimlerde olağan kalır.
///
/// The high contrast appearance cannot be had off screen: `NSAppearance(named:)` gives the plain
/// one back. The tones are picked through the app's own high contrast path; the system's colours
/// (text, separators) stay the ordinary ones in these pictures.
private let appearances: [(String, NSAppearance.Name, isHighContrast: Bool)] = [
    ("light", .aqua, false), ("dark", .darkAqua, false), ("light-contrast", .aqua, true),
    ("dark-contrast", .darkAqua, true),
]

@MainActor
func find<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
    if let found = view as? View {
        return found
    }
    return view.subviews.lazy.compactMap { find(type, in: $0) }.first
}

/// Ekrana hiç getirilmeyen bir pencerede görünümü kurar
/// Sets a view up in a window that is never brought on screen
@MainActor
func host(_ view: AnyView, size: CGSize?, appearance: NSAppearance.Name) -> (NSWindow, NSView) {
    let hosting = NSHostingView(
        rootView: view.environment(\.controlActiveState, .key)
            .background(Palette.background.color))
    hosting.frame = CGRect(origin: .zero, size: size ?? hosting.fittingSize)
    hosting.sizingOptions = []
    let window = NSWindow(
        contentRect: hosting.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    window.contentView = hosting
    settle(hosting)
    return (window, hosting)
}

@MainActor
func settle(_ view: NSView) {
    for _ in 0..<3 {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }
}

@MainActor
func bitmap(of view: NSView) -> NSBitmapImageRep {
    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: image)
    return image
}

private func write(_ image: NSBitmapImageRep, to url: URL) throws {
    try image.representation(using: .png, properties: [:])!.write(to: url)
}

@MainActor
private func render(into folder: URL, language: String) throws {
    for (appearanceName, appearance, isHighContrast) in appearances {
        for picture in pictures() {
            var options = picture.options
            options.increaseContrast = isHighContrast
            DisplayOptions.forced = options
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                MainActor.assumeIsolated {
                    let (window, view) = host(
                        picture.view(), size: picture.size, appearance: appearance)
                    picture.prepare(view)
                    settle(view)
                    let url = folder.appending(
                        path: "\(language)-\(appearanceName)-\(picture.name).png")
                    do {
                        try write(bitmap(of: view), to: url)
                    } catch {
                        print("could not write \(url.lastPathComponent): \(error)")
                    }
                    window.contentView = nil
                }
            }
        }
    }
    print("\(language): \(pictures().count * appearances.count) pictures")
}

@main
enum RenderScreens {
    @MainActor
    static func main() throws {
        let arguments = CommandLine.arguments
        let folder = URL(filePath: arguments[2], directoryHint: .isDirectory)
        NSApplication.shared.setActivationPolicy(.prohibited)
        if arguments[1] == "timing" {
            Timing.run()
            ChartChecks.timing()
        } else if arguments[1] == "clicks" {
            ChartChecks.clicks()
            Clicks.run()
        } else if arguments[1] == "keys" {
            KeysApp.main()
        } else {
            try render(into: folder, language: arguments[3])
        }
    }
}
