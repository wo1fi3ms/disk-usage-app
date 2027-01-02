import ChartLayout
import Foundation
import LeasedAccess
import ScanCore
import Synchronization
import TestSupport
import Testing
import TrashCore
import VolumeInfo

@testable import BrowseCore

/// Geçici bir fixture klasörünün gerçek taraması ve diske dokunmayan taşıma servisi. Hiçbir şey
/// hiçbir yere taşınmaz.
///
/// A real scan of a temporary fixture folder with a service that does not touch the disk. Nothing
/// is moved anywhere.
@MainActor
private struct Harness {
    let fixture: FixtureTree
    let session: SessionModel
    let service: FakeTrashService
    let browser: BrowserModel
    let mounts: MountTable

    nonisolated static let volume = "/Volumes/Made Up"

    init(
        verdict: @escaping @Sendable (String) -> TrashVerdict = { _ in .allowed },
        outcome: @escaping @Sendable (String) -> TrashOutcome = moved,
        build: (FixtureTree) throws -> Void = standardFiles
    ) async throws {
        DatalessPolicy.disableDownloads()
        let fixture = try FixtureTree()
        try build(fixture)
        let service = FakeTrashService(verdict: verdict, outcome: outcome)
        let mounts = MountTable()
        var environment = SessionEnvironment()
        environment.trash = service
        environment.measure = { _ in nil }
        environment.mountPoints = { mounts.all }
        let root = fixture.root
        environment.inspect = { _ in
            ScanTarget(
                path: root,
                volume: VolumeLocation(mountPoint: Harness.volume, isLocal: true))
        }
        let session = SessionModel(environment: environment)
        session.open(.forTesting(directory: fixture.url), title: "Made Up")
        await session.work?.value
        self.fixture = fixture
        self.service = service
        self.session = session
        self.mounts = mounts
        browser = try #require(session.browser)
    }

    func node(_ path: String) throws -> NodeID {
        var current = browser.tree.root
        for name in path.split(separator: "/") {
            current = try #require(
                browser.tree.children(of: current).first {
                    browser.tree.name(of: $0) == String(name)
                })
        }
        return current
    }

    func path(_ relative: String) -> String { fixture.path(relative) }

    func select(_ paths: String...) throws {
        let rows = try paths.map { RowID.item(try node($0)) }
        browser.select(rows, lead: rows[0])
    }

    /// Onay penceresine kadar / Up to the confirmation
    func review() async throws -> TrashConfirmation {
        session.requestTrash()
        await session.trash.work?.value
        return try #require(confirmation)
    }

    func confirmAndWait() async throws -> TrashResult {
        session.trash.confirm()
        await session.trash.work?.value
        return try #require(result)
    }

    var confirmation: TrashConfirmation? {
        if case .confirming(let confirmation) = session.trash.phase { confirmation } else { nil }
    }

    var result: TrashResult? {
        if case .finished(let result) = session.trash.phase { result } else { nil }
    }

    var isIdle: Bool {
        if case .idle = session.trash.phase { true } else { false }
    }

    func size(_ path: String) throws -> UInt64 {
        browser.tree.sizes(of: try node(path)).allocated
    }

    var rootSize: UInt64 { browser.tree.sizes(of: browser.tree.root).allocated }

    func contains(_ node: NodeID) -> Bool {
        (browser.tree as? any RemovableTree)?.contains(node) ?? false
    }
}

private func moved(_ path: String) -> TrashOutcome {
    .moved(
        to: URL(filePath: "/made-up-trash").appending(path: (path as NSString).lastPathComponent))
}

private func standardFiles(_ fixture: FixtureTree) throws {
    try fixture.directory("Projects")
    try fixture.file("Projects/harbour.mov", size: 900_000)
    try fixture.file("Projects/orchard.mov", size: 500_000)
    try fixture.directory("Exports")
    try fixture.file("Exports/one.zip", size: 300_000)
    try fixture.file("notes.txt", size: 100_000)
}

/// Çağrıyı test bırakana dek tutar / Holds the call until the test lets go
private final class Gate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let entries = Atomic(0)

    func wait() {
        entries.add(1, ordering: .sequentiallyConsistent)
        _ = semaphore.wait(timeout: .now() + 30)
    }

    var isEntered: Bool { entries.load(ordering: .sequentiallyConsistent) > 0 }

    func open(_ times: Int = 8) {
        for _ in 0..<times {
            semaphore.signal()
        }
    }
}

// MARK: Başarı ve onay / Success and confirmation

