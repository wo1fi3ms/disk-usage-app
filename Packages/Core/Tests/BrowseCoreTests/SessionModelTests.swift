import FileAccess
import Foundation
import LeasedAccess
import ScanCore
import Synchronization
import Testing
import VolumeInfo

@testable import BrowseCore

private typealias Item = MadeUpTree.Item

private let tree = MadeUpTree([.folder("folder", [], [.file("file", 10)])])

/// Bir konumu tarar ve sonucu gelene kadar bekler / Scans a location and waits for the result
@MainActor
private func browsing(
    _ session: SessionModel, _ starter: FakeStarter, _ path: String = "/made-up",
    tree result: MadeUpTree = tree
) async -> AccessLease {
    let chosen = lease(path)
    let count = starter.scans.count
    session.open(chosen, title: nil)
    _ = await eventually { starter.scans.count > count }
    starter.scans.last?.finish(.success(result))
    await session.work?.value
    return chosen
}

@MainActor @Test func aScanEndsWithTheRootListedAndSelected() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let chosen = lease("/made-up/Projects")

    session.open(chosen, title: nil)
    #expect(session.isScanning)
    #expect(await eventually { session.status?.title == "Projects" })
    #expect(!session.canRescan)
    #expect(await eventually { starter.scans.count == 1 })
    starter.scans[0].finish(.success(tree))
    await session.work?.value

    #expect(session.browser?.rootName == "Projects")
    #expect(session.browser?.selection == .item(tree.root))
    #expect(session.browser?.rootIsDisk == false)
    #expect(session.canRescan)
    #expect(!chosen.isReleased)
}

@MainActor @Test func aDiskScanIsNamedAfterTheDisk() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    await session.refreshDisks()
    #expect(session.disks.map(\.name) == ["Made-up HD"])

    await session.scanDisk(session.disks[0])
    #expect(await eventually { starter.scans.count == 1 })
    #expect(session.status?.title == "Made-up HD")
    starter.scans[0].finish(.success(tree))
    await session.work?.value

    #expect(session.browser?.rootName == "Made-up HD")
    #expect(session.browser?.rootIsDisk == true)
}

@MainActor @Test func progressIsShownWithoutAPercentageForAFolder() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    session.open(lease("/made-up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })
    let scan = starter.scans[0]

    scan.send(items: 12, bytes: 500, folder: "/made-up/one/two")
    #expect(await eventually { session.status?.items == 12 })
    #expect(session.status?.bytes == 500)
    #expect(session.status?.folder == ["one", "two"])
    #expect(session.status?.fraction == nil)

    scan.send(items: 20, bytes: 900, folder: "", isMerging: true)
    #expect(await eventually { session.status?.isFinishing == true })
    #expect(session.status?.folder == ["one", "two"])
    session.cancel()
}

@MainActor @Test func theShareOfAWholeVolumeIsCapped() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    session.open(lease("/"), title: "Disk")
    #expect(await eventually { starter.scans.count == 1 })

    starter.scans[0].send(items: 1, bytes: 620, folder: "/Library", used: 1_000)
    #expect(await eventually { session.status?.fraction == 0.62 })
    #expect(session.status?.folder == ["Library"])
    // Klonlar kullanımı aşırtabilir / Clones can pass what is used
    starter.scans[0].send(items: 2, bytes: 1_200, folder: "/Library", used: 1_000)
    #expect(await eventually { session.status?.fraction == ScanStatus.fractionCap })
    session.cancel()
}

@MainActor @Test func valuesOfAnOldScanNumberAreDropped() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    session.open(lease("/made-up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })

    starter.scans[0].send(scan: 99, items: 1_000, bytes: 1_000, folder: "/made-up")
    starter.scans[0].send(items: 7, bytes: 7, folder: "/made-up")

    #expect(await eventually { session.status?.items != 0 })
    #expect(session.status?.items == 7)
    session.cancel()
}

@MainActor @Test func cancelReturnsToTheStartAtOnce() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let chosen = lease("/made-up")
    session.open(chosen, title: nil)
    #expect(await eventually { starter.scans.count == 1 })
    let work = session.work

    session.cancel()

    #expect(session.isAtStart)
    #expect(starter.scans[0].cancelCount == 1)
    #expect(chosen.isReleased)
    // Geç gelen sonuç ekranı değiştirmez / A late result does not change the screen
    starter.scans[0].finish(.success(tree))
    await work?.value
    #expect(session.isAtStart)
    #expect(!session.canRescan)
}

@MainActor @Test func cancelBeforeTheScanHasStartedStartsNone() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    session.open(lease("/made-up"), title: nil)
    let work = session.work

    session.cancel()
    await work?.value

    #expect(session.isAtStart)
    #expect(starter.scans.isEmpty)
}

