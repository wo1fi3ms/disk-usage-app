import AdminScan
import Dispatch
import Foundation
import Synchronization
import TestSupport
import Testing
import VolumeInfo

@testable import AdminScanHelper
@testable import ScanCore

/// Bir kapalı klasörü ve onun isteğini kurar; klasör artık yardımcıya açıktır
/// Sets up a closed folder and the request for it; the folder is open to the helper by now
private func closedFolder(
    files: Int = 50, _ prepare: (FixtureTree) throws -> Void = { _ in }
) throws -> (fixture: FixtureTree, own: ScanTree, request: AdminScanRequest) {
    let fixture = try FixtureTree()
    try fixture.directory("closed")
    for number in 0..<files {
        try fixture.file("closed/file-\(number)", size: 10)
    }
    try prepare(fixture)
    try fixture.restrict("closed", mode: 0o000)
    let own = try scanner().scan(lease(fixture))
    chmod(fixture.path("closed"), 0o755)
    return (fixture, own, try #require(AdminScanRequest(for: own)))
}

/// Açma çağrılarını sayar / Counts the calls that open
private final class Opened: Sendable {
    private let count = Atomic<Int>(0)
    var value: Int { count.load(ordering: .relaxed) }

    func open(_ path: [UInt8]) -> Int32 {
        count.wrappingAdd(1, ordering: .relaxed)
        return HelperSystem.openFolder(path)
    }
}

private func ending(
    of chunks: [Data], to request: AdminScanRequest
) -> Result<ScanTree, AdminScanError> {
    do throws(AdminScanError) {
        return .success(try merged(request, chunks))
    } catch {
        return .failure(error)
    }
}

private func eventually(_ condition: () throws -> Bool) rethrows -> Bool {
    for _ in 0..<1_000 {
        if try condition() {
            return true
        }
        usleep(10_000)
    }
    return false
}

// MARK: Onay / The confirmation

@Test func nothingIsOpenedWithoutTheConfirmation() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let opened = Opened()
    let check = FakeCheck { false }

    let chunks = answerChunks(
        to: request, system: system { $0.openFolder = opened.open }, check: check)

    #expect(opened.value == 0)
    #expect(check.proofs.count == 1)
    #expect(chunks.count == 1)
    guard case .failure(.notAuthorized) = ending(of: chunks, to: request) else {
        Issue.record("the answer was not refused")
        return
    }
}

@Test func theConfirmationIsAskedOnceBeforeTheFirstFolder() throws {
    let (fixture, _, _) = try closedFolder()
    defer { fixture.remove() }
    try fixture.directory("other")
    try fixture.restrict("other", mode: 0o000)
    chmod(fixture.path("closed"), 0o000)
    let request = try #require(AdminScanRequest(for: try scanner().scan(lease(fixture))))
    #expect(request.folderCount == 2)
    let opened = Opened()
    let openedBefore = Atomic<Int>(-1)
    let check = FakeCheck {
        openedBefore.store(opened.value, ordering: .relaxed)
        return true
    }
    let service = HelperService(check: check, system: system { $0.openFolder = opened.open })
    let connection = service.connection(to: Inbox())

    for scan in 1...2 {
        let proof = Data([UInt8(scan)])
        #expect(connection.start(request.message, proof: proof) == .started)
        #expect(connection.waitUntilIdle())
        #expect(check.proofs.count == scan)
        #expect(check.proofs.last == proof)
        #expect(check.confirmedRequests.last == request.message)
        #expect(openedBefore.load(ordering: .relaxed) == (scan - 1) * 2)
        #expect(opened.value == scan * 2)
    }
}

@Test func withoutTheRulesOfTheProcessNothingIsAskedOrOpened() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let opened = Opened()
    let check = FakeCheck()

    let chunks = answerChunks(
        to: request,
        system: system {
            $0.openFolder = opened.open
            $0.rulesAreInEffect = { false }
        }, check: check)

    #expect(opened.value == 0)
    #expect(check.proofs.isEmpty)
    guard case .failure(.helperNotPrepared) = ending(of: chunks, to: request) else {
        Issue.record("the answer was not refused")
        return
    }
}

