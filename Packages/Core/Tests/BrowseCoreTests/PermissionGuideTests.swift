import Foundation
import ScanCore
import Testing

@testable import BrowseCore

private typealias Item = MadeUpTree.Item

private func guide(_ major: Int, _ minor: Int, _ patch: Int = 0) -> PermissionGuide {
    PermissionGuide(
        version: OperatingSystemVersion(
            majorVersion: major, minorVersion: minor, patchVersion: patch))
}

@Test func before273TheButtonOpensTheFullDiskAccessPage() {
    for old in [guide(15, 0), guide(26, 6), guide(27, 0), guide(27, 2, 9)] {
        #expect(!old.isFolderChoiceSystem)
        #expect(
            old.settingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        #expect(old.openButtonKey == "Open Full Disk Access")
        #expect(old.stepKeys.count == 3)
    }
}

@Test func from273OnItOpensPrivacyAndSecurityAndWritesOutTheSteps() {
    for new in [guide(27, 3), guide(27, 4), guide(28, 0)] {
        #expect(new.isFolderChoiceSystem)
        #expect(
            new.settingsURL.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security")
        #expect(new.openButtonKey == "Open Privacy & Security")
        #expect(new.stepKeys.count == 7)
    }
}

/// Okunamayan hiçbir şey yok / Nothing unread
@Test func aTreeWithoutUnreadFoldersGivesAnEmptyList() {
    let unread = UnreadFolders(in: MadeUpTree([.folder("a", [], [.file("f", 1)])]))
    #expect(unread.count == 0)
    #expect(unread.reasons.isEmpty)
    #expect(unread.otherCount == 0)
    #expect(
        NotSeenReason.likely(unread: unread, usedChange: 0) == [.snapshots, .fileSystemData])
}

@Test func unreadFoldersAreGroupedByReasonInPathOrder() {
    let marked: NodeFlags = .sizeIsLowerBound
    let tree = MadeUpTree(
        [
            .folder(
                "z", [marked],
                [.folder("closed", [.permissionDenied, marked])]),
            .folder(
                "a", [marked],
                [
                    .folder("second", [.privacyDenied, marked]),
                    .folder("first", [.privacyDenied, marked]),
                    .folder("broken", [.readFailed, marked]),
                    .folder("cloud", [.notLocal, marked]),
                ]),
        ], flags: marked)
    let unread = UnreadFolders(in: tree)

    #expect(unread.count == 4)
    #expect(unread.reasons == [.privacy, .filePermission, .readError])
    #expect(
        unread.entries(of: .privacy).map(\.id) == [
            tree.node("a", "first"), tree.node("a", "second"),
        ])
    #expect(unread.entries(of: .filePermission).map(\.path) == ["/made-up/z/closed"])
    #expect(unread.count(of: .readError) == 1)
    #expect(
        NotSeenReason.likely(unread: unread, usedChange: 1) == [
            .privacyFolders, .permissionFolders, .failedFolders, .changedDuringScan,
            .snapshots, .fileSystemData,
        ])
    // Azalan kullanım neden değildir / A fall in use is no reason
    #expect(!NotSeenReason.likely(unread: unread, usedChange: -1).contains(.changedDuringScan))
}

/// Gizlilik ve dosya izni hiçbir yerde karışmaz / The two kinds are never mixed
@Test func onlyTheReasonsOfTheResultAreNamed() {
    let tree = MadeUpTree(
        [.folder("closed", [.permissionDenied, .sizeIsLowerBound])], flags: .sizeIsLowerBound)
    #expect(
        NotSeenReason.likely(unread: UnreadFolders(in: tree), usedChange: 0) == [
            .permissionFolders, .snapshots, .fileSystemData,
        ])
}

