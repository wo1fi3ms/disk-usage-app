import AdminScan
import Darwin
import Dispatch
import Foundation
import ScanCore
import Synchronization

/// Tek bir klasörün açılması, kendi iş parçacığında: yanıt vermeyen bir birimde `open` sonsuza dek
/// bekleyebilir ve kesilemez. Vazgeçilirse iş parçacığı takılı sayılır, sistem çağrısı dönünce
/// getirdiği tanıtıcıyı kapatıp çıkar.
///
/// The opening of one folder, on a thread of its own: on a volume that does not answer, `open` can
/// wait for ever and cannot be interrupted. If it is given up, the thread counts as stuck; when the
/// system call returns it closes what it brought and leaves.
final class FolderOpening: Sendable {
    enum Outcome: Sendable {
        case opened(Int32)
        case refused(FolderOutcome)
        case failed(code: Int32)
    }

    private enum State {
        case running
        case ended(Outcome)
        case givenUp
    }

    private let state = Mutex(State.running)
    private let isOver = DispatchSemaphore(value: 0)
    private let stuck: StuckWorkers

    init(stuck: StuckWorkers, _ work: @escaping @Sendable () -> Outcome) {
        self.stuck = stuck
        let thread = Thread { [self] in
            let outcome = work()
            let isWanted = state.withLock { state in
                if case .givenUp = state {
                    return false
                }
                state = .ended(outcome)
                return true
            }
            if isWanted {
                isOver.signal()
                return
            }
            if case .opened(let descriptor) = outcome {
                close(descriptor)
            }
            stuck.add(-1)
        }
        thread.name = "admin-scan-open"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Bir kez çağrılır; vazgeçildiyse `nil` / Called once; `nil` if it was given up
    func wait() -> Outcome? {
        isOver.wait()
        return state.withLock { state in
            if case .ended(let outcome) = state { outcome } else { nil }
        }
    }

    /// Bitmişse bir şey değişmez; sonucu `wait` verir
    /// Changes nothing if it has ended; `wait` gives the outcome
    func giveUp() {
        let isRunning = state.withLock { state in
            guard case .running = state else {
                return false
            }
            state = .givenUp
            stuck.add(1)
            return true
        }
        if isRunning {
            isOver.signal()
        }
    }
}