@MainActor
@Test func nothingMovesUntilConfirmedAndTheListFollows() async throws {
    let harness = try await Harness()
    try harness.select("Projects/harbour.mov", "notes.txt")
    let harbour = try harness.node("Projects/harbour.mov")
    let notes = try harness.node("notes.txt")
    let sizes = (
        harbour: try harness.size("Projects/harbour.mov"), notes: try harness.size("notes.txt"),
        projects: try harness.size("Projects"), root: harness.rootSize
    )

    let confirmation = try await harness.review()
    #expect(harness.service.requestedPaths.isEmpty)
    #expect(confirmation.movable.map(\.item.name) == ["harbour.mov", "notes.txt"])
    #expect(confirmation.movable.map(\.item.location) == [["Made Up", "Projects"], ["Made Up"]])
    #expect(confirmation.movable.map(\.item.size) == [sizes.harbour, sizes.notes])
    #expect(confirmation.total.bytes == sizes.harbour + sizes.notes)
    #expect(confirmation.blocked.isEmpty)
    // Kendi blokları olan yeni dosyalar: boşalacak alan diskten okunur
    // New files with blocks of their own: the space to be freed is read from disk
    #expect(confirmation.freedAtLeast > 0)
    #expect(confirmation.freedAtLeast <= confirmation.total.bytes)

    let result = try await harness.confirmAndWait()
    #expect(
        harness.service.requestedPaths
            == [harness.path("Projects/harbour.mov"), harness.path("notes.txt")])
    #expect(result.entries(.moved).count == 2)
    #expect(result.movedTotal.bytes == sizes.harbour + sizes.notes)
    #expect(!result.needsRescan)
    #expect(!harness.contains(harbour))
    #expect(!harness.contains(notes))
    #expect(try harness.size("Projects") == sizes.projects - sizes.harbour)
    #expect(harness.rootSize == sizes.root - sizes.harbour - sizes.notes)
    #expect(harness.browser.movedCount == 2)
    #expect(harness.browser.movedSize == sizes.harbour + sizes.notes)
    #expect(harness.browser.treeRevision == 1)
    // Seçim giden öğenin klasörüne çıkar; açık klasörler açık kalır
    // The selection moves up to the folder of what went; open folders stay open
    #expect(harness.browser.selectedRows == [harness.browser.selection])

    harness.session.trash.dismiss()
    #expect(harness.isIdle)
}

@MainActor
@Test func anOrdinaryFailureLeavesTheItemInPlace() async throws {
    let harness = try await Harness(outcome: { path in
        path.hasSuffix("notes.txt") ? .notMoved(.failed(.permissionDenied)) : moved(path)
    })
    try harness.select("Projects/harbour.mov", "notes.txt")
    let notes = try harness.node("notes.txt")
    _ = try await harness.review()
    let result = try await harness.confirmAndWait()
    #expect(result.entries(.moved).map(\.item.name) == ["harbour.mov"])
    #expect(result.entries(.notMoved).map(\.item.name) == ["notes.txt"])
    #expect(!result.needsRescan)
    #expect(result.toReviewAgain.isEmpty)
    #expect(harness.contains(notes))
    #expect(harness.browser.movedCount == 1)
}

@MainActor
@Test func blockedItemsAreListedAndNeverMoved() async throws {
    let harness = try await Harness(verdict: { path in
        path.hasSuffix("notes.txt") ? .blocked(.locked) : .allowed
    })
    try harness.select("Projects/harbour.mov", "notes.txt")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.map(\.item.name) == ["harbour.mov"])
    #expect(confirmation.blocked.map(\.reason) == [.locked])
    #expect(confirmation.total.bytes == (try harness.size("Projects/harbour.mov")))
    let result = try await harness.confirmAndWait()
    #expect(harness.service.requestedPaths == [harness.path("Projects/harbour.mov")])
    #expect(result.entries(.notMoved).map(\.item.name) == ["notes.txt"])
}

@MainActor
@Test func withEverythingBlockedNothingCanBeConfirmed() async throws {
    let harness = try await Harness(verdict: { _ in .blocked(.systemProtected) })
    try harness.select("Projects", "notes.txt")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.isEmpty)
    #expect(confirmation.blocked.count == 2)
    #expect(confirmation.freedAtLeast == 0)
    harness.session.trash.confirm()
    #expect(harness.confirmation != nil)
    #expect(harness.service.requestedPaths.isEmpty)
    harness.session.trash.cancel()
    #expect(harness.isIdle)
}

@MainActor
@Test func concernsAreShownAndConfirmedWithTheItem() async throws {
    let concern = Concern(kind: .runningApplication, count: 2, examples: ["Sketchpad"])
    let harness = try await Harness(verdict: { _ in .needsConfirmation([concern]) })
    try harness.select("Exports")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.map(\.concerns) == [[concern]])
    _ = try await harness.confirmAndWait()
    #expect(harness.service.requestedPaths == [harness.path("Exports")])
}

@MainActor
@Test func anItemWithAWarningIsListedFirst() async throws {
    let concern = Concern(kind: .locked, count: 1, examples: ["locked.db"])
    let harness = try await Harness(verdict: { path in
        path.hasSuffix("notes.txt") ? .needsConfirmation([concern]) : .allowed
    })
    try harness.select("Projects/harbour.mov", "notes.txt")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.map(\.item.name) == ["notes.txt", "harbour.mov"])
}

@MainActor
@Test func anUnclearOutcomeIsListedFirst() async throws {
    let harness = try await Harness(outcome: { path in
        path.hasSuffix("notes.txt")
            ? .uncertain(lastKnown: nil) : .moved(to: URL(filePath: "/Made Up Trash"))
    })
    try harness.select("Projects/harbour.mov", "notes.txt")
    _ = try await harness.review()
    let result = try await harness.confirmAndWait()
    #expect(result.entries.map(\.item.name) == ["notes.txt", "harbour.mov"])
}

