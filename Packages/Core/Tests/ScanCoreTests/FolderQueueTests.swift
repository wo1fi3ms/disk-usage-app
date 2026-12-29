import Foundation
import Synchronization
import Testing

@testable import ScanCore

private typealias Queue = FolderQueue<Int, Int>

/// Süre yalnızca takılan testi adıyla düşürmek içindir
/// The deadline is only there to fail a hung test by name
private func arrive(_ done: DispatchSemaphore, _ count: Int = 1) {
    for _ in 0..<count where done.wait(timeout: .now() + .seconds(120)) == .timedOut {
        Issue.record("a worker did not finish")
        return
    }
}

/// `count` iş parçacığında `work` çalıştırır ve hepsi bitince döner
/// Runs `work` on `count` threads and returns when all have finished
private func onThreads(_ count: Int, _ work: @escaping @Sendable () -> Void) {
    let done = DispatchSemaphore(value: 0)
    for _ in 0..<count {
        Thread {
            work()
            done.signal()
        }.start()
    }
    arrive(done, count)
}

/// Her iş iki yeni iş doğurur; hiç iş kaybolmaz ve tur sonunu tek bir işçi öğrenir
/// Every job spawns two more; no job is lost and exactly one worker is told of the round end
@Test func aGrowingTreeOfJobsIsDrainedOnceWithEveryOutput() {
    for _ in 0..<50 {
        let queue = Queue(workers: 8, stuck: StuckWorkers())
        let rounds = Mutex<[[Int]]>([])
        let results = Mutex<[[Int]]>([])
        queue.push(1)

        onThreads(8) {
            while true {
                switch queue.take() {
                case .job(let job):
                    if job < 128 {
                        queue.push(2 * job)
                        queue.push(2 * job + 1)
                    }
                    queue.done(job)
                case .drained(let round, let outputs):
                    rounds.withLock { $0.append(outputs.sorted()) }
                    if round == 1 {
                        queue.push(1_000)
                        queue.done(nil)
                    } else {
                        queue.finish()
                        queue.done(nil)
                    }
                case .stopped:
                    if case .finished(let outputs) = queue.leave() {
                        results.withLock { $0.append(outputs.sorted()) }
                    }
                    return
                }
            }
        }

        let first = Array(1...255)
        #expect(rounds.withLock { $0 } == [first, first + [1_000]])
        // Sonucu yalnızca son çıkan alır / Only the last to leave gets the outcome
        #expect(results.withLock { $0 } == [first + [1_000]])
    }
}

@Test func aWaitingWorkerMakesTheQueueHungryAndIsWokenByAPush() {
    let queue = Queue(workers: 2, stuck: StuckWorkers())
    queue.push(1)
    guard case .job = queue.take() else {
        Issue.record("expected the job")
        return
    }
    #expect(!queue.isHungry)
    let got = Mutex<Int?>(nil)
    let done = DispatchSemaphore(value: 0)
    Thread {
        if case .job(let job) = queue.take() {
            got.withLock { $0 = job }
        }
        done.signal()
    }.start()
    let deadline = ContinuousClock.now + .seconds(120)
    while !queue.isHungry, ContinuousClock.now < deadline {
        usleep(100)
    }
    #expect(queue.isHungry)

    queue.push(7)

    arrive(done)
    #expect(got.withLock { $0 } == 7)
    #expect(!queue.isHungry)
}

@Test func failingWakesEveryWaiterAndGivesTheFirstError() {
    let queue = Queue(workers: 4, stuck: StuckWorkers())
    queue.push(1)
    guard case .job = queue.take() else {
        Issue.record("expected the job")
        return
    }
    let stopped = Atomic<Int>(0)
    let outcomes = Mutex<[ScanError]>([])
    let done = DispatchSemaphore(value: 0)
    for _ in 0..<3 {
        Thread {
            if case .stopped = queue.take() {
                stopped.wrappingAdd(1, ordering: .relaxed)
            }
            if case .failed(let error) = queue.leave() {
                outcomes.withLock { $0.append(error) }
            }
            done.signal()
        }.start()
    }

    queue.fail(.treeTooLarge)
    queue.fail(.accessReleased)
    queue.finish()
    arrive(done, 3)
    queue.done(nil)
    if case .failed(let error) = queue.leave() {
        outcomes.withLock { $0.append(error) }
    }

    #expect(queue.isStopped)
    #expect(stopped.load(ordering: .relaxed) == 3)
    #expect(outcomes.withLock { $0 } == [.treeTooLarge])
}

@Test func cancellingCountsTheWorkersStillHereUntilTheyLeave() {
    let stuck = StuckWorkers()
    let queue = Queue(workers: 3, stuck: stuck)
    queue.push(1)
    #expect(queue.leave() == nil)

    queue.cancel()
    queue.cancel()
    queue.finish()
    queue.push(2)

    #expect(stuck.count == 2)
    guard case .stopped = queue.take() else {
        Issue.record("a cancelled queue gives no job")
        return
    }
    #expect(queue.leave() == nil)
    #expect(stuck.count == 1)
    #expect(queue.leave() == nil)
    #expect(stuck.count == 0)
}

@Test func anIdentityIsClaimedOnce() {
    let queue = Queue(workers: 8, stuck: StuckWorkers())
    let won = Atomic<Int>(0)

    onThreads(8) {
        for inode in 0..<100 where queue.claim(FileID(device: 1, inode: UInt64(inode))) {
            won.wrappingAdd(1, ordering: .relaxed)
        }
    }

    #expect(won.load(ordering: .relaxed) == 100)
}

/// Hata veren taramanın çıkmamış işçileri de sayılır; ardından iptal ikinci kez saymaz
/// The workers of a failed scan that have not left count too; a cancel after it adds nothing
@Test func aFailedScanCountsTheWorkersStillHereOnce() {
    let stuck = StuckWorkers()
    let queue = Queue(workers: 2, stuck: stuck)

    queue.fail(.accessReleased)
    #expect(stuck.count == 2)
    queue.cancel()
    #expect(stuck.count == 2)
    #expect(queue.leave() == nil)
    #expect(queue.leave() == nil)
    #expect(stuck.count == 0)
}

@Test func aCancelledMergeStops() throws {
    var builder = try ScanTreeBuilder(
        rootPath: "/r", rootName: Array("r".utf8), root: NewNode(flags: .directory, device: 1))
    for index in 0..<2_000 {
        _ = try builder.append(
            NewNode(flags: .directory, device: 1), name: Array("f\(index)".utf8), to: 0)
    }

    #expect(throws: ScanError.cancelled) {
        try Fragment.merged(
            [Fragment(root: builder)], nameStoreLimit: ScanTreeBuilder.maximumNameStore,
            isCancelled: { true })
    }
}
