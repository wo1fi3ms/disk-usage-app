import Foundation
import Synchronization

/// Takılmış olabilecek işçiler: iptal edilmiş ya da hata vermiş taramaların henüz çıkmamış
/// işçileri.
/// Workers that may be stuck: those of cancelled or failed scans that have not left yet.
package final class StuckWorkers: Sendable {
    static let shared = StuckWorkers()
    /// Bundan fazlası varken yeni tarama başlamaz / With more than this no new scan starts
    static let limit = 16

    private let total = Atomic<Int>(0)

    var count: Int { total.load(ordering: .relaxed) }
    package var isOverLimit: Bool { count > Self.limit }

    package func add(_ change: Int) {
        total.wrappingAdd(change, ordering: .relaxed)
    }
}

/// İşçilerin ortak noktası: bekleyen klasörler, biten parçalar ve taramanın durumu. İş ağacı
/// yürürken büyür; hiç iş kalmayıp bütün işçiler boşa çıkınca tur biter ve bunu tek bir işçi
/// öğrenir. O işçi ya yeni iş ekler ya da taramayı bitirir.
///
/// Her durum değişikliği `condition` altındadır ve bekleyenlerin hepsini uyandırır. Kilit
/// tutulurken sistem çağrısı yapılmaz; bırakılan işler kilidin dışında yok edilir.
///
/// What the workers share: the folders waiting, the finished fragments and the state of the
/// scan. The work grows while the tree is walked; when nothing is left and every worker is free
/// a round ends, and exactly one worker is told. That worker adds work or ends the scan.
///
/// Every change of state happens under `condition` and wakes all waiters. No system call is made
/// while the lock is held; dropped work is destroyed outside it.
final class FolderQueue<Job: Sendable, Output: Sendable>: @unchecked Sendable {
    enum Step {
        case job(Job)
        /// Tur bitti; `outputs` o ana kadarki bütün parçalardır
        /// The round has ended; `outputs` are all the fragments so far
        case drained(round: Int, outputs: [Output])
        /// Tarama bitti, durdu ya da iptal edildi / The scan has ended, failed or been cancelled
        case stopped
    }

    enum Outcome {
        case finished([Output])
        case failed(ScanError)
    }

    private enum State {
        case running
        case finished
        case failed(ScanError)
        case cancelled
    }

    private let condition = NSCondition()
    private var jobs: [Job] = []
    private var outputs: [Output] = []
    private var claimed: Set<FileID> = []
    /// İş ya da tur sonu üzerinde çalışan işçiler / Workers on a job or a round end
    private var busy = 0
    private var waiting = 0
    private var round = 0
    private var state = State.running
    /// Henüz çıkmamış işçiler / Workers that have not left
    private var alive: Int
    private let stuck: StuckWorkers
    private var isCountedAsStuck = false
    /// Kilitsiz okunan iki özet / Two summaries read without the lock
    private let stopping = Atomic<Bool>(false)
    private let hunger = Atomic<Int>(0)

    init(workers: Int, stuck: StuckWorkers) {
        alive = workers
        self.stuck = stuck
    }

    /// Her klasörde ve her dilimde okunur / Read at every folder and every batch
    var isStopped: Bool { stopping.load(ordering: .relaxed) }

    /// Boşta bekleyip işi olmayan işçi var: iş paylaşmaya değer
    /// A worker waits without work, so it is worth sharing some
    var isHungry: Bool { hunger.load(ordering: .relaxed) > 0 }

    func push(_ job: Job) {
        condition.lock()
        defer { condition.unlock() }
        guard case .running = state else {
            return
        }
        jobs.append(job)
        updateHunger()
        condition.broadcast()
    }

    /// Bir iş ya da tur sonu gelene veya tarama durana kadar bekler. `.job` ve `.drained` alan
    /// işçi `done` çağırmalıdır.
    /// Waits for a job or a round end, or until the scan stops. A worker given `.job` or
    /// `.drained` has to call `done`.
    func take() -> Step {
        condition.lock()
        defer { condition.unlock() }
        waiting += 1
        updateHunger()
        while case .running = state, jobs.isEmpty, busy > 0 {
            condition.wait()
        }
        waiting -= 1
        defer { updateHunger() }
        guard case .running = state else {
            return .stopped
        }
        busy += 1
        if let job = jobs.popLast() {
            return .job(job)
        }
        round += 1
        return .drained(round: round, outputs: outputs)
    }

    func done(_ output: Output?) {
        condition.lock()
        defer { condition.unlock() }
        busy -= 1
        if let output, case .running = state {
            outputs.append(output)
        }
        if busy == 0 {
            condition.broadcast()
        }
    }

    /// Bir kimliği ilk isteyen alır / The first to ask for an identity gets it
    func claim(_ file: FileID) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return claimed.insert(file).inserted
    }

    func finish() {
        end(.finished)
    }

    func fail(_ error: ScanError) {
        end(.failed(error))
    }

    /// Hiçbir şeyi beklemez. Kalan işçiler takılmış sayılır ve çıktıkça sayıdan düşer.
    /// Waits for nothing. The workers still here count as stuck until each one leaves.
    func cancel() {
        condition.lock()
        defer { condition.unlock() }
        if case .cancelled = state {
            return
        }
        state = .cancelled
        stopping.store(true, ordering: .relaxed)
        countAsStuck()
        condition.broadcast()
    }

    /// Her işçi çıkarken bir kez çağırır. İptal edilmediyse sonuncusu sonucu alır.
    /// Every worker calls this once as it leaves. Unless cancelled, the last one is given the
    /// outcome.
    func leave() -> Outcome? {
        var dropped: ([Job], [Output]) = ([], [])
        condition.lock()
        defer {
            condition.unlock()
            withExtendedLifetime(dropped) {}
        }
        alive -= 1
        if isCountedAsStuck {
            stuck.add(-1)
        }
        let outcome: Outcome?
        switch state {
        case .cancelled:
            dropped = (jobs, outputs)
            (jobs, outputs) = ([], [])
            return nil
        case .failed(let error):
            outcome = .failed(error)
        case .finished:
            outcome = .finished(outputs)
        case .running:
            // İşçiler yalnızca tarama bitince çıkar / Workers leave only when the scan has ended
            outcome = .failed(.systemFailure(code: 0))
        }
        guard alive == 0 else {
            return nil
        }
        dropped = (jobs, outputs)
        (jobs, outputs) = ([], [])
        return outcome
    }

    private func end(_ ending: State) {
        condition.lock()
        defer { condition.unlock() }
        guard case .running = state else {
            return
        }
        state = ending
        stopping.store(true, ordering: .relaxed)
        if case .failed = ending {
            countAsStuck()
        }
        condition.broadcast()
    }

    /// Kilit altında, bir kez / Under the lock, once
    private func countAsStuck() {
        guard !isCountedAsStuck else {
            return
        }
        isCountedAsStuck = true
        stuck.add(alive)
    }

    private func updateHunger() {
        hunger.store(waiting - jobs.count, ordering: .relaxed)
    }
}
