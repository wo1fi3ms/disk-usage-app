import AdminScan
import Foundation
import Synchronization

/// Her taramadan önce, ilk klasör açılmadan, bir yöneticinin onay verip vermediğini söyler
/// Says before every scan, and before the first folder is opened, whether an administrator agreed
public protocol AdministratorCheck: Sendable {
    /// Her tarama için bir kez, taramanın kendi iş parçacığında sorulur; bekleyebilir.
    ///
    /// `proof` uygulamanın gönderdiği bayttır ve güvenilmez. `request` denetlenmiş isteğin bütünü:
    /// rastgele tarama numarası ve klasörler. Onay bu istek için verilmiş olmalı ve bir kez
    /// kullanılmalıdır. Tarama bu arada iptal edilirse `isWithdrawn` doğru olur; o zaman soru
    /// kaldırılıp dönülmelidir, çünkü dönene kadar yeni tarama başlayamaz.
    ///
    /// Asked once for every scan, on the thread of that scan; it may wait.
    ///
    /// `proof` is what the app sent and is not to be trusted. `request` is the whole request, which
    /// has been checked: the random scan number and the folders. The confirmation has to be for
    /// this request and to be used once. `isWithdrawn` turns true if the scan is cancelled
    /// meanwhile; then the question has to be taken back and the call has to return, since no new
    /// scan can start before it does.
    func isConfirmed(
        _ proof: Data, for request: Data, isWithdrawn: @escaping @Sendable () -> Bool
    ) -> Bool
}

/// Bağlantının öteki ucu / The other end of the connection
public protocol AnswerReceiver: Sendable {
    /// Dilim işlenince `done` çağrılmalıdır; çağrılmayan dilimler birikince okuma bekler.
    /// `done` has to be called once the chunk has been dealt with; the reading waits when too many
    /// are outstanding.
    func receive(_ chunk: Data, done: @escaping @Sendable () -> Void)

    /// Uzun süre hiçbir dilimin karşılığı gelmedi ve tarama bıraktı. Artık bir şey gelmeyecek;
    /// uygulama beklemesin diye bağlantı kesilmelidir.
    /// No chunk was acknowledged for a long time and the scan gave up. Nothing more will come; the
    /// connection has to be ended so that the app does not wait.
    func didGiveUp()
}

/// `start` çağrısının yanıtı / The reply to `start`
public enum StartReply: UInt8, Sendable {
    /// Gerisi dilimlerle gelir / The rest arrives in chunks
    case started = 0
    /// Bir tarama sürüyor ya da iptal edilen henüz ayrılmadı
    /// A scan is running, or a cancelled one has not left yet
    case busy = 1
    case otherVersion = 2
    case malformedRequest = 3
    /// Bağlantı bitmiş sayılıyor (`HelperConnection.invalidate`)
    /// The connection counts as ended (`HelperConnection.invalidate`)
    case connectionEnded = 4
}

/// Yardımcı sürecin bütün mantığı; süreçte bir tanedir. Dışarıya açık olan yalnızca sürüm, başlat
/// ve iptaldir. Dosya içeriği okunmaz, hiçbir şey yazılmaz, silinmez ya da çalıştırılmaz.
///
/// Yetkiyle çalıştığı için isteğe güvenmez: istek denetlenir, her taramada yönetici onayı sorulur ve
/// her klasör bağ izlenmeden açılıp kimliği istektekiyle karşılaştırılır.
///
/// All the logic of the helper process, one per process. What it offers is only version, start and
/// cancel. No file contents are read; nothing is written, deleted or run.
///
/// It runs with rights, so it does not trust the request: the request is checked, every scan asks
/// for the administrator's confirmation, and every folder is opened without following links and
/// compared with the identity in the request.
public final class HelperService: Sendable {
    public static let version = AdminScanFormat.version
    static let maximumProofSize = 1_024

    private let check: any AdministratorCheck
    private let system: HelperSystem
    /// Süren tarama; süreçte tek / The running scan; one per process
    private let running = Mutex<HelperScan?>(nil)