/// Yalnızca dosyalar okunamadıysa da neden söylenir / The reason is told for unread files alone too
@Test func unreadFilesAreCountedAndNamedAsAReason() {
    let tree = MadeUpTree(
        [.file("closed", 0, [.privacyDenied, .sizeIsLowerBound])], flags: .sizeIsLowerBound)
    let unread = UnreadFolders(in: tree)

    #expect(unread.count == 0)
    #expect(unread.otherCount == 1)
    #expect(unread.has(.privacy))
    #expect(NotSeenReason.likely(unread: unread, usedChange: 0).first == .privacyFolders)
}

@Test func theListIsLimitedForEachReasonAndTheRestCounted() {
    let closed = (0..<30).map {
        Item.folder("p\(String(format: "%02d", $0))", [.privacyDenied, .sizeIsLowerBound])
    }
    let other = [Item.folder("x", [.permissionDenied, .sizeIsLowerBound])]
    let tree = MadeUpTree(closed + other, flags: .sizeIsLowerBound)
    let unread = UnreadFolders(in: tree, limit: 10)

    #expect(unread.count == 31)
    #expect(unread.entries(of: .privacy).count == 10)
    #expect(unread.entries(of: .privacy).first?.path == "/made-up/p00")
    #expect(unread.unlisted(of: .privacy) == 20)
    #expect(unread.unlisted(of: .filePermission) == 0)
}

@Test func everythingUnreadIsOneEntryForTheRoot() {
    let tree = MadeUpTree(flags: [.privacyDenied, .sizeIsLowerBound])
    let unread = UnreadFolders(in: tree)
    #expect(unread.count == 1)
    #expect(unread.entries(of: .privacy).map(\.id) == [tree.root])
}

@MainActor private func begin(
    _ session: SessionModel, _ starter: FakeStarter, _ path: String
) async {
    session.open(lease(path), title: nil)
    await session.work?.value
}

private final class Memory: @unchecked Sendable {
    var marked: [Bool] = []
    var keys: Set<String> = []
    var memory: IntroMemory {
        IntroMemory(
            wasShown: { _ in !self.marked.isEmpty }, markShown: { self.marked.append($0) })
    }
}

/// Öteki diskte görülen açıklama başlangıç diskinde yine çıkar; tersi olmaz
/// Seen for another disk, it still comes for the start-up disk; not the other way round
@Test func theExplanationCountsTheStartUpDiskApart() {
    let store = Memory()
    let memory = IntroMemory.stored(
        read: { store.keys.contains($0) }, write: { store.keys.insert($0) })

    memory.markShown(false)
    #expect(memory.wasShown(false))
    #expect(!memory.wasShown(true))

    store.keys = []
    memory.markShown(true)
    #expect(memory.wasShown(true))
    #expect(memory.wasShown(false))
}

/// Saklanan yeri bellekte olan bir oturum / A session whose stored flags are in memory
@MainActor private func session(_ store: Memory, _ starter: FakeStarter) -> SessionModel {
    var environment = fakeEnvironment(starter)
    environment.introMemory = IntroMemory.stored(
        read: { store.keys.contains($0) }, write: { store.keys.insert($0) })
    return SessionModel(environment: environment)
}

/// Başlangıç ekranındaki bağlantı, açıklama başlangıç diski için görülene kadar durur
/// The link of the start screen stays until the explanation was seen for the start-up disk
@MainActor @Test func theStartUpDiskExplanationCountsFromThenOnAndAfterARestart() async {
    let starter = FakeStarter()
    let store = Memory()
    let first = session(store, starter)
    #expect(!first.isStartupAccessExplained)

    await begin(first, starter, "/")
    #expect(!first.isStartupAccessExplained)
    first.scanAfterExplanation()
    #expect(first.isStartupAccessExplained)
    first.backToStart()

    #expect(session(store, starter).isStartupAccessExplained)
}

@MainActor @Test func anotherDisksExplanationDoesNotCountForTheStartUpDisk() async {
    let starter = FakeStarter()
    let store = Memory()
    let first = session(store, starter)

    // Uydurma ortamda ayrı bir birimin kökü / The root of another volume in the made-up world
    await begin(first, starter, "/Volumes/Made Up")
    first.scanAfterExplanation()
    #expect(!store.keys.isEmpty)
    #expect(!first.isStartupAccessExplained)
    first.backToStart()

    #expect(!session(store, starter).isStartupAccessExplained)
}