@Test func theProcessNeitherDownloadsNorTriggersAutomounts() {
    #expect(HelperService.prepareProcess())
    #expect(ProcessRules.areInEffect)
    #expect(DatalessPolicy.downloadsAreDisabled)
}

// MARK: Tek tarama, iptal, kopma / One scan, cancelling, a lost connection

@Test func aSecondScanIsRefusedWhileOneIsRunning() throws {
    let (fixture, own, request) = try closedFolder()
    defer { fixture.remove() }
    let mayGoOn = DispatchSemaphore(value: 0)
    let check = FakeCheck {
        mayGoOn.wait()
        return true
    }
    let service = HelperService(check: check, system: system())
    let first = service.connection(to: Inbox())
    let inbox = Inbox()
    let second = service.connection(to: inbox)

    #expect(first.start(request.message, proof: Data()) == .started)
    #expect(first.start(request.message, proof: Data()) == .busy)
    #expect(second.start(request.message, proof: Data()) == .busy)
    // Başkasının taraması iptal edilemez / The scan of another connection cannot be cancelled
    second.cancel()
    mayGoOn.signal()
    #expect(first.waitUntilIdle())
    #expect(inbox.chunks.isEmpty)

    mayGoOn.signal()
    #expect(second.start(request.message, proof: Data()) == .started)
    #expect(second.waitUntilIdle())
    #expect(try merged(request, inbox.chunks).nodeCount == own.nodeCount + 50)
}

@Test func cancellingInTheMiddleStopsTheWork() throws {
    let (fixture, own, request) = try closedFolder(files: 500)
    defer { fixture.remove() }
    let before = Snapshot(own, keepsMark: true)
    let connection = Mutex<HelperConnection?>(nil)
    let service = HelperService(check: FakeCheck(), system: system { $0.chunkSize = 2_000 })
    let inbox = Inbox { number, done in
        if number == 3 {
            connection.withLock { $0 }?.cancel()
        }
        done()
    }
    let first = service.connection(to: inbox)
    connection.withLock { $0 = first }

    #expect(first.start(request.message, proof: Data()) == .started)
    #expect(first.waitUntilIdle())

    #expect(inbox.chunks.count == 3)
    guard case .failure(.incomplete) = ending(of: inbox.chunks, to: request) else {
        Issue.record("half an answer was used")
        return
    }
    #expect(Snapshot(own, keepsMark: true) == before)
    #expect(try eventually { try fixture.openDescriptorCount() == 0 })
    // Yer boşalır ve yeni tarama baştan başlar / The slot is free and a new scan starts afresh
    connection.withLock { $0 = nil }
    let all = Inbox()
    let next = service.connection(to: all)
    #expect(next.start(request.message, proof: Data()) == .started)
    #expect(next.waitUntilIdle())
    #expect(try merged(request, all.chunks).nodeCount == own.nodeCount + 500)
}

/// Onay beklenirken iptal: sonra evet gelse de hiçbir şey açılmaz
/// Cancelled while the confirmation is pending: nothing is opened even if a yes follows
@Test func cancellingDuringTheConfirmationOpensNothing() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let opened = Opened()
    let connection = Mutex<HelperConnection?>(nil)
    let check = FakeCheck {
        connection.withLock { $0 }?.cancel()
        return true
    }
    let inbox = Inbox()
    let service = HelperService(check: check, system: system { $0.openFolder = opened.open })
    let first = service.connection(to: inbox)
    connection.withLock { $0 = first }

    #expect(first.start(request.message, proof: Data()) == .started)
    #expect(first.waitUntilIdle())
    connection.withLock { $0 = nil }

    #expect(opened.value == 0)
    #expect(inbox.chunks.isEmpty)
}

