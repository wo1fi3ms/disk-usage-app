import Darwin
import Foundation
import LeasedAccess
import Synchronization
import TestSupport
import Testing

@testable import ScanCore

/// İşçileri sistem çağrısındaymış gibi tutar; `open` hepsini bırakır
/// Holds workers as if inside a system call; `open` lets them all go
private final class Gate: Sendable {
    private let entered = DispatchSemaphore(value: 0)
    private let released = DispatchSemaphore(value: 0)

    func pass() {
        entered.signal()
        released.wait()
        // Sıradakini de bırak / Let the next one go too
        released.signal()
    }

    /// Süre yalnızca takılan testi adıyla düşürmek içindir
    /// The deadline is only there to fail a hung test by name
    func waitForArrivals(_ count: Int) {
        for _ in 0..<count where entered.wait(timeout: .now() + .seconds(120)) == .timedOut {
            Issue.record("no worker arrived")
            return
        }
    }

    func open() {
        released.signal()
    }
}

private func wait(until condition: () -> Bool) {
    let deadline = ContinuousClock.now + .seconds(120)
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("timed out")
            return
        }
        usleep(1_000)
    }
}

private func leasedEnd(_ fixture: FixtureTree) -> (AccessLease, @Sendable () -> Bool) {
    let ended = Mutex(false)
    let lease = AccessLease.forTesting(directory: fixture.url) {
        ended.withLock { $0 = true }
    }
    return (lease, { ended.withLock { $0 } })
}

@Test func cancellingDoesNotWaitForAWorkerStuckInACall() async throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("stuck")
    try fixture.file("stuck/inside", size: 10)
    try fixture.directory("fine")
    var status = stat()
    #expect(lstat(fixture.path("stuck"), &status) == 0)
    let stuckInode = status.st_ino
    let gate = Gate()
    var scanner = scanner()
    scanner.stuckWorkers = StuckWorkers()
    let list = scanner.bulkList
    scanner.bulkList = { descriptor, request, buffer in
        var status = stat()
        if fstat(descriptor, &status) == 0, status.st_ino == stuckInode {
            gate.pass()
        }
        return list(descriptor, &request, buffer)
    }
    let (lease, hasEnded) = leasedEnd(fixture)

    let scan = try scanner.start(lease)
    gate.waitForArrivals(1)
    let clock = ContinuousClock()
    let elapsed = clock.measure {
        scan.cancel()
        lease.release()
        // Sonuç `cancel` dönerken hazırdır / The result is ready as `cancel` returns
        #expect(scan.run.completion.isFinished)
    }

    #expect(elapsed < .milliseconds(200))
    await #expect(throws: ScanError.cancelled) { try await scan.tree() }
    // Takılı işçi sayılır ve erişim onun altından çekilmez
    // The stuck worker is counted and the access is not pulled from under it
    wait { scanner.stuckWorkers.count == 1 }
    #expect(!hasEnded())
    for await _ in scan.progress {}

    gate.open()

    wait { hasEnded() }
    #expect(scanner.stuckWorkers.count == 0)
    #expect(try fixture.openDescriptorCount() == 0)
    // Geç gelen sonuç atılır / The late result is discarded
    await #expect(throws: ScanError.cancelled) { try await scan.tree() }
}

@Test func moreThanSixteenStuckWorkersRefuseANewScan() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let gate = Gate()
    let isOpen = Atomic<Bool>(false)
    var scanner = scanner()
    scanner.stuckWorkers = StuckWorkers()
    scanner.workerDidStart = {
        if !isOpen.load(ordering: .relaxed) {
            gate.pass()
        }
    }
    let lease = lease(fixture)

    for stuck in [8, 16, 24] {
        let scan = try scanner.start(lease)
        gate.waitForArrivals(8)
        scan.cancel()
        #expect(scanner.stuckWorkers.count == stuck)
    }
    #expect(throws: ScanError.tooManyStuckWorkers) { try scanner.start(lease) }
    #expect(throws: ScanError.tooManyStuckWorkers) { try scanner.scan(lease) }

    isOpen.store(true, ordering: .relaxed)
    gate.open()
    wait { scanner.stuckWorkers.count == 0 }

    #expect(throws: Never.self) { try scanner.scan(lease) }
}

/// Rastgele anlarda iptal: her seferinde bütün işçiler çıkar (kira biter) ve tanıtıcı kalmaz
/// Cancelling at random moments: every time all workers leave (the lease ends) and no
/// descriptor stays
@Test func cancellingAtRandomMomentsLeaksNothing() throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }
    for first in 0..<10 {
        try fixture.directory("f\(first)")
        for second in 0..<10 {
            try fixture.directory("f\(first)/g\(second)")
            try fixture.file("f\(first)/g\(second)/file", size: 10)
        }
    }
    var scanner = scanner()
    scanner.stuckWorkers = StuckWorkers()
    scanner.progressInterval = .zero
    let clock = ContinuousClock()
    let full = try clock.measure { _ = try scanner.scan(lease(fixture)) }
    let microseconds = UInt32(max(full / .microseconds(1), 1_000))
    var cancelled = 0

    for _ in 0..<300 {
        let (lease, hasEnded) = leasedEnd(fixture)
        let scan = try scanner.start(lease)
        usleep(UInt32.random(in: 0...microseconds))
        scan.cancel()
        lease.release()
        if case .failure(let error) = scan.run.completion.wait() {
            #expect(error == .cancelled)
            cancelled += 1
        }
        wait { hasEnded() }
    }

    #expect(cancelled > 0)
    #expect(scanner.stuckWorkers.count == 0)
    #expect(try fixture.openDescriptorCount() == 0)
}