@MainActor @Test func aChoiceDuringARunningScanIsNotTaken() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter, picker: "/made-up/third"))
    let first = lease("/made-up/first")
    session.open(first, title: nil)
    #expect(await eventually { starter.scans.count == 1 })

    // Reddedilecek bir bırakma süren taramayı yok etmez
    // A drop that would be refused does not destroy the running scan
    let second = lease("/made-up/notes.txt")
    session.open(second, title: nil)
    await session.chooseFolder()

    #expect(second.isReleased)
    #expect(!first.isReleased)
    #expect(starter.scans[0].cancelCount == 0)
    #expect(starter.scans.count == 1)
    starter.scans[0].finish(.success(tree))
    await session.work?.value
    #expect(session.browser?.rootName == "first")
}

@MainActor @Test func aNetworkVolumeIsRefusedBeforeAnyScan() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let chosen = lease("/Volumes/Server/share")

    session.open(chosen, title: nil)
    await session.work?.value

    #expect(session.problem == .networkVolume)
    #expect(starter.scans.isEmpty)
    #expect(chosen.isReleased)
    #expect(!session.canRescan)
}

@MainActor
@Test(arguments: [
    ("/made-up/notes.txt", Problem.notAFolder), ("/gone/folder", Problem.folderGone),
])
func aLocationThatCannotBeScannedSaysWhy(path: String, problem: Problem) async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))

    session.open(lease(path), title: nil)
    await session.work?.value

    #expect(session.problem == problem)
    #expect(starter.scans.isEmpty)
}

@MainActor @Test func aRefusedChoiceKeepsTheResultAtHand() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let first = await browsing(session, starter)
    let browser = session.browser

    session.open(lease("/made-up/notes.txt"), title: nil)
    await session.work?.value
    #expect(session.problem == .notAFolder)
    #expect(session.keptResult === browser)
    #expect(!first.isReleased)

    session.backToResult()
    #expect(session.browser === browser)
    #expect(session.keptResult == nil)
    #expect(session.canRescan)
}

@MainActor @Test func anAcceptedChoiceLetsTheEarlierResultGo() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let first = await browsing(session, starter)
    weak let browser = session.browser

    session.open(lease("/made-up/next"), title: nil)
    #expect(await eventually { starter.scans.count == 2 })

    #expect(first.isReleased)
    #expect(session.keptResult == nil)
    #expect(browser == nil)
    session.cancel()
}

/// `/slow` ile başlayan konumlara `gate` açılana kadar yanıt gelmez
/// Locations starting with `/slow` are not answered before `gate` opens
private func slowEnvironment(
    _ starter: FakeStarter, gate: DispatchSemaphore
) -> SessionEnvironment {
    var environment = fakeEnvironment(starter)
    let inspect = environment.inspect
    environment.inspect = { path in
        if path.hasPrefix("/slow") {
            gate.wait()
        }
        return inspect(path)
    }
    return environment
}

@MainActor @Test func aSecondChoiceWhileOneIsLookedAtKeepsTheShownResultAndItsLease() async {
    let starter = FakeStarter()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(environment: slowEnvironment(starter, gate: gate))
    let shown = await browsing(session, starter)
    let browser = session.browser
    let slow = lease("/slow/folder")

    session.open(slow, title: nil)
    let slowWork = session.work
    // Görünen sonuç yeni konumu taramaz / The result on screen does not scan the new location
    #expect(!session.canRescan)
    session.open(lease("/made-up/notes.txt"), title: nil)
    await session.work?.value
    gate.signal()
    await slowWork?.value

    #expect(session.problem == .notAFolder)
    #expect(slow.isReleased)
    #expect(!shown.isReleased)
    session.backToResult()
    #expect(session.browser === browser)
    session.rescan()
    #expect(await eventually { starter.scans.count == 2 })
    #expect(starter.leases[1] === shown)
    session.cancel()
}

@MainActor @Test func ejectingTheShownDiskWhileAChoiceIsLookedAtDropsTheTree() async {
    let starter = FakeStarter()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(environment: slowEnvironment(starter, gate: gate))
    let shown = await browsing(session, starter, "/Volumes/Made Up/photos")
    weak let browser = session.browser

    session.open(lease("/slow/folder"), title: nil)
    session.volumeDidUnmount("/Volumes/Made Up")

    #expect(browser == nil)
    #expect(shown.isReleased)
    #expect(session.isScanning)
    session.cancel()
    gate.signal()
}

@MainActor @Test func aChoiceStillBeingLookedAtCanBeTakenBack() async {
    let starter = FakeStarter()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(environment: slowEnvironment(starter, gate: gate))
    let shown = await browsing(session, starter)
    let browser = session.browser
    let slow = lease("/slow/folder")

    session.open(slow, title: nil)
    let slowWork = session.work
    #expect(session.isLookingAtChoice)
    session.cancel()
    gate.signal()
    await slowWork?.value

    #expect(!session.isLookingAtChoice)
    #expect(session.browser === browser)
    #expect(slow.isReleased)
    #expect(!shown.isReleased)
    #expect(session.canRescan)
    #expect(starter.scans.count == 1)
}

@MainActor @Test func renamingTheDiskDropsItsResult() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let chosen = await browsing(session, starter, "/Volumes/Made Up/photos")

    session.volumeDidRename(from: "/Volumes/Another")
    #expect(session.browser != nil)
    session.volumeDidRename(from: "/Volumes/Made Up/")

    #expect(session.problem == .diskRenamed)
    #expect(chosen.isReleased)
    #expect(!session.canRescan)
}

