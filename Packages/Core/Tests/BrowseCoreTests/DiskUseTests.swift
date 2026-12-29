import Foundation
import ScanCore
import Testing
import VolumeInfo

@testable import BrowseCore

private func space(
    used: UInt64, counted: UInt64, mayShare: UInt64 = 0, total: UInt64? = 1_000,
    free: UInt64 = 100
) -> VolumeSpace {
    VolumeSpace(
        used: used, usedChange: 0, counted: counted, mayShareBlocks: mayShare, purgeable: 7,
        otherVolumes: [], capacity: total.map { VolumeCapacity(total: $0, free: free) })
}

private func sum(_ use: DiskUse) -> UInt64 {
    use.parts.reduce(0) { $0 + $1.bytes }
}

@Test func thePartsMakeUpTheUsedSpace() {
    let use = DiskUse(space(used: 890, counted: 700))

    #expect(use.used == 900)
    #expect(use.found == 700)
    #expect(use.unseen == .notSeen(bytes: 190, isAtLeast: false))
    #expect(use.other == 10)
    #expect(use.parts.map(\.part) == [.found, .notSeen, .other])
    #expect(sum(use) == use.used)
    #expect(use.usedPercent == 90)
    #expect(use.purgeable == 7)
    #expect(use.shares.map(\.share) == [0.7, 0.19, 0.01])
}

@Test func filesThatShareBlocksMakeTheUnseenPartAMinimum() {
    let use = DiskUse(space(used: 900, counted: 700, mayShare: 50))

    #expect(use.unseen == .notSeen(bytes: 200, isAtLeast: true))
    #expect(use.parts.map(\.isAtLeast) == [false, true])
    #expect(sum(use) == use.used)
}

@Test func anExcessThatSharedBlocksExplainHasNoUnseenPart() {
    let use = DiskUse(space(used: 850, counted: 870, mayShare: 40))

    #expect(use.unseen == .sharedBlocks)
    #expect(use.parts.map(\.part) == [.found, .other])
    // Bulunan, ölçülen paydan uzun çizilmez / What was found is drawn no longer than that
    #expect(use.shares.map(\.share) == [0.85, 0.05])
}

@Test func numbersThatDoNotAgreeAreGivenAsTheyAre() {
    let use = DiskUse(space(used: 800, counted: 1_200, mayShare: 40))

    #expect(use.unseen == .mismatch(volumeUsed: 800, counted: 1_200))
    #expect(use.unseen.explanationKey == nil)
    #expect(use.parts.map(\.part) == [.found, .other])
    #expect(use.shares.reduce(0) { $0 + $1.share } <= 1)
}

/// Disk tarama sırasında değiştiyse ölçülen birimler dolu alanı aşmaz; her satır tek okumadandır
/// If the disk changed during the scan, the volumes measured do not pass what the disk holds;
/// every line comes from the one reading
@Test func ameasurementAboveWhatTheDiskHoldsIsCutToIt() {
    let use = DiskUse(space(used: 950, counted: 700))

    #expect(use.used == 900)
    #expect(use.other == 0)
    #expect(use.unseen == .notSeen(bytes: 200, isAtLeast: false))
    #expect(use.parts.map(\.part) == [.found, .notSeen])
    #expect(sum(use) == use.used)
}

@Test func withoutTheSizeOfTheDiskTheVolumesAreUsed() {
    let use = DiskUse(space(used: 890, counted: 700, total: nil))

    #expect(use.capacity == nil)
    #expect(use.used == 890)
    #expect(use.other == 0)
    #expect(use.usedPercent == nil)
    #expect(sum(use) == use.used)
}

@Test(
    arguments: [
        (0, 1_000, 0), (1, 1_000, 0), (990, 1_000, 99), (999, 1_000, 99), (1_000, 1_000, 100),
        (1_100, 1_000, 100), (985_000_000_000, 994_700_000_000, 99),
        (UInt64.max - 1, UInt64.max, 99),
    ] as [(UInt64, UInt64, Int)])
func thePercentageIsRoundedDown(used: UInt64, total: UInt64, percent: Int) {
    #expect(Fullness.percent(used: used, total: total) == percent)
}

@Test func thereIsNoPercentageOfAnUnknownSize() {
    #expect(Fullness.percent(used: 5, total: 0) == nil)
}

@Test func onlyAFileHasAFileSize() async {
    await MainActor.run {
        let tree = MadeUpTree([
            .folder("folder", [], [.file("file", 10)]),
            .folder("App.app", [.package], [.file("binary", 10)]),
            .file("link", 10, .symbolicLink),
            .file("socket", 0, .special),
        ])
        let browser = BrowserModel(tree: tree, rootName: "Disk", rootIsDisk: true)

        #expect(browser.detail.fileSize == nil)
        for name in ["folder", "App.app", "link", "socket"] {
            browser.select(.item(tree.node(name)))
            #expect(browser.detail.fileSize == nil, "\(name)")
        }
        browser.select(.item(tree.node("folder", "file")))
        #expect(browser.detail.fileSize == 10)
    }
}