/// İptal edilmiş bir tarama için kimseye bir şey sorulmaz
/// Nobody is asked anything for a cancelled scan
@Test func aScanCancelledBeforeTheConfirmationDoesNotAsk() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let connection = Mutex<HelperConnection?>(nil)
    let check = FakeCheck()
    let service = HelperService(
        check: check,
        system: system {
            $0.rulesAreInEffect = {
                connection.withLock { $0 }?.cancel()
                return true
            }
        })
    let first = service.connection(to: Inbox())
    connection.withLock { $0 = first }

    #expect(first.start(request.message, proof: Data()) == .started)
    #expect(first.waitUntilIdle())
    connection.withLock { $0 = nil }

    #expect(check.proofs.isEmpty)
}

/// Yanıt bekleyen soru, tarama iptal edilince geri çekilebilir
/// A question that waits for its answer can be taken back when the scan is cancelled
@Test func aPendingConfirmationLearnsOfTheCancel() throws {
    final class WaitingCheck: AdministratorCheck {
        let isAsking = DispatchSemaphore(value: 0)

        func isConfirmed(
            _ proof: Data, for request: Data, isWithdrawn: @escaping @Sendable () -> Bool
        ) -> Bool {
            isAsking.signal()
            while !isWithdrawn() {
                usleep(1_000)
            }
            return true
        }
    }
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = WaitingCheck()
    let opened = Opened()
    let service = HelperService(check: check, system: system { $0.openFolder = opened.open })
    let connection = service.connection(to: Inbox())

    #expect(connection.start(request.message, proof: Data()) == .started)
    check.isAsking.wait()
    connection.cancel()

    #expect(connection.waitUntilIdle(seconds: 10))
    #expect(opened.value == 0)
}

@Test func aLostConnectionStartsNothingMore() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = FakeCheck()
    let connection = HelperService(check: check, system: system()).connection(to: Inbox())

    connection.invalidate()

    #expect(connection.start(request.message, proof: Data()) == .connectionEnded)
    #expect(check.proofs.isEmpty)
}

/// Yanıt vermeyen bir birim: iptal yeri boşaltır, geç açılan klasör kapatılır
/// A volume that does not answer: cancelling frees the slot and a folder opened late is closed
@Test func aHangingOpenDoesNotHoldTheSlot() throws {
    let (fixture, own, request) = try closedFolder()
    defer { fixture.remove() }
    let isHanging = DispatchSemaphore(value: 0)
    let mayReturn = DispatchSemaphore(value: 0)
    let hangs = Atomic<Bool>(true)
    let helper = system {
        $0.openFolder = { path in
            if hangs.exchange(false, ordering: .relaxed) {
                isHanging.signal()
                mayReturn.wait()
            }
            return HelperSystem.openFolder(path)
        }
    }
    let service = HelperService(check: FakeCheck(), system: helper)
    let first = service.connection(to: Inbox())

    #expect(first.start(request.message, proof: Data()) == .started)
    isHanging.wait()
    first.cancel()
    #expect(first.waitUntilIdle(seconds: 10))
    #expect(helper.scanner.stuckWorkers.count == 1)

    let inbox = Inbox()
    let second = service.connection(to: inbox)
    #expect(second.start(request.message, proof: Data()) == .started)
    #expect(second.waitUntilIdle())
    #expect(try merged(request, inbox.chunks).nodeCount == own.nodeCount + 50)

    mayReturn.signal()
    #expect(eventually { helper.scanner.stuckWorkers.count == 0 })
    #expect(try eventually { try fixture.openDescriptorCount() == 0 })
}

/// Yardımcı firmlink'e girmez: hedefini asıl tarama başka yoldan okur
/// The helper does not enter a firmlink: the scan itself reads its target by another path
@Test func aFirmlinkInAClosedFolderIsNotEntered() throws {
    let (fixture, _, request) = try closedFolder(files: 1) { fixture in
        try fixture.directory("closed/firm")
        try fixture.file("closed/firm/inside", size: 10)
    }
    defer { fixture.remove() }
    var firmlinking = scanner()
    firmlinking.adjustEntry = { name, entry in
        if name == "firm" {
            entry.bsdFlags = (entry.bsdFlags ?? 0) | UInt32(SF_FIRMLINK)
        }
    }

    let result = try merged(
        request, answerChunks(to: request, system: system { $0.scanner = firmlinking }))

    let firm = try node("closed/firm", in: result)
    #expect(result.flags(of: firm).isSuperset(of: [.directory, .firmlink, .readFailed]))
    #expect(result.children(of: firm).isEmpty)
}

