import Darwin
import FileAccess
import Foundation
import Observation
import ScanCore
import VolumeInfo

/// Taranacak konum hakkında, taramadan önce bilinmesi gerekenler
/// What has to be known about a location before it is scanned
public struct ScanTarget: Equatable, Sendable {
    /// Sembolik bağsız yol / The path free of symbolic links
    public let path: String
    /// Bulunduğu birim; okunamadıysa `nil` / The volume it is on; `nil` if unknown
    public let volume: VolumeLocation?
    /// `errno`; konum okunabildiyse `nil` / `errno`; `nil` if the location could be looked at
    public let failure: Int32?
    public let isFolder: Bool

    public init(path: String, volume: VolumeLocation?, failure: Int32? = nil, isFolder: Bool = true)
    {
        self.path = path
        self.volume = volume
        self.failure = failure
        self.isFolder = isFolder
    }

    /// Dosya sistemine sorar; ağ biriminde bekleyebilir
    /// Asks the file system; can wait on a network volume
    static func inspect(_ path: String) -> ScanTarget {
        let volume = Volumes.location(of: path)
        // Ağ birimine daha fazla dokunulmaz / A network volume is not touched any further
        if let volume, !volume.isLocal {
            return ScanTarget(path: path, volume: volume)
        }
        var status = stat()
        guard stat(path, &status) == 0 else {
            return ScanTarget(path: path, volume: volume, failure: errno)
        }
        var resolved = path
        if let found = realpath(path, nil) {
            resolved = String(cString: found)
            free(found)
        }
        return ScanTarget(
            path: resolved, volume: volume, isFolder: status.st_mode & S_IFMT == S_IFDIR)
    }

    /// Taramaya hiç başlamadan reddetme nedeni / Why it is refused before a scan starts
    var refusal: Problem? {
        if volume?.isLocal == false {
            return .networkVolume
        }
        if failure == ENOENT || failure == ENOTDIR {
            return .folderGone
        }
        // Öteki hataları tarayıcı bildirir / The scanner reports other errors
        if failure == nil, !isFolder {
            return .notAFolder
        }
        return nil
    }
}

/// Uygulamanın dış dünyayla temas noktaları; testler hepsini değiştirir
/// Where the app touches the outside world; tests replace all of it
public struct SessionEnvironment: Sendable {
    public var starter: any ScanStarting = TreeScanStarter()
    public var picker: any LocationAccess = OpenPanelLocationAccess()
    /// İkisi de dosya sistemine sorar; ana iş parçacığı dışında çağrılır
    /// Both ask the file system; they are called off the main thread
    public var inspect: @Sendable (String) -> ScanTarget = { ScanTarget.inspect($0) }
    public var listDisks: @Sendable () -> [Disk] = { Volumes.disks() }
    /// Beklemeden okunan bağlama tablosu / The mount table, read without waiting
    public var mountPoints: @Sendable () -> Set<String> = {
        Set(Volumes.mounted().map(\.mountPoint))
    }

    public init() {}
}

/// Uygulamanın tek penceresinin durumu: başlangıç, tarama, sonuç ya da bir hata. Dosya sistemine
/// soran her iş ana aktörün dışındadır.
///
/// The state of the app's one window: start, scanning, a result or a problem. Everything that
/// asks the file system is off the main actor.
@MainActor
@Observable
public final class SessionModel {
    public enum Screen {
        case start
        case scanning(ScanStatus)
        case browsing(BrowserModel)
        case problem(Problem)
    }

    /// Taranan ya da taranmış konum / The location being or having been scanned
    fileprivate struct Source {
        let lease: AccessLease
        /// Açma panelinden gelen konumda `nil`; ad yoldan alınır
        /// `nil` for a location from the panel; the name comes from the path
        let title: String?
        /// Konumun birimi; çıkarıldı mı diye bakmak için
        /// The volume of the location, to see whether it was ejected
        var mountPoint: String?
        var path: String?
    }

    public private(set) var screen: Screen = .start
    public private(set) var disks: [Disk] = []
    /// Ret ekranından dönülebilecek sonuç / A result to go back to from a refusal
    public private(set) var keptResult: BrowserModel?

    @ObservationIgnored private let environment: SessionEnvironment
    @ObservationIgnored private var source: Source?
    @ObservationIgnored private var keptSource: Source?
    @ObservationIgnored private var scan: (any RunningScan)?
    /// Her yeni istekte artar; eski numaralı hiçbir sonuç uygulanmaz
    /// Rises with every new request; nothing with an old number is applied
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var isChoosing = false
    @ObservationIgnored private var refresh = 0
    /// Testlerin beklediği süren iş / The work under way, which tests wait for
    @ObservationIgnored private(set) var work: Task<Void, Never>?

    public init(environment: SessionEnvironment = SessionEnvironment()) {
        self.environment = environment
    }