@MainActor @Test func openingTheSettingsFromTheGuideCountsButLookingAtItDoesNot() {
    let starter = FakeStarter()
    let store = Memory()
    let first = session(store, starter)

    first.isGuideShown = true
    first.isGuideShown = false
    #expect(!first.isStartupAccessExplained)
    #expect(store.keys.isEmpty)

    first.isGuideShown = true
    first.markGuideSettingsOpened()
    #expect(first.isStartupAccessExplained)
    #expect(session(store, starter).isStartupAccessExplained)
}

@Test func theListKnowsTheFoldersAboveWhatItHolds() {
    let marked: NodeFlags = .sizeIsLowerBound
    let tree = MadeUpTree(
        [.folder("a", [marked], [.folder("closed", [.privacyDenied, marked])]), .folder("b", [])],
        flags: marked)
    let unread = UnreadFolders(in: tree)

    for path in ["/", "/made-up", "/made-up/a", "/made-up/a/closed"] {
        #expect(unread.lists(atOrBelow: path))
    }
    #expect(!unread.lists(atOrBelow: "/made-up/b"))
}

@MainActor @Test func theFirstScanOfAWholeDiskIsExplainedFirstAndLaterOnesAreNot() async {
    let starter = FakeStarter()
    let memory = Memory()
    var environment = fakeEnvironment(starter)
    environment.introMemory = memory.memory
    let session = SessionModel(environment: environment)

    await begin(session, starter, "/")
    guard case .explainingAccess = session.screen else {
        Issue.record("no explanation")
        return
    }
    #expect(starter.scans.isEmpty)
    #expect(!session.canRescan)
    #expect(memory.marked.isEmpty)

    session.scanAfterExplanation()
    #expect(await eventually { starter.scans.count == 1 })
    #expect(memory.marked == [true])
    session.backToStart()

    session.open(lease("/"), title: nil)
    #expect(await eventually { starter.scans.count == 2 })
    session.backToStart()
}

@MainActor @Test func aFolderScanIsNotExplained() async {
    let starter = FakeStarter()
    let memory = Memory()
    var environment = fakeEnvironment(starter)
    environment.introMemory = memory.memory
    let session = SessionModel(environment: environment)

    session.open(lease("/made-up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })
    #expect(memory.marked.isEmpty)
    session.backToStart()
}

@MainActor @Test func goingBackFromTheExplanationLetsGoOfTheLease() async {
    let starter = FakeStarter()
    var environment = fakeEnvironment(starter)
    environment.introMemory = Memory().memory
    let session = SessionModel(environment: environment)
    let chosen = lease("/")

    session.open(chosen, title: nil)
    await session.work?.value
    session.backToStart()

    #expect(chosen.isReleased)
    #expect(session.isAtStart)
    #expect(starter.scans.isEmpty)
}

@MainActor @Test func anEarlierResultCanBeReturnedToFromTheExplanation() async {
    let starter = FakeStarter()
    var environment = fakeEnvironment(starter)
    environment.introMemory = Memory().memory
    let session = SessionModel(environment: environment)
    session.open(lease("/made-up"), title: nil)
    #expect(await eventually { starter.scans.count == 1 })
    starter.scans[0].finish(.success(MadeUpTree([.file("f", 1)])))
    await session.work?.value
    let shown = session.browser

    await begin(session, starter, "/")
    #expect(session.keptResult === shown)
    session.backToResult()

    #expect(session.browser === shown)
    #expect(starter.scans.count == 1)
}

@Test func arootThatCannotBeLookedAtNamesAccessAsTheReason() {
    #expect(Problem(.locationUnavailable(code: EPERM)) == .privacyDenied)
    #expect(Problem(.locationUnavailable(code: EACCES)) == .permissionDenied)
}