@MainActor @Test func oneDiskListIsAskedForAtATime() async {
    let gate = DispatchSemaphore(value: 0)
    let calls = Mutex(0)
    var environment = fakeEnvironment(FakeStarter())
    let newest = environment.listDisks
    environment.listingTimeLimit = .seconds(3600)
    environment.listDisks = {
        let number = calls.withLock {
            $0 += 1
            return $0
        }
        if number == 1 {
            gate.wait()
            return []
        }
        return newest()
    }
    let session = SessionModel(environment: environment)

    let first = Task { await session.refreshDisks() }
    #expect(await eventually { calls.withLock { $0 } == 1 })
    await session.refreshDisks()
    await session.refreshDisks()
    #expect(calls.withLock { $0 } == 1)
    gate.signal()
    await first.value

    #expect(calls.withLock { $0 } == 2)
    #expect(session.disks.count == 1)
}

@MainActor @Test func goingBackToTheResultTakesTheSlowChoiceBack() async {
    let starter = FakeStarter()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(environment: slowEnvironment(starter, gate: gate))
    let shown = await browsing(session, starter)
    let browser = session.browser
    session.open(lease("/made-up/notes.txt"), title: nil)
    await session.work?.value
    #expect(session.problem == .notAFolder)

    // Ret ekranından yapılan yavaş bir seçim sonucu geri getirir
    // A slow choice made on the refusal brings the result back
    let slow = lease("/slow/folder")
    session.open(slow, title: nil)
    let slowWork = session.work
    #expect(session.isLookingAtChoice)
    #expect(session.browser === browser)

    session.backToResult()
    #expect(!session.isLookingAtChoice)
    gate.signal()
    await slowWork?.value

    #expect(session.browser === browser)
    #expect(slow.isReleased)
    #expect(!shown.isReleased)
    session.rescan()
    #expect(await eventually { starter.scans.count == 2 })
    #expect(starter.leases[1] === shown)
    session.cancel()
}

@MainActor @Test func aChoiceWhileAScanIsStillPreparingIsNotTaken() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let first = lease("/made-up/first")
    session.open(first, title: nil)

    let second = lease("/made-up/second")
    session.open(second, title: nil)

    #expect(second.isReleased)
    #expect(await eventually { starter.scans.count == 1 })
    #expect(starter.leases[0] === first)
    session.cancel()
}

@MainActor @Test func aRenameHeardAfterTheScanEndedIsStillSaid() async {
    let starter = FakeStarter()
    let mounts = MountTable()
    let session = SessionModel(environment: fakeEnvironment(starter, mounts: mounts))
    session.open(lease("/Volumes/Made Up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })
    mounts.remove("/Volumes/Made Up")
    starter.scans[0].finish(.success(tree))
    await session.work?.value
    #expect(session.problem == .diskEjected)

    session.volumeDidRename(from: "/Volumes/Another")
    #expect(session.problem == .diskEjected)
    session.volumeDidRename(from: "/Volumes/Made Up/")

    #expect(session.problem == .diskRenamed)
}

@MainActor @Test func rescanScansTheSameLocationWithTheSameLease() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let chosen = await browsing(session, starter)
    weak let browser = session.browser

    session.rescan()

    #expect(session.status?.title == "")
    #expect(browser == nil)
    #expect(await eventually { starter.scans.count == 2 })
    #expect(starter.leases[1] === chosen)
    #expect(!chosen.isReleased)
    session.cancel()
    #expect(session.isAtStart)
    #expect(chosen.isReleased)
}

@MainActor @Test func backToStartKeepsTheVeryResultAndReturnsToItWithoutAScan() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let before = Date()
    let chosen = await browsing(session, starter)
    let browser = session.browser
    let file = tree.node("folder", "file")
    browser?.reveal(file)

    session.backToStart()

    #expect(session.isAtStart)
    #expect(session.keptResult === browser)
    #expect(!chosen.isReleased)
    #expect(session.canReturnToResult)
    #expect(!session.canRescan)
    #expect(session.restartCost == .losesResult)
    let scannedAt = browser?.scannedAt ?? .distantPast
    #expect(scannedAt >= before && scannedAt <= Date())

    session.backToResult()

    #expect(session.browser === browser)
    #expect(session.browser?.selection == .item(file))
    #expect(session.keptResult == nil)
    #expect(!session.canReturnToResult)
    #expect(!chosen.isReleased)
    #expect(session.canRescan)
    #expect(starter.scans.count == 1)
}

/// Bırakıldığını sayan kira / A lease that counts how often its access ended
private func countedLease(_ path: String, _ ended: CallCount) -> AccessLease {
    .forTesting(directory: URL(filePath: path, directoryHint: .isDirectory)) {
        _ = ended.next()
    }
}

/// Bir konumu tarayıp başlangıca döner / Scans a location and goes back to the start
@MainActor
private func keeping(
    _ session: SessionModel, _ starter: FakeStarter, _ chosen: AccessLease
) async {
    let count = starter.scans.count
    session.open(chosen, title: nil)
    _ = await eventually { starter.scans.count > count }
    starter.scans.last?.finish(.success(tree))
    await session.work?.value
    session.backToStart()
}