    public var canRescan: Bool {
        switch screen {
        // Yeni bir seçime bakılırken görünen sonuç yeniden taranmaz
        // The result on screen is not rescanned while a new choice is being looked at
        case .browsing: keptResult == nil
        case .problem(let problem): problem.canRetry && source != nil
        case .start, .scanning: false
        }
    }

    public var isScanning: Bool {
        if case .scanning = screen {
            return true
        }
        return false
    }

    /// Yanıt beklemeyen bir birim yüzünden eski liste geç gelebilir; yalnızca en yenisi uygulanır
    /// A volume that is slow to answer can make an old list arrive late; only the newest counts
    public func refreshDisks() async {
        refresh += 1
        let number = refresh
        let list = environment.listDisks
        let found = await offMain { list() }
        if number == refresh {
            disks = found
        }
    }

    /// Yeni bir seçime bakılıyor ve eski sonuç hâlâ ekranda
    /// A new choice is being looked at and the result before it is still on screen
    public var isLookingAtChoice: Bool {
        if case .browsing = screen {
            return keptResult != nil
        }
        return false
    }

    // MARK: Konum seçme / Choosing a location

    public func chooseFolder() async {
        guard !isChoosing, scan == nil else {
            return
        }
        isChoosing = true
        defer { isChoosing = false }
        if let lease = await environment.picker.selectLocation() {
            open(lease, title: nil)
        }
    }

    public func scanDisk(_ disk: Disk) async {
        let access = MountPointLocationAccess(mountPoint: disk.mountPoint)
        if let lease = await access.selectLocation() {
            open(lease, title: disk.name)
        }
    }

    /// Bırakılan öğe / A dropped item
    public func drop(_ access: any LocationAccess) async {
        if let lease = await access.selectLocation() {
            open(lease, title: nil)
        }
    }

    /// Yeni bir konumu tarar. Konum reddedilirse eldeki sonuç korunur. Süren bir tarama başka bir
    /// seçim için bırakılmaz: reddedilen bir bırakma onu yok ederdi. Önce iptal edilir.
    ///
    /// Scans a new location. If it is refused, the result at hand is kept. A running scan is not
    /// given up for another choice: a drop that is then refused would have destroyed it. It has
    /// to be cancelled first.
    public func open(_ lease: AccessLease, title: String?) {
        guard scan == nil else {
            lease.release()
            return
        }
        start(Source(lease: lease, title: title), keepingResult: true)
    }

    public func rescan() {
        guard canRescan, let source else {
            return
        }
        start(source, keepingResult: false)
    }

    /// İptal hemen başlangıca döner; yarım sonuç yoktur
    /// A cancel returns to the start at once; there is no partial result
    public func cancel() {
        if isScanning {
            backToStart()
        } else if isLookingAtChoice {
            // Yalnızca yeni seçim geri alınır; ekrandaki sonuç kalır
            // Only the new choice is taken back; the result on screen stays
            stopWork()
            source?.lease.release()
            source = keptSource
            keptSource = nil
            keptResult = nil
        }
    }

    public func backToStart() {
        stopWork()
        dropKeptResult()
        source?.lease.release()
        source = nil
        screen = .start
    }

    /// Reddedilen bir seçimden önceki sonuca döner / Returns to the result before a refusal
    public func backToResult() {
        guard let keptResult, let keptSource else {
            return
        }
        source = keptSource
        screen = .browsing(keptResult)
        self.keptResult = nil
        self.keptSource = nil
    }

    /// Bir birim ayrıldı: taranan ya da taranmakta olan onun üzerindeyse ağaç bırakılır
    /// A volume went away: a tree or scan of something on it is dropped
    public func volumeDidUnmount(_ mountPoint: String) {
        volumeWentAway(mountPoint, saying: .diskEjected)
    }

    /// Adı değişen birimin bağlama noktası da değişir: ağaçtaki yollar artık yoktur
    /// A renamed volume gets a new mount point: the paths of the tree are gone
    public func volumeDidRename(from oldMountPoint: String) {
        volumeWentAway(oldMountPoint, saying: .diskRenamed)
    }

    private func volumeWentAway(_ mountPoint: String, saying problem: Problem) {
        if let keptSource, keptSource.isOn(mountPoint) {
            // Yeni seçime bakılırken hâlâ ekranda olabilir
            // It can still be on screen while a new choice is being looked at
            if case .browsing(let shown) = screen, shown === keptResult {
                screen = .scanning(ScanStatus(title: ""))
            }
            dropKeptResult()
        }
        guard let source, source.isOn(mountPoint) else {
            return
        }
        stopWork()
        source.lease.release()
        self.source = nil
        screen = .problem(problem)
    }

    /// Yeniden denemenin işe yaramayacağı durumda kira hemen bırakılır
    /// Where trying again cannot help, the lease is let go of at once
    private func end(with problem: Problem) {
        if !problem.canRetry {
            source?.lease.release()
            source = nil
        }
        screen = .problem(problem)
    }