/// Okuma sürerken iptal: işçiler de durur, tanıtıcı kalmaz
/// Cancelled while reading: the workers stop too and no descriptor is left
@Test func cancellingStopsARunningReading() throws {
    let (fixture, _, request) = try closedFolder { fixture in
        for number in 0..<20 {
            try fixture.directory("closed/folder-\(number)")
        }
    }
    defer { fixture.remove() }
    let connection = Mutex<HelperConnection?>(nil)
    var slow = scanner(workers: 2)
    slow.didList = { _ in connection.withLock { $0 }?.cancel() }
    let inbox = Inbox()
    let service = HelperService(check: FakeCheck(), system: system { $0.scanner = slow })
    let first = service.connection(to: inbox)
    connection.withLock { $0 = first }

    #expect(first.start(request.message, proof: Data()) == .started)
    #expect(first.waitUntilIdle())

    #expect(inbox.chunks.isEmpty)
    // Tarama işçileri beklemez; onlar da hemen ardından çıkar
    // The scan does not wait for its workers; they leave right after it
    #expect(try eventually { try fixture.openDescriptorCount() == 0 })
}

/// Kopan bağlantıda karşılık gelmez: yolda en çok dört dilim olur ve sabır bitince iş biter
/// A lost connection acknowledges nothing: at most four chunks are on their way, and the work
/// ends when the patience does
@Test func withoutAcknowledgementsTheWorkStops() throws {
    let (fixture, _, request) = try closedFolder(files: 500)
    defer { fixture.remove() }
    let service = HelperService(
        check: FakeCheck(),
        system: system {
            $0.chunkSize = 2_000
            $0.patienceInSeconds = 1
        })
    let inbox = Inbox { _, _ in }
    let connection = service.connection(to: inbox)

    #expect(connection.start(request.message, proof: Data()) == .started)
    #expect(connection.waitUntilIdle())

    #expect(inbox.chunks.count == 4)
    #expect(inbox.timesGivenUp == 1)
    #expect(service.connection(to: Inbox()).start(request.message, proof: Data()) == .started)
}

@Test func cancellingWakesAWaitingScan() throws {
    let (fixture, _, request) = try closedFolder(files: 500)
    defer { fixture.remove() }
    let isFull = DispatchSemaphore(value: 0)
    let service = HelperService(check: FakeCheck(), system: system { $0.chunkSize = 2_000 })
    let inbox = Inbox { number, _ in
        if number == 4 {
            isFull.signal()
        }
    }
    let connection = service.connection(to: inbox)

    #expect(connection.start(request.message, proof: Data()) == .started)
    isFull.wait()
    connection.cancel()

    #expect(connection.waitUntilIdle(seconds: 10))
    #expect(inbox.chunks.count == 4)
    #expect(inbox.timesGivenUp == 0)
}

/// Aynı dilimi birkaç kez karşılamak daha çok dilim getirmez
/// Acknowledging one chunk several times does not bring more chunks
@Test func anAcknowledgementCountsOnce() throws {
    let (fixture, _, request) = try closedFolder(files: 500)
    defer { fixture.remove() }
    let service = HelperService(
        check: FakeCheck(),
        system: system {
            $0.chunkSize = 2_000
            $0.patienceInSeconds = 1
        })
    let inbox = Inbox { number, done in
        if number == 1 {
            for _ in 0..<50 {
                done()
            }
        }
    }
    let connection = service.connection(to: inbox)

    #expect(connection.start(request.message, proof: Data()) == .started)
    #expect(connection.waitUntilIdle())

    #expect(inbox.chunks.count == 5)
}