// MARK: Vazgeçme / Cancelling

@MainActor
@Test func cancellingTheConfirmationMovesNothing() async throws {
    let harness = try await Harness()
    try harness.select("notes.txt")
    _ = try await harness.review()
    harness.session.trash.cancel()
    #expect(harness.isIdle)
    // Vazgeçilen onay sonradan uygulanamaz / A withdrawn confirmation cannot be applied later
    harness.session.trash.confirm()
    #expect(harness.isIdle)
    #expect(harness.service.requestedPaths.isEmpty)
    #expect(harness.contains(try harness.node("notes.txt")))
}

@MainActor
@Test func aReviewGivenUpBringsNoConfirmation() async throws {
    let gate = Gate()
    let harness = try await Harness(verdict: { _ in
        gate.wait()
        return .allowed
    })
    try harness.select("notes.txt")
    harness.session.requestTrash()
    #expect(await eventually { gate.isEntered })
    let review = harness.session.trash.work
    harness.session.trash.confirm()
    harness.session.trash.cancel()
    gate.open()
    await review?.value
    #expect(harness.isIdle)
    #expect(harness.service.requestedPaths.isEmpty)
}

// MARK: Belirsiz ve değişen / Uncertain and changed

@MainActor
@Test(
    arguments: [
        TrashOutcome.uncertain(lastKnown: nil),
        .otherItemInTrash(at: URL(filePath: "/made-up-trash/x"), .oldPathOccupied),
        .otherItemPutBack,
        .notMoved(.blocked(.notVerified(.changedSinceScan))),
        .notMoved(.blocked(.notVerified(.missing))),
    ])
func anUnclearOrChangedItemAsksForANewScan(_ outcome: TrashOutcome) async throws {
    let harness = try await Harness(outcome: { _ in outcome })
    try harness.select("notes.txt")
    let notes = try harness.node("notes.txt")
    _ = try await harness.review()
    let result = try await harness.confirmAndWait()
    #expect(result.needsRescan)
    #expect(result.entries(.moved).isEmpty)
    // Taşındığı doğrulanmayan öğe listede kalır / An item not verified as moved stays listed
    #expect(harness.contains(notes))
    #expect(harness.browser.movedCount == 0)

    harness.session.rescanAfterTrash()
    #expect(harness.isIdle)
    await harness.session.work?.value
    #expect(harness.session.browser !== harness.browser)
}

@MainActor
@Test func newReasonsAfterTheConfirmationAreReviewedAgain() async throws {
    let found = Concern(kind: .locked, count: 1, examples: ["one.zip"])
    let attempts = Atomic(0)
    let harness = try await Harness(outcome: { path in
        attempts.add(1, ordering: .relaxed).newValue == 1
            ? .notMoved(.needsConfirmation([found])) : moved(path)
    })
    try harness.select("Exports")
    _ = try await harness.review()
    let first = try await harness.confirmAndWait()
    #expect(first.toReviewAgain == [try harness.node("Exports")])
    #expect(first.entries.map(\.newConcerns) == [[found]])

    harness.session.reviewTrashAgain()
    await harness.session.trash.work?.value
    // Yeniden inceleme de onay ister / The new review asks for a confirmation as well
    #expect(harness.confirmation?.movable.map(\.item.name) == ["Exports"])
    #expect(harness.service.requestedPaths.count == 1)
    let second = try await harness.confirmAndWait()
    #expect(second.entries(.moved).count == 1)
}

// MARK: Tek iş / One at a time

@MainActor
@Test func nothingElseStartsWhileAMoveRuns() async throws {
    let gate = Gate()
    let harness = try await Harness(outcome: { path in
        gate.wait()
        return moved(path)
    })
    try harness.select("notes.txt")
    _ = try await harness.review()
    harness.session.trash.confirm()
    #expect(harness.session.trash.isMoving)
    #expect(await eventually { gate.isEntered })

    #expect(harness.session.trashRefusal == .busy)
    #expect(!harness.session.canRescan)
    #expect(!harness.session.canChooseLocation)
    harness.session.isGuideShown = true
    #expect(!harness.session.isGuideShown)
    harness.session.trash.confirm()
    harness.session.trash.cancel()
    harness.session.trash.dismiss()
    harness.session.requestTrash()
    harness.session.rescan()
    harness.session.backToStart()
    let other = lease("/made-up-other")
    harness.session.open(other, title: nil)
    #expect((try? other.location()) == nil)
    #expect(harness.session.trash.isMoving)
    #expect(harness.session.browser === harness.browser)

    gate.open()
    await harness.session.trash.work?.value
    #expect(harness.result != nil)
    #expect(harness.service.requestedPaths == [harness.path("notes.txt")])
}