    // MARK: Tarama / Scanning

    private func stopWork() {
        attempt += 1
        scan?.cancel()
        scan = nil
        work?.cancel()
        work = nil
    }

    private func dropKeptResult() {
        keptSource?.lease.release()
        keptSource = nil
        keptResult = nil
    }

    private func start(_ new: Source, keepingResult: Bool) {
        stopWork()
        // Ret olursa dönülecek sonuç yalnızca yeni bir seçimde saklanır
        // A result to go back to is kept for a new choice only
        // Önceki seçime hâlâ bakılıyorsa sonuç zaten saklıdır; `source` o seçimindir
        // If the choice before is still being looked at, the result is kept already, and
        // `source` is that choice's
        if keepingResult, keptResult == nil, case .browsing(let browser) = screen {
            keptResult = browser
            keptSource = source
        } else {
            if !keepingResult {
                dropKeptResult()
            }
            // Aynı kirayla yeniden tarama kirayı bırakmaz / A rescan keeps its own lease
            if source?.lease !== new.lease {
                source?.lease.release()
            }
        }
        source = new
        if keptResult == nil {
            screen = .scanning(ScanStatus(title: new.title ?? ""))
        }
        let number = attempt
        work = Task { [weak self] in
            await self?.run(new, attempt: number)
        }
    }

    private func run(_ new: Source, attempt number: Int) async {
        guard let url = try? new.lease.location() else {
            return
        }
        let path = url.path(percentEncoded: false)
        let inspect = environment.inspect
        let target = await offMain { inspect(path) }
        guard number == attempt else {
            return
        }
        if let refusal = target.refusal {
            new.lease.release()
            source = nil
            screen = .problem(refusal)
            return
        }
        // Seçim kabul edildi; önceki sonuç artık tutulmaz
        // The choice is accepted; the earlier result is let go of
        dropKeptResult()
        let title = title(of: new, at: target)
        let mountPoint = target.volume?.mountPoint
        source?.mountPoint = mountPoint
        source?.path = target.path
        screen = .scanning(ScanStatus(title: title))

        let result: Result<any TreeReading, ScanError>
        do throws(ScanError) {
            let running = try environment.starter.start(new.lease)
            scan = running
            let reader = Task { [weak self] in
                for await progress in running.progress {
                    self?.apply(progress, attempt: number, rootPath: target.path)
                }
            }
            defer { reader.cancel() }
            result = .success(try await running.tree())
        } catch {
            result = .failure(error)
        }
        guard number == attempt else {
            return
        }
        scan = nil

        let isEjected = mountPoint.map { !environment.mountPoints().contains($0) } ?? false
        switch result {
        case .failure(let error):
            guard let problem = Problem(error) else {
                return
            }
            end(with: isEjected ? .diskEjected : problem)
        case .success(let tree):
            if isEjected {
                end(with: .diskEjected)
                return
            }
            if case .scanning(var status) = screen {
                status.isFinishing = true
                screen = .scanning(status)
            }
            if let problem = Problem(emptyRootOf: tree) {
                end(with: problem)
                return
            }
            let unreadable = await offMain { BrowserModel.unreadableFolders(in: tree) }
            guard number == attempt else {
                return
            }
            screen = .browsing(
                BrowserModel(
                    tree: tree, rootName: title, rootIsDisk: target.path == mountPoint,
                    unreadableFolderCount: unreadable))
        }
    }

    private func apply(_ progress: ScanProgress, attempt number: Int, rootPath: String) {
        guard number == attempt, progress.scan == scan?.number, case .scanning(var status) = screen
        else {
            return
        }
        status.update(progress, rootPath: rootPath)
        screen = .scanning(status)
    }

    private func title(of source: Source, at target: ScanTarget) -> String {
        if let title = source.title {
            return title
        }
        if let disk = disks.first(where: { $0.mountPoint == target.path }) {
            return disk.name
        }
        let last = URL(filePath: target.path).lastPathComponent
        return last.isEmpty ? target.path : last
    }
}

extension SessionModel.Source {
    /// Konum bu bağlama noktasında ya da altında mı / Whether it is at or below this mount point
    fileprivate func isOn(_ unmounted: String) -> Bool {
        let base = unmounted.hasSuffix("/") ? String(unmounted.dropLast()) : unmounted
        // Başlangıç diski ayrılmaz / The start-up disk does not go away
        guard !base.isEmpty else {
            return false
        }
        if mountPoint == base {
            return true
        }
        return path == base || path?.hasPrefix(base + "/") == true
    }
}

/// Bekleyebilecek bir dosya sistemi sorusunu ortak havuzun dışında çalıştırır
/// Runs a question to the file system that may wait, off the shared pool
private func offMain<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(returning: work())
        }
    }
}