@Test(
    arguments: [
        (NodeFlags.compressed, 4_000_000, 400_000, LengthNote.compressed),
        (.sparse, 100_000_000, 4_096, .sparse),
        ([.compressed, .sparse], 4_000_000, 0, .compressed),
        (.sparse, 200_000, 100_000, .sparse),
        // Nedeni bilinmiyor / The reason is not known
        ([], 100_000_000, 4_096, nil),
        // Belirgin değil / Not clearly larger
        (.compressed, 90_000, 4_096, nil),
        (.compressed, 4_000_000, 2_100_000, nil),
        // Nedeni durum cümlesi söyler / The sentence of the state says why
        ([.sparse, .notLocal], 100_000_000, 0, nil),
        ([.compressed, .countedElsewhere], 100_000_000, 0, nil),
    ] as [(NodeFlags, UInt64, UInt64, LengthNote?)])
func aLengthIsExplainedOnlyWithAKnownReason(
    flags: NodeFlags, length: UInt64, allocated: UInt64, note: LengthNote?
) {
    #expect(LengthNote(length: length, allocated: allocated, flags: flags) == note)
}

// MARK: Oturum / The session

private struct FakeMeasurement: VolumeMeasuring {
    let use: DiskUse
    var gate: DispatchSemaphore?

    func diskUse(after tree: any TreeReading) -> DiskUse? {
        gate?.wait()
        return use
    }
}

private func made(_ found: UInt64) -> DiskUse {
    DiskUse(space(used: 890, counted: found))
}

private let small = MadeUpTree([.file("file", 10)])

@MainActor
private func finishScan(_ session: SessionModel, _ starter: FakeStarter, number: Int) async {
    #expect(await eventually { starter.scans.count == number })
    starter.scans[number - 1].finish(.success(small))
}

@MainActor @Test func aWholeVolumeGetsTheFiguresAndAFolderDoesNot() async {
    let starter = FakeStarter()
    let measured = MountTable()
    var environment = fakeEnvironment(starter)
    environment.measure = { _ in
        measured.remove("/")
        return FakeMeasurement(use: made(700))
    }
    let session = SessionModel(environment: environment)

    session.open(lease("/Volumes/Made Up/photos"), title: nil)
    await finishScan(session, starter, number: 1)
    await session.work?.value
    #expect(session.browser?.rootIsDisk == false)
    #expect(session.browser?.diskUse == nil)
    // Klasör için ölçüm başlatılmaz / No measurement is started for a folder
    #expect(measured.all.contains("/"))

    session.open(lease("/Volumes/Made Up"), title: nil)
    await finishScan(session, starter, number: 2)
    await session.work?.value
    #expect(session.browser?.rootIsDisk == true)
    #expect(session.browser?.diskUse == made(700))
}

@MainActor @Test func theListDoesNotWaitForTheFiguresAndARescanStartsWithout() async {
    let starter = FakeStarter()
    let gate = DispatchSemaphore(value: 0)
    let second = DispatchSemaphore(value: 0)
    let calls = MountTable()
    var environment = fakeEnvironment(starter)
    environment.measure = { _ in
        let isFirst = calls.all.contains("/")
        calls.remove("/")
        return FakeMeasurement(use: made(isFirst ? 700 : 600), gate: isFirst ? gate : second)
    }
    let session = SessionModel(environment: environment)

    session.open(lease("/Volumes/Made Up"), title: nil)
    await finishScan(session, starter, number: 1)
    let firstWork = session.work
    // Liste görünür, rakamlar henüz yok / The list shows, the figures are not there yet
    #expect(await eventually { session.browser != nil })
    let first = session.browser
    #expect(first?.diskUse == nil)

    session.rescan()
    // Eski taramanın rakamı geç gelir ve yeni sonuca geçmez
    // The figures of the old scan arrive late and do not reach the new result
    gate.signal()
    await firstWork?.value
    await finishScan(session, starter, number: 2)
    #expect(await eventually { session.browser != nil })
    #expect(session.browser !== first)
    #expect(session.browser?.diskUse == nil)

    second.signal()
    await session.work?.value
    #expect(session.browser?.diskUse == made(600))
}

@MainActor @Test func ejectingTheDiskLeavesNoFigures() async {
    let starter = FakeStarter()
    var environment = fakeEnvironment(starter)
    environment.measure = { _ in FakeMeasurement(use: made(700)) }
    let session = SessionModel(environment: environment)
    session.open(lease("/Volumes/Made Up"), title: nil)
    await finishScan(session, starter, number: 1)
    await session.work?.value

    session.volumeDidUnmount("/Volumes/Made Up")

    #expect(session.browser == nil)
    #expect(session.keptResult == nil)
}
