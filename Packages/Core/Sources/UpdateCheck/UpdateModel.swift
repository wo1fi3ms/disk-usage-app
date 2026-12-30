import Foundation
import Observation

/// Güncelleme denetiminin durumu ve kuralları. Kullanıcı "evet" demeden ya da düğmeye basmadan
/// hiçbir bağlantı kurulmaz; kendiliğinden denetim günde en çok birdir. Hiçbir şey indirilmez,
/// kurulmaz ve çalıştırılmaz.
///
/// The state and the rules of the update check. No connection is made before the user has said
/// yes or pressed the button; the automatic check runs at most once a day. Nothing is downloaded,
/// installed or run.
@MainActor
@Observable
public final class UpdateModel {
    /// Kendiliğinden denetim sorusunun yanıtı / The answer about checking automatically
    public enum Consent: String, Sendable {
        case unasked
        case allowed
        case declined
    }

    enum Keys {
        static let consent = "updateCheckConsent"
        /// Günlük sınır için: her istek / For the daily limit: every request
        static let attempt = "updateLastAttempt"
        /// Ekranda gösterilen: yanıt alınan denetim / Shown to the user: a check that was answered
        static let check = "updateLastCheck"
        static let found = "updateFoundVersion"
        static let dismissed = "updateDismissedVersion"
    }

    public static let interval: TimeInterval = 24 * 60 * 60

    public let repository: Repository
    /// Çalışan uygulamanın sürümü / The version of the running app
    public let current: AppVersion
    public private(set) var consent: Consent
    public private(set) var lastCheck: Date?
    /// Elle istenen bir denetim sürüyor / A check asked for by hand is under way
    public private(set) var isCheckingByHand = false
    /// Uygulama cask ile kurulmuş görünüyor / The app looks installed as a cask
    public private(set) var isCaskInstalled = false

    private var found: AppVersion?
    private var dismissed: AppVersion?
    private var resultByHand: UpdateResult?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transport: any ReleaseTransport
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let isFolder: (String) -> Bool
    @ObservationIgnored private var running: Task<UpdateResult, Never>?

    public init(
        repository: Repository, current: AppVersion, defaults: UserDefaults,
        transport: any ReleaseTransport = SessionTransport(),
        now: @escaping () -> Date = Date.init,
        isFolder: @escaping (String) -> Bool = UpdateModel.isFolderOnDisk
    ) {
        self.repository = repository
        self.current = current
        self.defaults = defaults
        self.transport = transport
        self.now = now
        self.isFolder = isFolder
        consent = defaults.string(forKey: Keys.consent).flatMap(Consent.init) ?? .unasked
        lastCheck = defaults.object(forKey: Keys.check) as? Date
        found = defaults.string(forKey: Keys.found).flatMap { AppVersion($0) }
        dismissed = defaults.string(forKey: Keys.dismissed).flatMap { AppVersion($0) }
        lookForCask()
    }

    public nonisolated static func isFolderOnDisk(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: Ekranların okuduğu / What the screens read

    /// Çalışandan yeni bir sürüm biliniyor / A version newer than the running one is known
    public var availableVersion: AppVersion? {
        found.flatMap { $0 > current ? $0 : nil }
    }

    /// Başlangıç ekranındaki şeridin sürümü; o sürüm kapatıldıysa yoktur
    /// The version of the strip on the start screen; none once it was dismissed for that version
    public var noticeVersion: AppVersion? {
        availableVersion.flatMap { $0 == dismissed ? nil : $0 }
    }

    /// Ayarlar'ın gösterdiği sonuç: elle yapılan son denetimin ya da bilinen yeni sürümün
    /// What Settings shows: the outcome of the last check by hand, or the newer version known
    public var shownResult: UpdateResult? {
        resultByHand ?? availableVersion.map(UpdateResult.newer)
    }

    // MARK: Kullanıcının yaptıkları / What the user does

    /// Soruya verilen yanıt ya da Ayarlar'daki anahtar; bağlantı kurmaz
    /// The answer to the question, or the switch in Settings; makes no connection
    public func setAutomatic(_ isOn: Bool) {
        consent = isOn ? .allowed : .declined
        defaults.set(consent.rawValue, forKey: Keys.consent)
    }

    public func dismissNotice() {
        dismissed = availableVersion
        defaults.set(dismissed?.description, forKey: Keys.dismissed)
    }

    // MARK: Denetim / Checking

    /// Kendiliğinden denetim: izin varsa ve son istekten bir gün geçtiyse. Hata söylemez.
    /// The automatic check: with consent, and a day after the last request. Says no error.
    public func checkIfDue() async {
        guard consent == .allowed, isDue else {
            return
        }
        _ = await check()
    }

    /// Düğmeyle denetim; sonucu her zaman söylenir / The check by button; it always tells
    @discardableResult
    public func checkNow() async -> UpdateResult {
        isCheckingByHand = true
        resultByHand = nil
        let result = await check()
        resultByHand = result
        isCheckingByHand = false
        return result
    }

    /// Saat geri alınmışsa da günde birden sık olmaz, ama ileri bir tarihte takılıp kalmaz
    /// With a clock set back it is still not more than daily, and never stuck on a future date
    private var isDue: Bool {
        guard let last = defaults.object(forKey: Keys.attempt) as? Date else {
            return true
        }
        return abs(now().timeIntervalSince(last)) >= Self.interval
    }

    /// Süren denetim varsa ona katılır: her denetim tam bir istektir
    /// Joins the check under way, if any: each check is exactly one request
    private func check() async -> UpdateResult {
        if let running {
            return await running.value
        }
        defaults.set(now(), forKey: Keys.attempt)
        let request = ReleaseRequest.latest(of: repository)
        let transport = transport
        let current = current
        let task = Task {
            let result: UpdateResult
            do throws(TransportFailure) {
                let response = try await transport.send(request, limit: ReleaseRequest.sizeLimit)
                result = .reading(status: response.status, body: response.body, current: current)
            } catch {
                result = error == .tooLarge ? .unexpected : .offline
            }
            apply(result)
            running = nil
            return result
        }
        running = task
        return await task.value
    }

    private func apply(_ result: UpdateResult) {
        guard result.isAnswer else {
            return
        }
        // Yanıt geldiyse elle alınmış eski sonuç geçersiz. Denetimi bekleyenlerden önce silinir:
        // düğmeyle bekleyen kendi sonucunu sonra yazar
        // With an answer an older outcome by hand no longer holds. Cleared before any waiter
        // resumes, so that one who waits by button writes its own outcome afterwards
        resultByHand = nil
        lastCheck = now()
        defaults.set(lastCheck, forKey: Keys.check)
        if case .newer(let version) = result {
            found = version
        } else {
            found = nil
        }
        defaults.set(found?.description, forKey: Keys.found)
        lookForCask()
    }

    private func lookForCask() {
        isCaskInstalled = ["/opt/homebrew", "/usr/local"].contains {
            isFolder("\($0)/Caskroom/\(repository.name)")
        }
    }
}
