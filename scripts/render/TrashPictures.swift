import BrowseCore
import Foundation
import LeasedAccess
import ScanCore
import SwiftUI
import TrashCore

/// Diske dokunmayan servis: kararlar ve sonuçlar addan gelir. Akışın kendisi gerçektir.
/// A service that does not touch the disk: verdicts and outcomes come from the name. The flow
/// itself is the real one.
struct PictureTrashService: TrashService {
    var verdicts: [String: TrashVerdict] = [:]
    var outcomes: [String: TrashOutcome] = [:]

    func review(
        _ nodes: [NodeID], in tree: any TreeReading, lease: AccessLease
    ) -> [TrashReview] {
        nodes.map {
            TrashReview(node: $0, in: tree, verdict: verdicts[tree.name(of: $0)] ?? .allowed)
        }
    }

    func move(_ items: [ConfirmedItem], lease: AccessLease) -> TrashReport {
        TrashReport(
            entries: items.map { item in
                let name = (item.path as NSString).lastPathComponent
                let moved = TrashOutcome.moved(to: URL(filePath: "/Made Up Trash/\(name)"))
                return TrashReport.Entry(
                    node: item.node, path: item.path, outcome: outcomes[name] ?? moved)
            })
    }
}

/// Uydurma ağaç, öğeleri çıkarılabilir hâliyle: düğümler çıkar, üst klasörler küçülür
/// The made-up tree in a form items can leave: the nodes go and the folders above shrink
struct PictureTree: RemovableTree {
    var base = Sample.tree
    var removed: Set<NodeID> = []

    var root: NodeID { base.root }
    var rootPath: String { base.rootPath }

    func parent(of node: NodeID) -> NodeID? { base.parent(of: node) }
    func children(of node: NodeID) -> [NodeID] {
        base.children(of: node).filter { !removed.contains($0) }
    }
    func name(of node: NodeID) -> String { base.name(of: node) }
    func flags(of node: NodeID) -> NodeFlags { base.flags(of: node) }
    func volumeID(of node: NodeID) -> UUID? { base.volumeID(of: node) }
    func identity(of node: NodeID) -> NodeIdentity { base.identity(of: node) }

    func sizes(of node: NodeID) -> NodeSizes {
        let sizes = base.sizes(of: node)
        let gone = removed.filter { isAbove(node, $0) }
            .reduce(0) { $0 + base.sizes(of: $1).allocated }
        return NodeSizes(allocated: sizes.allocated - gone, logical: sizes.logical - gone)
    }

    private func isAbove(_ folder: NodeID, _ node: NodeID) -> Bool {
        var current = node
        while let parent = base.parent(of: current) {
            if parent == folder {
                return true
            }
            current = parent
        }
        return false
    }

    func contains(_ node: NodeID) -> Bool {
        !removed.contains(node) && !removed.contains { isAbove($0, node) }
    }

    func removing(_ nodes: [NodeID]) -> any RemovableTree {
        var tree = self
        tree.removed.formUnion(nodes.filter(contains))
        return tree
    }
}

/// Akış bitene dek ana döngüyü döndürür / Runs the main loop until the flow settles
@MainActor
func wait(_ flow: TrashFlow) {
    let deadline = Date(timeIntervalSinceNow: 5)
    while Date.now < deadline {
        switch flow.phase {
        case .reviewing, .moving:
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        case .idle, .confirming, .finished:
            return
        }
    }
}

@MainActor
private func run(
    _ service: PictureTrashService, _ paths: [[String]], confirm: Bool
) -> (TrashFlow, BrowserModel) {
    let tree = Sample.tree
    let browser = BrowserModel(
        tree: PictureTree(), rootName: "Made-up HD", rootIsDisk: true,
        unread: UnreadFolders(in: tree),
        diskUse: Sample.diskUse(nil))
    // Uydurma ölçüm: seçilenlerin yarısı / A made-up measurement: half of what is chosen
    let flow = TrashFlow(
        service: service,
        measure: { nodes, tree, _ in nodes.reduce(0) { $0 + tree.sizes(of: $1).allocated } / 2 })
    let lease = AccessLease.forTesting(directory: URL(filePath: "/Made Up"))
    flow.review(paths.map { tree.node(path: $0) }, of: browser, lease: lease)
    wait(flow)
    if confirm {
        flow.confirm()
        wait(flow)
    }
    return (flow, browser)
}

extension SampleTree {
    func node(path: [String]) -> NodeID {
        path.reduce(root) { folder, name in
            children(of: folder).first { self.name(of: $0) == name }!
        }
    }
}

private let harbour = ["Film Archive", "Projects", "Harbour.mov"]
private let orchard = ["Film Archive", "Projects", "Orchard.mov"]
private let recordings = ["Film Archive", "Screen recordings.zip"]
private let sketchpad = ["Workshop", "Sketchpad.app"]
private let diskImage = ["Workshop", "virtual machine.img"]
private let longName = [
    "A very long file name that goes on and on to show how it is shortened in the middle of the row.bin"
]

private let library = Concern(
    kind: .photoLibrary, count: 1, examples: ["Screen recordings.zip"])
private let running = Concern(kind: .runningApplication, count: 1, examples: ["Sketchpad"])
private let locked = Concern(
    kind: .locked, count: 7,
    examples: ["a.db", "b.db", "cache/c.db", "cache/d.db", "e.db"])

@MainActor
private func sheet(
    _ name: String, _ phase: @escaping @MainActor () -> TrashFlow.Phase
) -> Picture {
    Picture(name: "trash-\(name)", size: nil) {
        AnyView(TrashSheet(phase: phase(), actions: TrashSheetActions(), armDelay: .zero))
    }
}