// MARK: Sınırlar / Limits

@Test(arguments: [200, 2_000, 1 << 20])
func noChunkIsLargerThanTheLimit(size: Int) throws {
    let (fixture, own, request) = try closedFolder(files: 100)
    defer { fixture.remove() }

    let chunks = answerChunks(to: request, system: system { $0.chunkSize = size })

    #expect(chunks.allSatisfy { $0.count <= size })
    #expect((chunks.count == 1) == (size == 1 << 20))
    #expect(try merged(request, chunks).nodeCount == own.nodeCount + 100)
}

/// Sınıra sığmayan klasör okunmamış kalır, ötekiler okunur
/// A folder that does not fit the limit stays unread; the others are read
@Test func aFolderOverTheLimitIsLeftOut() throws {
    let (fixture, _, _) = try closedFolder(files: 100)
    defer { fixture.remove() }
    try fixture.directory("tiny")
    try fixture.file("tiny/file", size: 10)
    try fixture.restrict("tiny", mode: 0o000)
    chmod(fixture.path("closed"), 0o000)
    let own = try scanner().scan(lease(fixture))
    chmod(fixture.path("closed"), 0o755)
    chmod(fixture.path("tiny"), 0o755)

    let result = try merged(own, system: system { $0.answerSize = 1_000 })

    #expect(marked(result) == ["tiny", "tiny/file"])
    let closed = try node("closed", in: result)
    #expect(result.flags(of: closed) == [.directory, .permissionDenied, .sizeIsLowerBound])
}

@Test func aFolderDeeperThanTheLimitIsLeftOut() throws {
    let (fixture, _, request) = try closedFolder(files: 1) { fixture in
        try fixture.deepFolders(
            "closed/deep", levels: FolderReadings.maximumDepth, name: "d")
    }
    defer { fixture.remove() }

    #expect(marked(try merged(request, answerChunks(to: request, system: system()))).isEmpty)
}

/// Yoksa uygulama yanıtın tamamını geri çevirirdi
/// Otherwise the app would refuse the whole answer
@Test func aFolderWithTooManyMountedVolumesIsLeftOut() throws {
    let (fixture, _, request) = try closedFolder(files: 1) { fixture in
        for number in 0..<FolderReadings.maximumDevices {
            try fixture.directory("closed/volume-\(number)")
        }
    }
    defer { fixture.remove() }
    var scanner = scanner()
    scanner.adjustEntry = { name, entry in
        if let number = Int32(name.dropFirst("volume-".count)), name.hasPrefix("volume-") {
            entry.mountStatus = UInt32(DIR_MNTSTATUS_MNTPOINT)
            entry.device = 1_000 + number
        }
    }

    let chunks = answerChunks(to: request, system: system { $0.scanner = scanner })

    #expect(marked(try merged(request, chunks)).isEmpty)
}

@Test func aFolderOnANetworkVolumeIsLeftOut() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }

    let chunks = answerChunks(to: request, system: system { $0.isLocal = { _ in false } })

    #expect(marked(try merged(request, chunks)).isEmpty)
    #expect(try eventually { try fixture.openDescriptorCount() == 0 })
}

/// Ağ birimindeki yola hiç dokunulmaz; kuşkulu yazılışlar da ağda sayılır
/// A path on a network volume is not touched at all; doubtful spellings count as on it too
@Test(arguments: ["", "/System/Volumes/Data"])
func aPathOnANetworkVolumeIsNotOpened(prefix: String) throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let opened = Opened()
    let share = MountedVolume(
        mountPoint: prefix + fixture.root.uppercased(), source: "//server/share",
        fileSystem: "smbfs", isLocal: false)
    let other = MountedVolume(
        mountPoint: fixture.path("close"), source: "//server/other", fileSystem: "smbfs",
        isLocal: false)

    for (volumes, count) in [([share], 0), ([other], 1)] {
        let chunks = answerChunks(
            to: request,
            system: system {
                $0.openFolder = opened.open
                $0.mountedVolumes = { volumes }
            })
        #expect(opened.value == count)
        #expect(marked(try merged(request, chunks)).isEmpty == (count == 0))
    }
}