@MainActor @Test func theKeptResultGoesOnceWhenTheNextScanStarts() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let ended = CallCount()
    await keeping(session, starter, countedLease("/made-up", ended))
    session.backToResult()
    session.backToStart()
    weak let browser = session.keptResult
    #expect(ended.value == 0)

    session.open(lease("/made-up/next"), title: nil)
    // Başlangıçtan seçilen taranır; eski sonuç ekrana gelmez
    // A choice made on the start screen is scanned; the old result does not come on screen
    #expect(session.isScanning)
    #expect(await eventually { starter.scans.count == 2 })

    #expect(ended.value == 1)
    #expect(session.keptResult == nil)
    #expect(browser == nil)
    session.cancel()
    #expect(session.isAtStart)
    #expect(session.keptResult == nil)
    #expect(!session.canReturnToResult)
    #expect(session.restartCost == .nothing)
    #expect(ended.value == 1)
}

@MainActor @Test func aSecondKeptResultReplacesTheFirst() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let first = CallCount()
    let second = CallCount()
    await keeping(session, starter, countedLease("/made-up/first", first))
    weak let old = session.keptResult

    await keeping(session, starter, countedLease("/made-up/second", second))

    #expect(old == nil)
    #expect(first.value == 1)
    #expect(second.value == 0)
    #expect(session.keptResult != nil)
    session.backToResult()
    #expect(session.browser?.rootName == "second")
}

@MainActor
@Test(arguments: [false, true])
func ejectingOrRenamingTheDiskOnTheStartScreenDropsTheKeptResult(renamed: Bool) async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let ended = CallCount()
    await keeping(session, starter, countedLease("/Volumes/Made Up/photos", ended))
    weak let browser = session.keptResult

    session.volumeDidUnmount("/Volumes/Another")
    #expect(session.keptResult != nil)
    if renamed {
        session.volumeDidRename(from: "/Volumes/Made Up")
    } else {
        session.volumeDidUnmount("/Volumes/Made Up")
    }

    #expect(session.isAtStart)
    #expect(session.keptResult == nil)
    #expect(!session.canReturnToResult)
    #expect(session.restartCost == .nothing)
    #expect(browser == nil)
    #expect(ended.value == 1)
}

@MainActor @Test func aRefusedChoiceFromTheStartScreenLeadsBackToTheKeptResult() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let ended = CallCount()
    await keeping(session, starter, countedLease("/made-up", ended))
    let browser = session.keptResult
    let refused = lease("/made-up/notes.txt")

    session.open(refused, title: nil)
    await session.work?.value

    #expect(session.problem == .notAFolder)
    #expect(refused.isReleased)
    #expect(session.keptResult === browser)
    #expect(session.canReturnToResult)
    // Ret ekranından başlangıca dönmek de sonucu bırakmaz
    // Going to the start from the refusal does not drop the result either
    session.backToStart()
    #expect(session.keptResult === browser)
    #expect(ended.value == 0)
    session.backToResult()
    #expect(session.browser === browser)
    #expect(ended.value == 0)
}

@MainActor @Test func cancellingAChoiceStillLookedAtFromTheStartKeepsTheResult() async {
    let starter = FakeStarter()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(environment: slowEnvironment(starter, gate: gate))
    let ended = CallCount()
    await keeping(session, starter, countedLease("/made-up", ended))
    let browser = session.keptResult
    let slow = lease("/slow/folder")

    session.open(slow, title: nil)
    let slowWork = session.work
    #expect(session.isScanning)
    #expect(!session.canReturnToResult)
    // Tarama henüz başlamadı; kaybedilecek olan saklanan sonuçtur
    // No scan has started yet; what would be lost is the kept result
    #expect(session.restartCost == .losesResult)
    session.cancel()
    gate.signal()
    await slowWork?.value

    #expect(session.isAtStart)
    #expect(session.keptResult === browser)
    #expect(slow.isReleased)
    #expect(ended.value == 0)
    #expect(starter.scans.count == 1)
}

private final class Switch: Sendable {
    private let value = Mutex(false)
    var isOn: Bool { value.withLock { $0 } }
    func turnOn() { value.withLock { $0 = true } }
}

/// Açıklaması henüz görülmemiş ve görülünce hatırlayan ortam. `slow` açıkken konuma `gate`
/// açılana kadar yanıt gelmez; `gone` da açıksa yanıt konumun yok olduğudur.
///
/// An environment where the explanation was not seen yet, and is remembered once it was. With
/// `slow` on, a location is not answered before `gate` opens; with `gone` on too, the answer is
/// that it is not there.
private func unexplainedEnvironment(
    _ starter: FakeStarter, slow: Switch = Switch(), gone: Switch = Switch(),
    gate: DispatchSemaphore = DispatchSemaphore(value: 0)
) -> SessionEnvironment {
    var environment = fakeEnvironment(starter)
    let inspect = environment.inspect
    environment.inspect = { path in
        if slow.isOn {
            gate.wait()
        }
        if gone.isOn {
            return ScanTarget(path: path, volume: nil, failure: ENOENT)
        }
        return inspect(path)
    }
    let explained = Switch()
    environment.introMemory = IntroMemory(
        wasShown: { _ in explained.isOn }, markShown: { _ in explained.turnOn() })
    return environment
}