/// Başlangıca gidip dönmek taşınanları geri getirmez ve sonraki taşıma yine incelemeden geçer
/// Going to the start and back does not bring the moved items back, and a later move is reviewed
/// again
@MainActor
@Test func movedItemsStayGoneAfterTheStartScreen() async throws {
    let harness = try await Harness()
    let notes = try harness.node("notes.txt")
    try harness.select("notes.txt")
    _ = try await harness.review()
    _ = try await harness.confirmAndWait()
    harness.session.backToStart()
    // Pencere açıkken ayrılınmaz / The screen is not left while the sheet is up
    #expect(harness.session.browser === harness.browser)
    #expect(!harness.session.canReturnToResult)
    harness.session.trash.dismiss()

    harness.session.backToStart()
    #expect(harness.session.keptResult === harness.browser)
    harness.session.backToResult()

    #expect(harness.session.browser === harness.browser)
    #expect(!harness.contains(notes))
    #expect(harness.browser.movedCount == 1)
    try harness.select("Exports")
    _ = try await harness.review()
    _ = try await harness.confirmAndWait()
    #expect(harness.browser.movedCount == 2)
    #expect(harness.service.requestedPaths == [harness.path("notes.txt"), harness.path("Exports")])
}

// MARK: Disk ayrılması / Ejection

@MainActor
@Test func aDiskEjectedDuringTheReviewWithdrawsIt() async throws {
    let gate = Gate()
    let harness = try await Harness(verdict: { _ in
        gate.wait()
        return .allowed
    })
    try harness.select("notes.txt")
    harness.session.requestTrash()
    #expect(await eventually { gate.isEntered })
    let review = harness.session.trash.work
    harness.mounts.remove(Harness.volume)
    harness.session.volumeDidUnmount(Harness.volume)
    gate.open()
    await review?.value
    #expect(harness.isIdle)
    #expect(harness.session.problem == .diskEjected)
    #expect(harness.service.requestedPaths.isEmpty)
}

@MainActor
@Test func aDiskEjectedAtTheConfirmationWithdrawsIt() async throws {
    let harness = try await Harness()
    try harness.select("notes.txt")
    _ = try await harness.review()
    harness.session.volumeDidUnmount(Harness.volume)
    #expect(harness.isIdle)
    harness.session.trash.confirm()
    #expect(harness.service.requestedPaths.isEmpty)
}

@MainActor
@Test func aDiskEjectedDuringTheMoveKeepsTheResult() async throws {
    let gate = Gate()
    let harness = try await Harness(outcome: { _ in
        gate.wait()
        return .notMoved(.blocked(.notVerified(.accessEnded)))
    })
    try harness.select("notes.txt")
    _ = try await harness.review()
    harness.session.trash.confirm()
    #expect(await eventually { gate.isEntered })
    harness.session.volumeDidUnmount(Harness.volume)
    #expect(harness.session.problem == .diskEjected)
    #expect(harness.session.trash.isMoving)
    gate.open()
    await harness.session.trash.work?.value
    #expect(harness.result?.entries(.notMoved).count == 1)
    // Yeni tarama sunulamaz; istense de sonuç kapanmaz
    // No new scan can be offered; asked for all the same, the result does not close
    #expect(!harness.session.canFollowUpTrash)
    harness.session.rescanAfterTrash()
    harness.session.reviewTrashAgain()
    #expect(harness.result != nil)
    harness.session.trash.dismiss()
    #expect(harness.isIdle)
}

// MARK: Engellenen öğe ve çıkış / Blocked items and quitting

@MainActor
@Test func aFolderHoldingABlockedSelectedItemStays() async throws {
    let harness = try await Harness(verdict: { path in
        path.hasSuffix("orchard.mov") ? .blocked(.notOwned) : .allowed
    })
    try harness.select("Projects", "Projects/orchard.mov", "notes.txt")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.map(\.item.name) == ["notes.txt"])
    #expect(confirmation.enclosed.isEmpty)
    #expect(Set(confirmation.blocked.map(\.item.name)) == ["Projects", "orchard.mov"])
    #expect(
        confirmation.blocked.first { $0.item.name == "Projects" }?.holding == "orchard.mov")
    let result = try await harness.confirmAndWait()
    #expect(harness.service.requestedPaths == [harness.path("notes.txt")])
    #expect(result.entries(.notMoved).count == 2)
}

@MainActor
@Test func beingInsideAPackageDoesNotHoldTheFolderBack() async throws {
    let harness = try await Harness(verdict: { path in
        path.hasSuffix("orchard.mov") ? .blocked(.insidePackage) : .allowed
    })
    try harness.select("Projects", "Projects/orchard.mov")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.map(\.item.name) == ["Projects"])
    #expect(confirmation.blocked.isEmpty)
}

@MainActor
@Test func theAppIsNotQuitDuringAMoveOrOverAnUnclearResult() async throws {
    let gate = Gate()
    let harness = try await Harness(outcome: { _ in
        gate.wait()
        return .uncertain(lastKnown: nil)
    })
    try harness.select("notes.txt")
    _ = try await harness.review()
    #expect(!harness.session.trash.blocksQuit)
    #expect(harness.session.restartCost == .losesResult)
    harness.session.trash.confirm()
    #expect(await eventually { gate.isEntered })
    #expect(harness.session.trash.blocksQuit)
    // Yeniden başlatma da aynı kurala uyar / A restart obeys the same rule
    #expect(harness.session.restartCost == .refused)
    gate.open()
    await harness.session.trash.work?.value
    #expect(harness.session.trash.blocksQuit)
    #expect(harness.session.restartCost == .refused)
    harness.session.trash.dismiss()
    #expect(!harness.session.trash.blocksQuit)
    #expect(harness.session.restartCost == .losesResult)
}

