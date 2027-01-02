import Foundation
import LeasedAccess
import Synchronization

/// Süren bir taramanın anlık durumu. Sayılar yaklaşıktır: sabit bağlı dosya payıyla, saf
/// kopyalar bir kez sayılır.
/// How a running scan stands. The numbers are approximate: a file with hard links counts by its
/// share, pure copies count once.
public struct ScanProgress: Equatable, Sendable {
    /// Taramanın numarası; eski numaralı değer atılır
    /// The number of the scan; a value with an old number is to be discarded
    public let scan: Int
    /// Bulunan öğe sayısı / Items found
    public let items: Int
    /// Bulunan ayrılmış bayt / Allocated bytes found
    public let allocatedBytes: UInt64
    /// Okunmakta olan klasörlerden birinin tam yolu
    /// The full path of one of the folders being read
    public let folder: String
    /// Bütün bir birim taranıyorsa taramadan önceki kullanım; yaklaşık yüzde
    /// `allocatedBytes`'ın buna oranıdır. Klasör taramasında `nil`, yüzde gösterilmez.
    /// The used space before the scan when a whole volume is scanned; the approximate share done
    /// is `allocatedBytes` over this. `nil` for a folder scan, which has no percentage.
    /// Kısmen değiştirilmiş klonlar yüzünden oran 1'i geçebilir; arayüz sınırlamalıdır.
    /// With partly changed clones the share can pass 1; the interface has to cap it.
    public let volumeUsedBytes: UInt64?
    /// Bütün klasörler okundu, işçilerin parçaları tek ağaca birleştiriliyor. Ardından değer
    /// gelmez; uzun ağaçta bu aşama gözle görülür sürer.
    /// Every folder has been read and the pieces of the workers are being joined into one tree.
    /// No value follows; for a large tree this stage takes long enough to be seen.
    public let isMerging: Bool

    package init(
        scan: Int, items: Int, allocatedBytes: UInt64, folder: String, volumeUsedBytes: UInt64?,
        isMerging: Bool = false
    ) {
        self.scan = scan
        self.items = items
        self.allocatedBytes = allocatedBytes
        self.folder = folder
        self.volumeUsedBytes = volumeUsedBytes
        self.isMerging = isMerging
    }
}

/// Başlatılmış bir tarama. `cancel` beklemez. Durdurmanın yolu `cancel`'dır; yalnızca kirayı
/// bırakmak, sistem çağrısındaki işçiler dönene dek sonucu getirmez. Bu değer yaşadıkça ağacı da
/// tutar; yeni taramada eskisi bırakılmalıdır.
///
/// A scan that has been started. `cancel` does not wait. `cancel` is the way to stop it;
/// releasing the lease alone gives no result until workers inside system calls return. The value
/// keeps the tree for as long as it lives; let go of the old one when scanning again.
public struct Scan: Sendable {
    /// Süreçte artan numara / Rises within the process
    public let number: Int
    /// Saniyede en çok 10 değer; yalnızca en yenisi tutulur. Tarama bitince ya da iptal edilince
    /// akış biter. Tek bir okuyucu içindir.
    /// At most 10 values a second; only the newest is kept. The stream ends when the scan ends or
    /// is cancelled. It is for a single reader; cancelling the task that reads it ends it for good.
    /// Son değer toplam değildir; toplamlar ağaçtadır.
    /// The last value is not the total; the totals are in the tree.
    public let progress: AsyncStream<ScanProgress>
    let run: ScanRun

    /// Sonucu bekler. İptal edilmişse `.cancelled` atar. Bekleyen görev iptal edilirse tarama da
    /// iptal edilir.
    /// Waits for the result. Throws `.cancelled` if cancelled. Cancelling the waiting task
    /// cancels the scan too.
    public func tree() async throws(ScanError) -> ScanTree {
        let run = run
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                run.completion.onFinish { continuation.resume(returning: $0) }
            }
        } onCancel: {
            run.cancel()
        }
        return try result.get().tree
    }

    /// Hemen döner; işçiler beklenmez ve sonradan getirdikleri atılır. Bitmiş tarama ağacını
    /// korur.
    /// Returns at once; the workers are not waited for and what they bring later is discarded. A
    /// scan that had already finished keeps its tree.
    public func cancel() {
        run.cancel()
    }
}

/// Taramanın sonucu; yalnızca ilk verilen geçerlidir
/// The result of a scan; only the first one given counts
final class ScanCompletion: Sendable {
    typealias Value = Result<(tree: ScanTree, details: [FileDetail]), ScanError>
    typealias Handler = @Sendable (Value) -> Void

    private struct State {
        var value: Value?
        var handlers: [Handler] = []
    }