/// Bir sonucu saklayıp bütün bir disk seçer; açıklamada durur
/// Keeps a result and chooses a whole disk; stops at the explanation
@MainActor
private func explainingOverAKeptResult(
    _ session: SessionModel, _ starter: FakeStarter, kept: CallCount, disk: CallCount
) async {
    await keeping(session, starter, countedLease("/made-up", kept))
    session.open(countedLease("/", disk), title: nil)
    await session.work?.value
}

@MainActor @Test func theExplanationFromTheStartScreenKeepsTheResultUntilTheScan() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: unexplainedEnvironment(starter))
    let kept = CallCount()
    let disk = CallCount()
    await explainingOverAKeptResult(session, starter, kept: kept, disk: disk)
    weak let browser = session.keptResult
    #expect(session.canReturnToResult)

    session.scanAfterExplanation()

    // Konuma yeniden bakılıyor; henüz hiçbir tarama başlamadı
    // The location is looked at again; no scan has started yet
    #expect(session.isScanning)
    #expect(session.keptResult != nil)
    #expect(session.restartCost == .losesResult)
    #expect(kept.value == 0)

    #expect(await eventually { starter.scans.count == 2 })
    #expect(session.keptResult == nil)
    #expect(browser == nil)
    #expect(kept.value == 1)
    #expect(session.restartCost == .losesRunningScan)
    // Başlamış taramanın başarısızlığı dönülecek bir şey bırakmaz
    // A failure of the started scan leaves nothing to go back to
    starter.scans[1].finish(.failure(.systemFailure(code: EIO)))
    await session.work?.value
    #expect(session.problem == .scanFailed(code: EIO))
    #expect(!session.canReturnToResult)
    session.backToStart()
    #expect(session.restartCost == .nothing)
    #expect(kept.value == 1)
    #expect(disk.value == 1)
}

@MainActor @Test func cancellingAfterTheExplanationWhileTheDiskIsLookedAtKeepsTheResult() async {
    let starter = FakeStarter()
    let slow = Switch()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(
        environment: unexplainedEnvironment(starter, slow: slow, gate: gate))
    let kept = CallCount()
    let disk = CallCount()
    await explainingOverAKeptResult(session, starter, kept: kept, disk: disk)
    let browser = session.keptResult

    slow.turnOn()
    session.scanAfterExplanation()
    let slowWork = session.work
    #expect(session.isScanning)
    session.cancel()

    #expect(session.isAtStart)
    #expect(session.keptResult === browser)
    #expect(disk.value == 1)
    gate.signal()
    await slowWork?.value
    #expect(session.isAtStart)
    #expect(starter.scans.count == 1)
    #expect(session.restartCost == .losesResult)
    session.backToResult()
    #expect(session.browser === browser)
    #expect(session.canRescan)
    #expect(kept.value == 0)
    #expect(disk.value == 1)
}

@MainActor @Test func aDiskRefusedAfterTheExplanationKeepsTheResult() async {
    let starter = FakeStarter()
    let slow = Switch()
    let gone = Switch()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(
        environment: unexplainedEnvironment(starter, slow: slow, gone: gone, gate: gate))
    let kept = CallCount()
    let disk = CallCount()
    await explainingOverAKeptResult(session, starter, kept: kept, disk: disk)
    let browser = session.keptResult

    slow.turnOn()
    gone.turnOn()
    session.scanAfterExplanation()
    #expect(session.isScanning)
    #expect(session.restartCost == .losesResult)
    gate.signal()
    await session.work?.value

    #expect(session.problem == .folderGone)
    #expect(session.keptResult === browser)
    #expect(session.canReturnToResult)
    #expect(!session.canRescan)
    #expect(session.restartCost == .losesResult)
    #expect(starter.scans.count == 1)
    #expect(kept.value == 0)
    #expect(disk.value == 1)
    session.backToResult()
    #expect(session.browser === browser)
    #expect(kept.value == 0)
}

@MainActor @Test func ejectingTheNewDiskWhileLookedAtAfterTheExplanationKeepsTheResult() async {
    let starter = FakeStarter()
    let slow = Switch()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(
        environment: unexplainedEnvironment(starter, slow: slow, gate: gate))
    let kept = CallCount()
    let disk = CallCount()
    await keeping(session, starter, countedLease("/made-up", kept))
    session.open(countedLease("/Volumes/Made Up", disk), title: nil)
    await session.work?.value
    let browser = session.keptResult

    slow.turnOn()
    session.scanAfterExplanation()
    let slowWork = session.work
    #expect(session.isScanning)
    session.volumeDidUnmount("/Volumes/Made Up")

    #expect(session.problem == .diskEjected)
    #expect(session.work == nil)
    #expect(slowWork?.isCancelled == true)
    #expect(disk.value == 1)
    gate.signal()
    await slowWork?.value
    #expect(session.problem == .diskEjected)
    #expect(starter.scans.count == 1)
    #expect(session.keptResult === browser)
    #expect(session.canReturnToResult)
    #expect(kept.value == 0)
    #expect(disk.value == 1)
    session.backToResult()
    #expect(session.browser === browser)
    #expect(kept.value == 0)
}