// MARK: Seçim / Selection

@MainActor
@Test func aChildSelectedWithItsFolderGoesWithIt() async throws {
    let harness = try await Harness()
    try harness.select("Projects", "Projects/orchard.mov")
    #expect(harness.browser.multipleSelection?.count == 2)
    #expect(harness.browser.multipleSelection?.size == (try harness.size("Projects")))
    let projects = try harness.node("Projects")
    let orchard = try harness.node("Projects/orchard.mov")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.map(\.item.name) == ["Projects"])
    #expect(confirmation.enclosed.map(\.name) == ["orchard.mov"])
    #expect(confirmation.total.bytes == (try harness.size("Projects")))
    let size = try harness.size("Projects")
    _ = try await harness.confirmAndWait()
    #expect(harness.service.requestedPaths == [harness.path("Projects")])
    #expect(!harness.contains(projects))
    #expect(!harness.contains(orchard))
    #expect(harness.browser.movedCount == 1)
    #expect(harness.browser.movedSize == size)
}

@MainActor
@Test func aChildOfABlockedFolderIsStillReviewedOnItsOwn() async throws {
    let harness = try await Harness(verdict: { path in
        path.hasSuffix("Projects") ? .blocked(.protectedFolder) : .allowed
    })
    try harness.select("Projects", "Projects/orchard.mov")
    let confirmation = try await harness.review()
    #expect(confirmation.movable.map(\.item.name) == ["orchard.mov"])
    #expect(confirmation.blocked.map(\.item.name) == ["Projects"])
    #expect(confirmation.enclosed.isEmpty)
}

@MainActor
@Test func closingAFolderDropsWhatIsNoLongerInSight() async throws {
    let harness = try await Harness()
    let projects = try harness.node("Projects")
    harness.browser.setExpanded(projects, true)
    try harness.select("Projects/orchard.mov", "notes.txt")
    harness.browser.setExpanded(projects, false)
    #expect(harness.browser.selectedItems == [try harness.node("notes.txt")])
    #expect(harness.browser.selection == .item(try harness.node("notes.txt")))

    harness.browser.setExpanded(projects, true)
    try harness.select("Projects/orchard.mov", "Projects/harbour.mov")
    harness.browser.setExpanded(projects, false)
    #expect(harness.browser.selectedItems == [projects])
}

@MainActor
@Test func selectingOneRowReplacesTheOthers() async throws {
    let harness = try await Harness()
    try harness.select("Projects", "notes.txt")
    harness.browser.reveal(try harness.node("Exports/one.zip"))
    #expect(harness.browser.selectedItems == [try harness.node("Exports/one.zip")])
    #expect(harness.browser.multipleSelection == nil)
}

// MARK: Komutun kapalı olduğu yerler / Where the command is off

@MainActor
@Test func theRootAndAGroupRowCannotBeMoved() async throws {
    let harness = try await Harness(build: { fixture in
        try standardFiles(fixture)
        for number in 0..<30 {
            try fixture.file("Exports/small \(number)", size: 10)
        }
    })
    let browser = harness.browser
    #expect(harness.session.trashRefusal == .scannedLocation)
    harness.session.requestTrash()
    #expect(harness.isIdle)

    let exports = try harness.node("Exports")
    browser.setExpanded(exports, true)
    browser.select(.group(folder: exports))
    #expect(harness.session.trashRefusal == .groupRow)
    harness.session.requestTrash()
    #expect(harness.isIdle)

    // Seçimdeki tek uygunsuz satır komutu kapatır / One unfit row in the selection turns it off
    browser.select(
        [.item(try harness.node("notes.txt")), .item(browser.tree.root)],
        lead: .item(try harness.node("notes.txt")))
    #expect(harness.session.trashRefusal == .scannedLocation)
    browser.select(.item(try harness.node("notes.txt")))
    #expect(harness.session.trashRefusal == nil)
}

@MainActor
@Test func mountPointsSystemDataAndViewOnlyDisksAreOffByTheTree() {
    let tree = MadeUpTree([
        .folder("Backup", [.mountPoint]),
        .folder("Data", [.mountPoint, .otherSystemData], [.file("swap", 5_000_000)]),
        .file("plain", 1_000),
    ])
    let browser = BrowserModel(tree: tree, rootName: "Made-up")
    browser.select(.item(tree.node("Backup")))
    #expect(browser.selectionRefusal == .mountPoint)
    browser.select(.item(tree.node("Data", "swap")))
    #expect(browser.selectionRefusal == .otherSystemData)
    browser.select(.item(tree.node("plain")))
    #expect(browser.selectionRefusal == nil)

    for (reason, refusal) in [
        (Disk.ViewOnlyReason.format("exFAT"), TrashRefusal.viewOnlyFormat("exFAT")),
        (.readOnly, .readOnlyDisk),
    ] {
        let viewOnly = BrowserModel(tree: tree, rootName: "Made-up", viewOnly: reason)
        viewOnly.select(.item(tree.node("plain")))
        #expect(viewOnly.selectionRefusal == refusal)
    }
}