    public convenience init(check: any AdministratorCheck) {
        self.init(check: check, system: HelperSystem())
    }

    init(check: any AdministratorCheck, system: HelperSystem) {
        self.check = check
        self.system = system
    }

    /// Süreç başlarken, hiçbir dosyaya bakmadan önce bir kez çağrılmalıdır: iCloud dosyaları
    /// indirilmez ve otomatik bağlama noktaları tetiklenmez. Kurallar geçerli değilse tarama
    /// başlamaz.
    /// To be called once as the process starts, before it looks at any file: iCloud files are not
    /// downloaded and automount points are not triggered. Without these rules no scan starts.
    @discardableResult
    public static func prepareProcess() -> Bool {
        ProcessRules.apply()
    }

    /// Her bağlantı için bir tane / One for every connection
    public func connection(to receiver: any AnswerReceiver) -> HelperConnection {
        HelperConnection(service: self, receiver: receiver)
    }

    fileprivate func start(
        _ message: Data, proof: Data, receiver: any AnswerReceiver
    ) -> (reply: StartReply, scan: HelperScan?) {
        let request: ParsedRequest
        do throws(ParsedRequest.Failure) {
            request = try ParsedRequest(message)
        } catch {
            return (error == .otherVersion ? .otherVersion : .malformedRequest, nil)
        }
        guard proof.count <= Self.maximumProofSize else {
            return (.malformedRequest, nil)
        }
        let scan = HelperScan(
            request: request, message: message, proof: proof, check: check, system: system,
            receiver: receiver)
        let isFirst = running.withLock { running in
            guard running == nil else {
                return false
            }
            running = scan
            return true
        }
        guard isFirst else {
            return (.busy, nil)
        }
        // Yönetici onayı ve dosya sistemi bekletebilir; `cancel` bu sırada da gelebilmelidir
        // The confirmation and the file system can block; `cancel` has to get through meanwhile
        let thread = Thread { [self] in
            scan.run()
            running.withLock { $0 = nil }
            scan.didLeave()
        }
        thread.name = "admin-scan"
        thread.qualityOfService = .userInitiated
        thread.start()
        return (.started, scan)
    }
}

/// Bir uygulamayla bağlantı. Bağlantı koparsa sahibi `invalidate` çağırmalıdır.
/// A connection with one app. Whoever owns it has to call `invalidate` when the connection is lost.
public final class HelperConnection: Sendable {
    private let service: HelperService
    private let receiver: any AnswerReceiver
    private let state = Mutex<(scan: HelperScan?, hasEnded: Bool)>((nil, false))

    fileprivate init(service: HelperService, receiver: any AnswerReceiver) {
        self.service = service
        self.receiver = receiver
    }

    /// Hemen döner / Returns at once
    public func start(_ request: Data, proof: Data) -> StartReply {
        state.withLock { state in
            guard !state.hasEnded else {
                return .connectionEnded
            }
            let (reply, scan) = service.start(request, proof: proof, receiver: receiver)
            if let scan {
                state.scan = scan
            }
            return reply
        }
    }

    /// Bu bağlantının taramasını durdurur ve hiçbir şeyi beklemez; ardından dilim gönderilmez.
    /// Yalnızca o sırada gönderilmekte olan bir dilim daha gelebilir.
    /// Stops the scan of this connection and waits for nothing; no chunk is sent after it, save one
    /// that is being sent at that moment.
    public func cancel() {
        state.withLock { $0.scan }?.cancel()
    }

    /// Bağlantı koptu: taraması durur ve geç gelen bir `start` artık geri çevrilir
    /// The connection is lost: its scan stops, and a `start` that comes late is refused
    public func invalidate() {
        state.withLock { $0.hasEnded = true }
        cancel()
    }

    /// Testler için / For tests
    func waitUntilIdle(seconds: Int = 30) -> Bool {
        state.withLock { $0.scan }?.waitUntilLeft(seconds: seconds) ?? true
    }
}