@MainActor @Test func ejectingTheKeptDiskWhileLookedAtAfterTheExplanationLetsTheScanStart() async {
    let starter = FakeStarter()
    let slow = Switch()
    let gate = DispatchSemaphore(value: 0)
    let session = SessionModel(
        environment: unexplainedEnvironment(starter, slow: slow, gate: gate))
    let kept = CallCount()
    let disk = CallCount()
    await keeping(session, starter, countedLease("/Volumes/Made Up/photos", kept))
    session.open(countedLease("/", disk), title: nil)
    await session.work?.value
    weak let browser = session.keptResult

    slow.turnOn()
    session.scanAfterExplanation()
    session.volumeDidUnmount("/Volumes/Made Up")

    #expect(session.isScanning)
    #expect(session.keptResult == nil)
    #expect(browser == nil)
    #expect(kept.value == 1)
    #expect(disk.value == 0)
    gate.signal()
    #expect(await eventually { starter.scans.count == 2 })
    #expect(session.isScanning)
    #expect(disk.value == 0)
    session.cancel()
    #expect(disk.value == 1)
    #expect(kept.value == 1)
}

@MainActor
@Test(arguments: [
    (ScanError.locationUnavailable(code: ENOENT), Problem.folderGone),
    (.locationUnavailable(code: ENOTDIR), .notAFolder),
    (.locationUnavailable(code: ENXIO), .diskEjected),
    (.locationUnavailable(code: ENODEV), .diskEjected),
    (.accessReleased, .scanFailed(code: 0)),
    (.locationUnavailable(code: EIO), .cannotOpen(code: EIO)),
    (.treeTooLarge, .memoryLimit),
    (.systemFailure(code: ENOMEM), .memoryLimit),
    (.systemFailure(code: EMFILE), .scanFailed(code: EMFILE)),
    (.downloadPolicyNotInEffect, .downloadsNotOff),
    (.itemChanged, .scanFailed(code: 0)),
])
func eachScanErrorHasAMessage(error: ScanError, problem: Problem) async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    session.open(lease("/made-up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })

    starter.scans[0].finish(.failure(error))
    await session.work?.value

    #expect(session.problem == problem)
}

@MainActor @Test func tooManyStuckWorkersIsSaidAndCanBeRetried() async {
    let starter = FakeStarter()
    starter.refuse(.tooManyStuckWorkers)
    let session = SessionModel(environment: fakeEnvironment(starter))

    session.open(lease("/made-up"), title: nil)
    await session.work?.value
    #expect(session.problem == .stuckWorkers)
    #expect(session.canRescan)

    starter.refuse(nil)
    session.rescan()
    #expect(await eventually { starter.scans.count == 1 })
    session.cancel()
}

@MainActor
@Test(arguments: [
    (MadeUpTree(), Problem.emptyFolder),
    (MadeUpTree(flags: [.privacyDenied, .sizeIsLowerBound]), .privacyDenied),
    (MadeUpTree(flags: [.permissionDenied, .sizeIsLowerBound]), .permissionDenied),
    (MadeUpTree(flags: [.readFailed, .sizeIsLowerBound]), .unreadable),
    (MadeUpTree(flags: [.notLocal, .sizeIsLowerBound]), .notDownloaded),
])
func aResultWithNothingInItSaysWhy(result: MadeUpTree, problem: Problem) async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))

    _ = await browsing(session, starter, tree: result)

    #expect(session.problem == problem)
    #expect(session.canRescan)
}

@MainActor @Test func ejectingTheDiskDropsTheTree() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let chosen = await browsing(session, starter, "/Volumes/Made Up/photos")
    weak let browser = session.browser

    session.volumeDidUnmount("/Volumes/Another/")
    #expect(session.browser != nil)
    session.volumeDidUnmount("/Volumes/Made Up/")

    #expect(session.problem == .diskEjected)
    #expect(browser == nil)
    #expect(chosen.isReleased)
    #expect(!session.canRescan)
}