@MainActor
@Test func withoutAServiceTheCommandIsOff() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    #expect(session.trashRefusal == .busy)
    session.open(lease("/made-up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })
    // Tarama sürerken / While a scan runs
    #expect(session.trashRefusal == .busy)
    starter.scans[0].finish(.success(MadeUpTree([.file("plain", 10)])))
    #expect(await eventually { session.browser != nil })
    #expect(session.trashRefusal == .notAvailable)
}

// MARK: Sabit bağ ve kopya / Hard links and copies

@MainActor
@Test func movingTheCountedLinkOrCopyPassesItsSizeOn() async throws {
    let harness = try await Harness(build: { fixture in
        try fixture.directory("a")
        try fixture.directory("b")
        try fixture.file("a/linked", size: 400_000)
        try fixture.hardLink("b/linked", to: "a/linked")
        try fixture.file("a/original", size: 200_000)
        try fixture.clone("b/copy", of: "a/original")
    })
    let total = harness.rootSize
    let before = (a: try harness.size("a"), b: try harness.size("b"))
    #expect(before.b == 0)
    try harness.select("a")
    let confirmation = try await harness.review()
    // Bağı ve kopyası kalan dosyalar boşalacak diye vaat edilmez
    // Nothing is promised for files with a link or a copy left
    #expect(confirmation.freedAtLeast == 0)
    #expect(confirmation.total.bytes == before.a)
    _ = try await harness.confirmAndWait()
    #expect(try harness.size("b") == before.a)
    #expect(harness.rootSize == total)
    // Boyut kalan adlara geçse de taşınan söylenir / Said as moved although the size passed on
    #expect(harness.browser.movedSize == before.a)

    // Sonraki inceleme katmanın altındaki ağaçtan okur
    // The next review reads through the overlay to the scanned tree
    harness.session.trash.dismiss()
    try harness.select("b")
    let second = try await harness.review()
    #expect(second.total.bytes == before.a)
    // Öteki adlar diskte durur (gerçek taşımada Çöp Sepeti'nde), yani yine bir şey vaat edilmez
    // The other names are still on disk (in the Trash after a real move): still no promise
    #expect(second.freedAtLeast == 0)

    // Elden ele geçen boyut taşınan toplamda bir kez sayılır
    // A size handed from name to name is counted once in the moved total
    _ = try await harness.confirmAndWait()
    #expect(harness.browser.movedCount == 2)
    #expect(harness.browser.movedSize == before.a)
}

@MainActor
@Test func aFolderMovedAfterAnItemInItDoesNotCountThatItemAgain() async throws {
    let harness = try await Harness()
    let size = try harness.size("Projects")
    try harness.select("Projects/orchard.mov")
    _ = try await harness.review()
    _ = try await harness.confirmAndWait()
    harness.session.trash.dismiss()
    try harness.select("Projects")
    _ = try await harness.review()
    _ = try await harness.confirmAndWait()
    #expect(harness.browser.movedCount == 2)
    #expect(harness.browser.movedSize == size)
}

// MARK: İzin rehberi ve okunamayanlar / The access guide and the unread folders

@MainActor
@Test func theUnreadFoldersFollowTheTreeAfterAMoveAndTheListCloses() async throws {
    let harness = try await Harness(build: { fixture in
        try standardFiles(fixture)
        try fixture.directory("Projects/sealed")
        try fixture.restrict("Projects/sealed", mode: 0o000)
        try fixture.directory("Exports/closed")
        try fixture.restrict("Exports/closed", mode: 0o000)
    })
    let browser = harness.browser
    let sealed = browser.tree.path(of: try harness.node("Projects/sealed"))
    let closed = browser.tree.path(of: try harness.node("Exports/closed"))
    let scanned = browser.unread
    #expect(scanned.count == 2)
    browser.isUnreadListShown = true

    let removal = try #require(
        BrowserModel.removal(of: [try harness.node("Projects")], from: browser.tree))
    browser.apply(removal)

    #expect(browser.unread.count == 1)
    #expect(browser.unreadableFolderCount == 1)
    #expect(browser.unread.lists(atOrBelow: closed))
    #expect(!browser.unread.lists(atOrBelow: sealed))
    #expect(!browser.isUnreadListShown)
    // Disk rakamlarının nedenleri taramanınki kalır / The reasons of the figures stay the scan's
    #expect(browser.scannedUnread == scanned)
}