@Test func cancellingTheWaitingTaskCancelsTheScan() async throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    let gate = Gate()
    var scanner = scanner()
    scanner.stuckWorkers = StuckWorkers()
    scanner.didList = { _ in gate.pass() }
    let scan = try scanner.start(lease(fixture))
    gate.waitForArrivals(1)

    let waiting = Task { try await scan.tree() }
    waiting.cancel()

    await #expect(throws: ScanError.cancelled) { try await waiting.value }
    gate.open()
    wait { scanner.stuckWorkers.count == 0 }
}

@Test func aScanGivesItsTreeAndAHigherNumberThanTheOneBefore() async throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }
    let scanner = scanner()

    let first = try scanner.start(lease(fixture))
    let second = try scanner.start(lease(fixture))

    #expect(second.number > first.number)
    let tree = try await second.tree()
    #expect(tree.sizes(of: tree.root) == (try await first.tree()).sizes(of: tree.root))
    // İptal, biten taramada bir şeyi değiştirmez / Cancelling a finished scan changes nothing
    first.cancel()
    #expect(throws: Never.self) { try first.run.completion.wait().get() }
}

@Test func progressNamesFoldersOfTheScanAndHasNoVolumeForAFolder() async throws {
    let fixture = try FixtureTree.standard()
    defer { fixture.remove() }
    let gate = Gate()
    var scanner = scanner()
    scanner.workers = 1
    scanner.progressInterval = .zero
    scanner.didList = { name in
        if name == "MacOS" {
            gate.pass()
        }
    }

    let scan = try scanner.start(lease(fixture))
    gate.waitForArrivals(1)
    // Yalnızca en yeni değer tutulur / Only the newest value is kept
    var values = scan.progress.makeAsyncIterator()
    let value = try #require(await values.next())
    gate.open()
    let tree = try await scan.tree()

    #expect(value.scan == scan.number)
    #expect(value.volumeUsedBytes == nil)
    #expect(value.folder == fixture.path("Sample.app/Contents/MacOS"))
    #expect(value.items > 3)
    #expect(value.items <= nodes(of: tree).count)
    #expect(value.allocatedBytes > 0)
    while await values.next() != nil {}
}

@Test func progressOfAWholeVolumeCarriesItsUsedSpace() async throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("volume")
    let image = try MountedImage(in: fixture, image: "image.dmg", mountPoint: "volume")
    defer { #expect(throws: Never.self) { try image.eject() } }
    try fixture.file("volume/file", size: 3_000_000)
    sync()
    let gate = Gate()
    var scanner = scanner()
    scanner.workers = 1
    scanner.progressInterval = .zero
    let isFirst = Atomic<Bool>(true)
    scanner.didList = { _ in
        if isFirst.exchange(false, ordering: .relaxed) {
            gate.pass()
        }
    }

    let scan = try scanner.start(lease(fixture, "volume"))
    gate.waitForArrivals(1)
    var values = scan.progress.makeAsyncIterator()
    let value = try #require(await values.next())
    gate.open()
    _ = try await scan.tree()

    #expect(try #require(value.volumeUsedBytes) >= 3_000_000)
    while await values.next() != nil {}
}

@Test func progressIsPublishedAtMostOncePerInterval() async {
    let (stream, continuation) = AsyncStream.makeStream(of: ScanProgress.self)
    let meter = ProgressMeter(scan: 1, interval: .seconds(60), continuation: continuation)
    let asked = Atomic<Int>(0)

    for _ in 0..<1_000 {
        meter.add(items: 1, bytes: 1) {
            asked.wrappingAdd(1, ordering: .relaxed)
            return "/"
        }
    }
    meter.finish()

    var values: [Int] = []
    for await value in stream {
        values.append(value.items)
    }
    #expect(values == [1])
    // Yol ancak yayın zamanında kurulur / The path is built only when a value is due
    #expect(asked.load(ordering: .relaxed) == 1)
}

/// Süren sayı da kopyaları bir kez sayar / The running count counts copies once too
@Test func theProgressCountsCopiesOnce() async throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.directory("copies")
    try fixture.file("original", size: 2_000_000)
    for number in 0..<20 {
        try fixture.clone("copies/\(number)", of: "original")
    }
    sync()

    let scan = try scanner().start(lease(fixture))
    let tree = try await scan.tree()

    var last: ScanProgress?
    for await value in scan.progress {
        last = value
    }
    #expect(try #require(last).allocatedBytes == tree.sizes(of: tree.root).allocated)
}

@Test func theScannerPublishesAtMostTenTimesASecond() {
    #expect(TreeScanner().progressInterval >= .milliseconds(100))
}

@Test func theLastProgressValueSaysThatTheResultsAreBeingMerged() async throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    try fixture.file("inside", size: 10)

    let scan = try scanner().start(lease(fixture))
    _ = try await scan.tree()
    var values: [ScanProgress] = []
    for await value in scan.progress {
        values.append(value)
    }

    #expect(values.last?.isMerging == true)
    #expect(values.last?.items == 1)
}