@MainActor @Test func ejectingTheDiskStopsItsScan() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    session.open(lease("/Volumes/Made Up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })

    session.volumeDidUnmount("/Volumes/Made Up")

    #expect(session.problem == .diskEjected)
    #expect(starter.scans[0].cancelCount == 1)
}

@MainActor @Test(arguments: [true, false])
func aDiskThatLeftDuringTheScanGivesNoResult(scanSucceeded: Bool) async {
    let starter = FakeStarter()
    let mounts = MountTable()
    let session = SessionModel(environment: fakeEnvironment(starter, mounts: mounts))
    let chosen = lease("/Volumes/Made Up")
    session.open(chosen, title: nil)
    #expect(await eventually { starter.scans.count == 1 })

    // Bildirimden önce tarama bitebilir / The scan can end before the notification
    mounts.remove("/Volumes/Made Up")
    starter.scans[0].finish(
        scanSucceeded ? .success(tree) : .failure(.systemFailure(code: EIO)))
    await session.work?.value

    #expect(session.problem == .diskEjected)
    #expect(chosen.isReleased)
}

@MainActor @Test func choosingAFolderStartsItAndCancellingThePanelDoesNothing() async {
    let starter = FakeStarter()
    let none = SessionModel(environment: fakeEnvironment(starter))
    await none.chooseFolder()
    #expect(none.isAtStart)

    let session = SessionModel(environment: fakeEnvironment(starter, picker: "/made-up/chosen"))
    await session.chooseFolder()
    #expect(await eventually { session.status?.title == "chosen" })
    session.cancel()
}

@MainActor @Test func aDroppedFolderIsScanned() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(
        path: "dropped-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))

    await session.drop(
        DroppedLocationAccess(providers: [NSItemProvider(object: folder as NSURL)]))

    #expect(await eventually { starter.scans.count == 1 })
    #expect(session.status?.title == folder.lastPathComponent)
    session.cancel()
}

@MainActor @Test func aDropWithoutAFileDoesNothing() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))

    await session.drop(
        DroppedLocationAccess(providers: [NSItemProvider(object: "text" as NSString)]))

    #expect(session.isAtStart)
}

/// Gerçek soruların cevabı; yalnızca geçici klasöre bakar
/// The answers of the real question; looks at a temporary folder only
@Test func aLocationIsInspectedThroughSymbolicLinks() throws {
    let base = FileManager.default.temporaryDirectory.appending(
        path: "inspect-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: base) }
    let folder = base.appending(path: "folder", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let link = base.appending(path: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let file = base.appending(path: "file")
    try Data().write(to: file)

    let target = ScanTarget.inspect(link.path(percentEncoded: false))
    #expect(target.path.hasSuffix("/folder"))
    #expect(target.isFolder && target.refusal == nil)
    #expect(target.volume?.isLocal == true)
    #expect(ScanTarget.inspect(file.path(percentEncoded: false)).refusal == .notAFolder)
    #expect(
        ScanTarget.inspect(base.appending(path: "none").path(percentEncoded: false)).refusal
            == .folderGone)
}

@Test(arguments: [
    ("/made-up/a/b", "/made-up", ["a", "b"]), ("/made-up", "/made-up", []),
    ("/Library/Caches", "/", ["Library", "Caches"]), ("/elsewhere", "/made-up", []),
])
func theFolderBeingReadIsNamedBelowTheRoot(folder: String, root: String, names: [String]) {
    #expect(ScanStatus.names(of: folder, below: root) == names)
}

/// İlk `stuck` listesi kapıda bekleyen ortam
/// An environment whose first `stuck` listings wait at the gate
private func stuckListing(
    _ stuck: Int, gate: DispatchSemaphore, calls: CallCount
) -> SessionEnvironment {
    var environment = fakeEnvironment(FakeStarter())
    let newest = environment.listDisks
    environment.listingTimeLimit = .zero
    environment.listDisks = {
        if calls.next() <= stuck {
            gate.wait()
            return []
        }
        return newest()
    }
    return environment
}

private final class CallCount: Sendable {
    private let count = Mutex(0)

    var value: Int { count.withLock { $0 } }

    func next() -> Int {
        count.withLock {
            $0 += 1
            return $0
        }
    }
}

@MainActor @Test func aDiskListThatDoesNotReturnIsGivenUpAfterTheTimeLimit() async {
    let gate = DispatchSemaphore(value: 0)
    let calls = CallCount()
    let session = SessionModel(environment: stuckListing(1, gate: gate, calls: calls))

    let first = Task { await session.refreshDisks() }
    #expect(await eventually { calls.value == 1 })
    await session.refreshDisks()
    #expect(session.disks.count == 1)

    // Eskisinin geç gelen yanıtı atılır / The late answer of the old one is dropped
    gate.signal()
    await first.value
    #expect(session.disks.count == 1)
}

@MainActor @Test func diskListsThatDoNotReturnHoldTwoThreadsAtMost() async {
    let gate = DispatchSemaphore(value: 0)
    let calls = CallCount()
    let session = SessionModel(environment: stuckListing(2, gate: gate, calls: calls))

    let first = Task { await session.refreshDisks() }
    #expect(await eventually { calls.value == 1 })
    let second = Task { await session.refreshDisks() }
    #expect(await eventually { calls.value == 2 })
    await session.refreshDisks()
    #expect(calls.value == 2)

    gate.signal()
    gate.signal()
    await first.value
    await second.value
    #expect(calls.value == 3)
    #expect(session.disks.count == 1)
}

/// Adresi test verene kadar gelmeyen bırakma / A drop whose address arrives when the test says
private final class SlowDrop: LocationAccess {
    private let stream: AsyncStream<AccessLease>
    private let continuation: AsyncStream<AccessLease>.Continuation
    private let asked = Mutex(false)

    init() {
        (stream, continuation) = AsyncStream.makeStream(of: AccessLease.self)
    }

    var isAsked: Bool { asked.withLock { $0 } }

    func arrive(_ lease: AccessLease) {
        continuation.yield(lease)
        continuation.finish()
    }

    @MainActor
    func selectLocation() async -> AccessLease? {
        asked.withLock { $0 = true }
        for await lease in stream {
            return lease
        }
        return nil
    }
}

@MainActor @Test func aDropThatArrivesAfterGoingBackIsIgnored() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let drop = SlowDrop()
    let pending = Task { await session.drop(drop) }
    #expect(await eventually { drop.isAsked })

    session.backToStart()
    let late = lease("/made-up/late")
    drop.arrive(late)
    await pending.value

    #expect(late.isReleased)
    #expect(!session.isScanning)
    #expect(starter.scans.isEmpty)
}

@MainActor @Test func aDropThatArrivesAfterANewerChoiceDoesNotReplaceIt() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let drop = SlowDrop()
    let pending = Task { await session.drop(drop) }
    #expect(await eventually { drop.isAsked })

    let shown = await browsing(session, starter, "/made-up/newer")
    let late = lease("/made-up/late")
    drop.arrive(late)
    await pending.value

    #expect(late.isReleased)
    #expect(!shown.isReleased)
    #expect(session.browser != nil)
    #expect(starter.scans.count == 1)
}