@MainActor
@Test func theRanksUsedToShowAnItemAreWorkedOutAgainAfterAMove() async throws {
    let harness = try await Harness(build: { fixture in
        try fixture.directory("many")
        for number in 0..<300 {
            try fixture.file(String(format: "many/f%03d", number), size: 10)
        }
    })
    let browser = harness.browser
    let many = try harness.node("many")
    // 5 öğe ayrı, gerisi 100'lük sayfalarda / 5 items on their own, the rest in pages of 100
    browser.reveal(try harness.node("many/f104"))
    #expect(browser.pageCount(of: many) == 1)

    let first = try (0..<100).map { RowID.item(try harness.node(String(format: "many/f%03d", $0))) }
    let later = try harness.node("many/f250")
    browser.select(first, lead: first[0])
    _ = try await harness.review()
    _ = try await harness.confirmAndWait()
    #expect(browser.movedCount == 100)

    // Eski sıralarla 3 sayfa açılırdı / With the old ranks 3 pages would be opened
    browser.reveal(later)
    #expect(browser.pageCount(of: many) == 2)
    #expect(browser.selection == .item(later))
}

@MainActor
@Test func theAccessGuideAndTheTrashSheetAreNeverUpTogether() async throws {
    let harness = try await Harness()
    let session = harness.session
    try harness.select("notes.txt")

    session.isGuideShown = true
    #expect(session.trashRefusal == .busy)
    session.requestTrash()
    #expect(harness.isIdle)
    session.isGuideShown = false

    session.requestTrash()
    session.isGuideShown = true  // inceleme / reviewing
    #expect(!session.isGuideShown)
    await session.trash.work?.value
    session.isGuideShown = true  // onay / confirming
    #expect(!session.isGuideShown)
    _ = try await harness.confirmAndWait()
    session.isGuideShown = true  // sonuç / result
    #expect(!session.isGuideShown)
    session.trash.dismiss()
    session.isGuideShown = true
    #expect(session.isGuideShown)
}

@MainActor
@Test func nothingIsMovedWhileTheUnreadListIsInPlaceOfThePanel() async throws {
    let harness = try await Harness()
    try harness.select("Projects", "notes.txt")
    harness.browser.isUnreadListShown = true
    #expect(harness.session.trashRefusal == .unreadListShown)
    harness.session.requestTrash()
    #expect(harness.isIdle)

    // Kalıcı neden listeninkinden önce söylenir / A lasting reason is told before that of the list
    harness.browser.select(.item(harness.browser.tree.root))
    #expect(harness.session.trashRefusal == .scannedLocation)

    try harness.select("notes.txt")
    harness.browser.isUnreadListShown = false
    #expect(harness.session.trashRefusal == nil)
}

// MARK: Grafikten taşıma / Moving from a chart

@MainActor
private func chart(_ kind: ChartKind, _ browser: BrowserModel) -> ChartScene {
    ChartScene.make(
        kind, of: browser, size: CGSize(width: 352, height: 390),
        text: ChartText(
            measure: { CGSize(width: Double($0.count) * 7, height: 15) },
            groupName: { "\($0) smaller items" }, shortGroupName: { "+\($0)" },
            size: { bytes, _ in ["\(bytes)"] }),
        otherDataName: "Other data")
}

private func target(
    in scene: ChartScene, _ matches: @escaping (ChartElement) -> Bool
) throws -> ChartTarget {
    let index = try #require(scene.elements.firstIndex(where: matches))
    return try #require(scene.target(of: index))
}

private func manyFiles(_ fixture: FixtureTree) throws {
    try standardFiles(fixture)
    try fixture.directory("Many")
    for number in 0..<30 {
        try fixture.file("Many/file \(number)", size: 100_000 + number * 10_000)
    }
}

@MainActor
@Test func theCommandMovesTheItemMarkedInAChartAndNotTheSelection() async throws {
    let harness = try await Harness()
    try harness.select("notes.txt")
    let projects = try harness.node("Projects")
    let marked = try target(in: chart(.nodes, harness.browser)) { $0.content == .item(projects) }

    harness.browser.aimChart(marked)
    #expect(harness.session.trashRefusal == nil)
    let confirmation = try await harness.review()

    #expect(confirmation.movable.map(\.item.name) == ["Projects"])
    // Onaydan önce öğe listede de işaretlidir / Before the confirmation the list marks it too
    #expect(harness.browser.selection == .item(projects))
    #expect(harness.browser.selectedRows == [.item(projects)])
    #expect(harness.browser.chartTarget == nil)
    #expect(harness.service.requestedPaths.isEmpty)
}

@MainActor
@Test(arguments: [["notes.txt", "Exports"], ["notes.txt", "Projects"]])
func anItemMarkedInAChartMovesAloneWhateverElseIsSelected(selected: [String]) async throws {
    let harness = try await Harness()
    let rows = try selected.map { RowID.item(try harness.node($0)) }
    harness.browser.select(rows, lead: rows[0])
    let projects = try harness.node("Projects")
    let marked = try target(in: chart(.nodes, harness.browser)) { $0.content == .item(projects) }
    harness.browser.aimChart(marked)

    let confirmation = try await harness.review()

    #expect(confirmation.movable.map(\.item.name) == ["Projects"])
    #expect(harness.browser.selectedRows == [.item(projects)])
}