@MainActor
private func result(
    _ name: String, _ service: PictureTrashService, _ paths: [[String]]
) -> Picture {
    sheet("result-\(name)") { run(service, paths, confirm: true).0.phase }
}

@MainActor
private func afterMove(
    _ name: String, size: CGSize, _ selection: [[String]],
    then: @escaping @MainActor (BrowserModel) -> Void = { _ in }
) -> Picture {
    Picture(name: "trash-list-\(name)", size: size) {
        let (_, browser) = run(PictureTrashService(), [harbour, recordings], confirm: true)
        openBoth(browser)
        let rows = selection.map { RowID.item(Sample.tree.node(path: $0)) }
        if let first = rows.first {
            browser.select(rows, lead: first)
        } else {
            browser.select(.item(Sample.tree.root))
        }
        then(browser)
        return AnyView(
            BrowseView(
                browser: browser, reveal: Reveal { _ in false }, backToStart: {}, rescan: {},
                trash: TrashCommand(refusal: { browser.selectionRefusal })))
    }
}

@MainActor
func trashPictures() -> [Picture] {
    [
        sheet("checking") { .reviewing(count: 3) },
        sheet("confirm") {
            run(
                PictureTrashService(verdicts: [
                    "Screen recordings.zip": .needsConfirmation([library])
                ]), [harbour, orchard, recordings], confirm: false
            ).0.phase
        },
        sheet("confirm-one") {
            run(PictureTrashService(), [longName], confirm: false).0.phase
        },
        sheet("confirm-mixed") {
            run(
                PictureTrashService(verdicts: [
                    "Sketchpad.app": .needsConfirmation([running, locked]),
                    "virtual machine.img": .blocked(.locked),
                ]), [sketchpad, diskImage, ["Film Archive", "Projects"], harbour], confirm: false
            ).0.phase
        },
        sheet("confirm-blocked") {
            run(
                PictureTrashService(verdicts: [
                    "Film Archive": .blocked(.protectedFolder),
                    "virtual machine.img": .blocked(.notVerified(.changedSinceScan)),
                ]), [["Film Archive"], diskImage], confirm: false
            ).0.phase
        },
        sheet("confirm-many") {
            run(
                PictureTrashService(),
                [
                    harbour, orchard, recordings, sketchpad, diskImage, longName,
                    ["Workshop", "Mail export"], ["Workshop", "shortcut"],
                    ["Workshop", "disk image (linked).dmg"], ["Workshop", "Build caches"],
                ], confirm: false
            ).0.phase
        },
        sheet("confirm-many-mixed") {
            run(
                PictureTrashService(verdicts: [
                    "shortcut": .needsConfirmation([locked]),
                    "virtual machine.img": .blocked(.locked),
                ]),
                [
                    harbour, orchard, recordings, sketchpad, diskImage, longName,
                    ["Workshop", "Mail export"], ["Workshop", "shortcut"],
                ], confirm: false
            ).0.phase
        },
        sheet("confirm-holding") {
            run(
                PictureTrashService(verdicts: ["Harbour.mov": .blocked(.notOwned)]),
                [["Film Archive", "Projects"], harbour, sketchpad], confirm: false
            ).0.phase
        },
        sheet("moving") { .moving(count: 3) },
        result(
            "partial",
            PictureTrashService(outcomes: [
                "Orchard.mov": .notMoved(.blocked(.notVerified(.changedSinceScan)))
            ]), [harbour, orchard, recordings]),
        result("moved", PictureTrashService(), [harbour, recordings]),
        result(
            "failures",
            PictureTrashService(outcomes: [
                "Harbour.mov": .notMoved(.failed(.permissionDenied)),
                "Orchard.mov": .notMoved(.needsConfirmation([locked])),
                "Screen recordings.zip": .notMoved(.failed(.noTrashOnVolume)),
            ]), [harbour, orchard, recordings]),
        result(
            "unclear",
            PictureTrashService(outcomes: [
                "Harbour.mov": .uncertain(
                    lastKnown: URL(filePath: "/Made Up Trash/Harbour.mov")),
                "Orchard.mov": .otherItemInTrash(
                    at: URL(filePath: "/Made Up Trash/Orchard.mov"), .oldPathOccupied),
                "Screen recordings.zip": .otherItemPutBack,
                "virtual machine.img": .notMoved(.stoppedEarlier),
            ]), [harbour, orchard, recordings, diskImage]),
        afterMove("root", size: CGSize(width: 980, height: 700), []),
        afterMove("smallest", size: CGSize(width: 900, height: 520), [orchard]),
        afterMove(
            "several", size: CGSize(width: 980, height: 640),
            [["Workshop", "disk image (linked).dmg"], diskImage, sketchpad]),
        // Okunamayanlar listesi taşımadan sonraki şeritle birlikte; okunamayan satırda komut
        // The unread list with the strip after a move; the command on an unread row
        afterMove("unread-list", size: CGSize(width: 980, height: 700), []) {
            $0.isUnreadListShown = true
        },
        afterMove("unread-row", size: CGSize(width: 980, height: 760), []) {
            $0.reveal(Sample.tree.node(path: ["Workshop", "Locked notes"]))
        },
        Picture(name: "trash-list-view-only") {
            let tree = Sample.tree
            let browser = BrowserModel(
                tree: tree, rootName: "Spare disk", viewOnly: .format("exFAT"))
            openBoth(browser)
            browser.select(.item(tree.node(path: ["Film Archive"])))
            return AnyView(
                BrowseView(
                    browser: browser, reveal: Reveal { _ in false }, backToStart: {}, rescan: {},
                    trash: TrashCommand(refusal: { browser.selectionRefusal })))
        },
    ]
}