@MainActor @Test func ofTwoSlowDropsOnlyTheLaterOneIsTaken() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    let older = SlowDrop()
    let newer = SlowDrop()
    let first = Task { await session.drop(older) }
    #expect(await eventually { older.isAsked })
    let second = Task { await session.drop(newer) }
    #expect(await eventually { newer.isAsked })

    let stale = lease("/made-up/older")
    older.arrive(stale)
    await first.value
    let taken = lease("/made-up/newer")
    newer.arrive(taken)
    await second.value

    #expect(stale.isReleased)
    #expect(await eventually { starter.scans.count == 1 })
    #expect(starter.leases[0] === taken)
    session.cancel()
}

@MainActor @Test func theLastRequestIsRunEvenIfTheListingBeforeItNeverReturns() async {
    let gate = DispatchSemaphore(value: 0)
    let calls = CallCount()
    var environment = stuckListing(1, gate: gate, calls: calls)
    environment.listingTimeLimit = .milliseconds(200)
    let session = SessionModel(environment: environment)

    let first = Task { await session.refreshDisks() }
    #expect(await eventually { calls.value == 1 })
    await session.refreshDisks()

    #expect(await eventually { session.disks.count == 1 })
    gate.signal()
    await first.value
    #expect(session.disks.count == 1)
}

@MainActor @Test func aSlowDiskListIsShownIfNoNewerOneHasAnswered() async {
    let gates = [DispatchSemaphore(value: 0), DispatchSemaphore(value: 0)]
    let calls = CallCount()
    var environment = fakeEnvironment(FakeStarter())
    let newest = environment.listDisks
    environment.listingTimeLimit = .zero
    environment.listDisks = {
        gates[calls.next() - 1].wait()
        return newest()
    }
    let session = SessionModel(environment: environment)

    let first = Task { await session.refreshDisks() }
    #expect(await eventually { calls.value == 1 })
    let second = Task { await session.refreshDisks() }
    #expect(await eventually { calls.value == 2 })
    gates[0].signal()
    await first.value

    #expect(session.disks.count == 1)
    gates[1].signal()
    await second.value
}

@MainActor @Test func anEjectionDoesNotDiscardADropThatIsStillArriving() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    _ = await browsing(session, starter, "/Volumes/Made Up")
    let drop = SlowDrop()
    let pending = Task { await session.drop(drop) }
    #expect(await eventually { drop.isAsked })

    session.volumeDidUnmount("/Volumes/Made Up")
    let dropped = lease("/made-up/other")
    drop.arrive(dropped)
    await pending.value

    #expect(await eventually { starter.scans.count == 2 })
    #expect(starter.leases[1] === dropped)
    session.cancel()
}

@MainActor @Test func aRestartSaysWhatItWouldLose() async {
    let starter = FakeStarter()
    let session = SessionModel(environment: fakeEnvironment(starter))
    #expect(session.restartCost == .nothing)

    session.open(lease("/made-up"), title: nil)
    #expect(session.restartCost == .losesRunningScan)
    #expect(await eventually { starter.scans.count == 1 })
    starter.scans[0].finish(.success(tree))
    await session.work?.value
    #expect(session.restartCost == .losesResult)

    // Reddedilen bir seçimin ardındaki sonuç da kaybolurdu
    // The result kept behind a refused choice would go too
    session.open(lease("/gone"), title: nil)
    await session.work?.value
    #expect(session.problem == .folderGone)
    #expect(session.restartCost == .losesResult)

    // Başlangıç ekranında saklanan sonuç da / So would the one kept on the start screen
    session.backToStart()
    #expect(session.isAtStart)
    #expect(session.restartCost == .losesResult)

    session.open(lease("/made-up/next"), title: nil)
    #expect(await eventually { starter.scans.count == 2 })
    #expect(session.restartCost == .losesRunningScan)
    session.cancel()
    #expect(session.restartCost == .nothing)
}