@MainActor
@Test func aMarkedItemIsNotMovedWhileTheUnreadListIsShown() async throws {
    let harness = try await Harness()
    try harness.select("notes.txt")
    let projects = try harness.node("Projects")
    let marked = try target(in: chart(.nodes, harness.browser)) { $0.content == .item(projects) }
    harness.browser.aimChart(marked)
    harness.browser.isUnreadListShown = true

    #expect(harness.session.trashRefusal == .unreadListShown)
    harness.session.requestTrash()
    harness.session.requestTrash(marked)
    await harness.session.trash.work?.value
    #expect(harness.isIdle)
}

/// Görünümden kaydırılmış işaret taşınmaz; komut seçime de geçmez
/// A mark scrolled out of sight is not moved, and the command does not turn to the selection
@MainActor
@Test func aMarkOutOfSightIsNotMovedAndTheSelectionIsNotTakenInstead() async throws {
    let harness = try await Harness()
    try harness.select("notes.txt")
    let selected = harness.browser.selection
    let projects = try harness.node("Projects")
    var marked = try target(in: chart(.nodes, harness.browser)) { $0.content == .item(projects) }
    marked.isOutOfSight = true
    harness.browser.aimChart(marked)

    #expect(harness.session.trashRefusal == .markOutOfSight)
    harness.session.requestTrash()
    harness.session.requestTrash(marked)
    await harness.session.trash.work?.value
    #expect(harness.isIdle)
    #expect(harness.browser.selection == selected)
    // "Finder'da Göster" seçimi gösterir / "Show in Finder" shows the selection
    #expect(RowID.item(harness.browser.finderNode) == selected)
}

@MainActor
@Test func aGroupAGroupArcAndTheCentreAreNeverMoved() async throws {
    let harness = try await Harness(build: manyFiles)
    // Seçim taşınabilir bir klasördür: ona dönülseydi test görürdü
    // The selection is a folder that can be moved: a fallback to it would show
    try harness.select("Many")
    let many = try harness.node("Many")
    let nodes = chart(.nodes, harness.browser)
    let ring = chart(.ring, harness.browser)
    let isGroup: (ChartElement) -> Bool = {
        if case .group = $0.content { true } else { false }
    }
    let refused: [(ChartTarget, TrashRefusal)] = [
        (try target(in: nodes, isGroup), .groupRow),
        (try target(in: ring, isGroup), .groupRow),
        (try target(in: nodes) { $0.role == .centre }, .chartCentre),
    ]

    for (marked, reason) in refused {
        harness.browser.aimChart(marked)
        #expect(harness.session.trashRefusal == reason)
        harness.session.requestTrash()
        harness.session.requestTrash(marked)
        await harness.session.trash.work?.value
        #expect(harness.isIdle)
        #expect(harness.browser.selection == .item(many))
    }
    // Kökün ortadaki düğümü taranan konumdur / The centre node of the root is the scanned location
    try harness.select("notes.txt")
    let root = try target(in: chart(.nodes, harness.browser)) { $0.role == .centre }
    #expect(harness.session.trashRefusal(for: root) == .scannedLocation)
}

@MainActor
@Test func anOldOrForeignTargetMovesNothing() async throws {
    let harness = try await Harness()
    let other = try await Harness()
    let projects = try harness.node("Projects")
    let old = try target(in: chart(.nodes, harness.browser)) { $0.content == .item(projects) }
    let theirs = try other.node("Projects")
    let foreign = try target(in: chart(.nodes, other.browser)) { $0.content == .item(theirs) }
    #expect(harness.session.trashRefusal(for: foreign) == .notAvailable)

    try harness.select("Exports/one.zip")
    harness.browser.aimChart(old)
    harness.session.requestSelectionTrash()
    await harness.session.trash.work?.value
    _ = try await harness.confirmAndWait()
    harness.session.trash.dismiss()

    // Taşımadan sonra işaret kalkar; eski hedef bir şeye dönüşmez
    // After a move the mark is gone; the old target does not turn into anything
    #expect(harness.browser.chartTarget == nil)
    #expect(harness.session.trashRefusal(for: old) == .notAvailable)
    try harness.select("notes.txt")
    harness.browser.aimChart(old)
    #expect(harness.session.trashRefusal == .notAvailable)
    harness.session.requestTrash()
    await harness.session.trash.work?.value
    #expect(harness.isIdle)
}

@MainActor
@Test func theButtonOfThePanelMovesTheSelectionWhileAChartIsAimed() async throws {
    let harness = try await Harness()
    try harness.select("notes.txt")
    let projects = try harness.node("Projects")
    let marked = try target(in: chart(.nodes, harness.browser)) { $0.content == .item(projects) }
    harness.browser.aimChart(marked)

    harness.session.requestSelectionTrash()
    await harness.session.trash.work?.value

    #expect(harness.confirmation?.movable.map(\.item.name) == ["notes.txt"])
}

@MainActor
@Test func theMenuCommandsActOnAResultWithNoSheetUp() async throws {
    let harness = try await Harness()
    #expect(harness.session.commandBrowser === harness.browser)
    harness.session.isGuideShown = true
    #expect(harness.session.commandBrowser == nil)
    harness.session.isGuideShown = false
    try harness.select("notes.txt")
    _ = try await harness.review()
    #expect(harness.session.commandBrowser == nil)
}