    private let state = Mutex(State())

    var isFinished: Bool {
        state.withLock { $0.value != nil }
    }

    /// Değer ilk kez veriliyorsa `true` / `true` if this value is the first
    @discardableResult
    func finish(_ value: Value) -> Bool {
        let handlers: [Handler]? = state.withLock { state in
            guard state.value == nil else {
                return nil
            }
            state.value = value
            let handlers = state.handlers
            state.handlers = []
            return handlers
        }
        for handler in handlers ?? [] {
            handler(value)
        }
        return handlers != nil
    }

    /// Sonuç hazırsa hemen çağrılır / Called at once if the result is already there
    func onFinish(_ handler: @escaping Handler) {
        let value: Value? = state.withLock { state in
            if state.value == nil {
                state.handlers.append(handler)
            }
            return state.value
        }
        if let value {
            handler(value)
        }
    }

    /// Çağıran iş parçacığını engeller / Blocks the calling thread
    func wait() -> Value {
        let done = DispatchSemaphore(value: 0)
        let box = Mutex<Value?>(nil)
        onFinish { value in
            box.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        return box.withLock { $0! }
    }
}

/// Ağacın bir kez sayacağı bloklar: aynı klon kimliği ve ayrılmış boyut. Aygıt gerekmez: taramanın
/// girdiği tek öteki birim Data'dır ve System ile aynı aygıt numarasını taşır.
/// Blocks the tree will count once: the same clone id and allocated size. The device is not
/// needed: the only other volume a scan enters is Data, which has the device number of System.
struct CloneStream: Hashable, Sendable {
    let cloneID: UInt64
    let bytes: UInt64
}

/// İşçilerin ortak sayaçları; aralığı dolunca bir değer yayınlar
/// The counters of the workers; publishes a value once the interval has passed
final class ProgressMeter: Sendable {
    private struct State {
        var items = 0
        var bytes: UInt64 = 0
        var volumeUsed: UInt64?
        var lastPublished: ContinuousClock.Instant?
        /// Baytı sayılmış klonlar; birleştirme başlayınca bırakılır
        /// The clones whose bytes are counted; let go once the merge starts
        var seen: Set<CloneStream> = []
    }

    private let scan: Int
    private let interval: Duration
    private let state = Mutex(State())
    private let continuation: AsyncStream<ScanProgress>.Continuation

    init(
        scan: Int, interval: Duration,
        continuation: AsyncStream<ScanProgress>.Continuation
    ) {
        self.scan = scan
        self.interval = interval
        self.continuation = continuation
    }

    func setVolumeUsed(_ bytes: UInt64?) {
        state.withLock { $0.volumeUsed = bytes }
    }

    /// `folder` yalnızca yayın zamanı gelmişse çağrılır
    /// `folder` is called only when a value is due
    /// `clones` içindekiler `bytes`'a dahil değildir; her biri yalnızca ilk görüldüğünde eklenir
    /// What is in `clones` is not part of `bytes`; each is added when first seen only
    func add(
        items: Int, bytes: UInt64, clones: [CloneStream] = [],
        folder: () -> String
    ) {
        let now = ContinuousClock.now
        let due: (items: Int, bytes: UInt64, volumeUsed: UInt64?)? = state.withLock { state in
            state.items += items
            state.bytes = saturatingSum(state.bytes, bytes)
            for clone in clones where state.seen.insert(clone).inserted {
                state.bytes = saturatingSum(state.bytes, clone.bytes)
            }
            if let last = state.lastPublished, now - last < interval {
                return nil
            }
            state.lastPublished = now
            return (state.items, state.bytes, state.volumeUsed)
        }
        guard let due else {
            return
        }
        let value = ScanProgress(
            scan: scan, items: due.items, allocatedBytes: due.bytes, folder: folder(),
            volumeUsedBytes: due.volumeUsed)
        // Yol kurulurken daha yenisi yayınlandıysa bu atılır; sayılar geri gitmez
        // Dropped if a newer one was published while the path was built; numbers never go back
        state.withLock { state in
            if state.lastPublished == now {
                _ = continuation.yield(value)
            }
        }
    }

    /// Birleştirme başlıyor; aralık beklenmez. Klasör verilmez.
    /// The merge starts; the interval is not waited for. No folder is given.
    func merging() {
        state.withLock { state in
            state.lastPublished = ContinuousClock.now
            state.seen = []
            _ = continuation.yield(
                ScanProgress(
                    scan: scan, items: state.items, allocatedBytes: state.bytes, folder: "",
                    volumeUsedBytes: state.volumeUsed, isMerging: true))
        }
    }

    func finish() {
        continuation.finish()
    }
}