@Test func theNetworkIsRecognisedByBytes() {
    let helper = system {
        $0.mountedVolumes = {
            ["/Volumes/Share", "/System/Volumes/Data/mnt"].map {
                MountedVolume(
                    mountPoint: $0, source: "//server/share", fileSystem: "smbfs", isLocal: false)
            }
        }
    }
    for path in [
        "/Volumes/Share", "/volumes/SHARE/a", "/Volumes/Share/\u{301}x", "/mnt/a",
        "/System/Volumes/Data/Volumes/Share/a", "/.vol/1/2",
    ] {
        #expect(helper.leadsToTheNetwork(Array(path.utf8)), "\(path)")
    }
    for path in ["/", "/Volumes", "/Volumes/Share 2", "/mnta", "/.volume", "/System/Volumes/Data"] {
        #expect(!helper.leadsToTheNetwork(Array(path.utf8)), "\(path)")
    }
}

/// Çok sayıda çağrı takılıysa yöneticiye boşuna sorulmaz
/// With too many stuck calls the administrator is not asked in vain
@Test func withTooManyStuckCallsNobodyIsAsked() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = FakeCheck()
    let helper = system()
    helper.scanner.stuckWorkers.add(StuckWorkers.limit + 1)

    let chunks = answerChunks(to: request, system: helper, check: check)

    #expect(check.proofs.isEmpty)
    guard case .failure(.helperFailed(EBUSY)) = ending(of: chunks, to: request) else {
        Issue.record("the answer was not refused")
        return
    }
}

/// Aynı aygıt numarası ve inode başka bir diskte de olabilir
/// Another disk can have the same device number and inode
@Test func aFolderOnAnotherVolumeIsNotRead() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let folder = try #require(try ParsedRequest(request.message).folders.first)
    let id = try #require(folder.volumeID)
    var message = request.message
    let position = try #require(message.firstRange(of: withUnsafeBytes(of: id.uuid) { Data($0) }))
    message.replaceSubrange(position, with: withUnsafeBytes(of: UUID().uuid) { Data($0) })
    let inbox = Inbox()
    let connection = HelperService(check: FakeCheck(), system: system()).connection(to: inbox)

    #expect(connection.start(message, proof: Data()) == .started)
    #expect(connection.waitUntilIdle())

    let result = try merged(request, inbox.chunks)
    #expect(
        result.flags(of: try node("closed", in: result))
            == [.directory, .readFailed, .sizeIsLowerBound])
}

@Test(arguments: [EMFILE, ENFILE, ENOMEM])
func aShortageEndsTheScan(code: Int32) throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }

    let chunks = answerChunks(to: request, system: system { $0.openFolder = { _ in -code } })

    guard case .failure(.helperFailed(code)) = ending(of: chunks, to: request) else {
        Issue.record("the answer was not refused")
        return
    }
}

/// Açılan şey istenen klasör değilse, onu açan ne derse desin okunmaz
/// What was opened is not read if it is not the folder that was asked for, whatever opened it
@Test func theIdentityIsCheckedOnTheOpenFolder() throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    try fixture.directory("decoy")
    let decoy = Array(fixture.path("decoy").utf8)
    let listed = Atomic<Int>(0)
    var counting = scanner()
    counting.didList = { _ in listed.wrappingAdd(1, ordering: .relaxed) }

    let chunks = answerChunks(
        to: request,
        system: system {
            $0.openFolder = { _ in HelperSystem.openFolder(decoy) }
            $0.scanner = counting
        })

    #expect(listed.load(ordering: .relaxed) == 0)
    #expect(marked(try merged(request, chunks)).isEmpty)
    #expect(try eventually { try fixture.openDescriptorCount() == 0 })
}
