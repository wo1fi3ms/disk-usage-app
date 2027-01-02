import AdminScanLink
import CryptoKit
import Foundation

public enum HelperState: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// Developer ID imzası yok / No Developer ID signature
        case unsigned
        /// Yardımcı bu derlemede yok / The helper is not part of this build
        case missing
        /// Uygulama Uygulamalar klasöründe değil. `SMAppService.h` orayı önerir; macOS'in geçici bir
        /// yoldan açtığı kopya da böyle elenir.
        /// The app is not in the Applications folder. `SMAppService.h` recommends it; a copy that
        /// macOS opens from a temporary path is ruled out this way, too.
        case notInApplications
    }

    /// Bu kopyada yok; kayıt da sunulmaz / Not available in this copy; registering is not offered
    case unavailable(Reason)
    case notRegistered
    /// Sistem Ayarları'nda bir yöneticinin iznini bekliyor
    /// Waits for an administrator's approval in System Settings
    case waitingForApproval
    /// Kayıt, yardımcının başka bir sürümüyle yapılmış: uygulama güncellenmiş. Yeniden kaydedilmeden
    /// başlamayabilir.
    /// The registration was made with another version of the helper: the app was updated. Without
    /// registering again it may not start.
    case otherVersion
    case ready
}

public struct HelperRegistrationError: Error, Equatable, Sendable {
    public let domain: String
    public let code: Int
}

/// Sistemdeki kayıt; testler yerine kendilerininkini koyar. Gerçeği `SystemDaemon`.
/// The registration in the system; tests put their own in place. The real one is `SystemDaemon`.
protocol DaemonRegistry: Sendable {
    func status() -> DaemonStatus
    func register() throws
    /// Süreç de bittikten sonra döner / Returns once the process has ended, too
    func unregister() async throws
    func openSettings()
}

enum DaemonStatus: Sendable {
    case notRegistered
    case requiresApproval
    case enabled
}

/// Yardımcının kaydı. Kendiliğinden hiçbir şey kaydetmez; `register` yalnızca kullanıcının isteğiyle
/// çağrılır.
/// The registration of the helper. Registers nothing by itself; `register` is called only when the
/// user asks for it.
public actor HelperRegistration {
    static let recordKey = "adminHelperRegistered"

    private let bundle: URL
    private let names: HelperNames?
    private let registry: (any DaemonRegistry)?
    private let defaults: UserDefaults
    /// Testler kendi klasörlerini koyar / Tests put a folder of their own
    private let applications: String

    public init() {
        let names = SignedIdentity(of: RunningCode()).map { HelperNames(app: $0.identifier) }
        self.init(
            bundle: Bundle.main.bundleURL, names: names,
            registry: names.map { SystemDaemon(propertyList: $0.propertyList) },
            defaults: .standard)
    }

    init(
        bundle: URL, names: HelperNames?, registry: (any DaemonRegistry)?,
        defaults: sending UserDefaults, applications: String = "/Applications/"
    ) {
        self.bundle = bundle
        self.names = names
        self.registry = registry
        self.defaults = defaults
        self.applications = applications
    }

    public func state() -> HelperState {
        switch surroundings() {
        case .failure(let reason): .unavailable(reason.reason)
        case .success(let (registry, fingerprint)):
            switch registry.status() {
            case .notRegistered: .notRegistered
            case .requiresApproval: .waitingForApproval
            case .enabled:
                defaults.string(forKey: Self.recordKey) == fingerprint ? .ready : .otherVersion
            }
        }
    }

    /// Kaydeder; zaten kayıtlıysa önce kaldırır, çünkü güncellenen bir yardımcı için önerilen budur
    /// (`SMAppService.h`). Ardından bir yöneticinin Sistem Ayarları'nda izin vermesi gerekebilir.
    /// Registers; if there is a registration it is removed first, as recommended for a helper that was
    /// updated (`SMAppService.h`). An administrator may have to approve it in System Settings then.
    @discardableResult
    public func register() async throws(HelperRegistrationError) -> HelperState {
        guard case .success(let (registry, fingerprint)) = surroundings() else {
            return state()
        }
        if registry.status() != .notRegistered {
            try await unregister()
        }
        do {
            try registry.register()
        } catch {
            // İzin bekleyen kayıt da hata döndürür. Hatadan sonra `enabled` görünen ise eski kayıt
            // olabilir; hazır sayılmaz.
            // A registration that waits for approval fails, too. One that shows as `enabled` after an
            // error may be the old one; it does not count as ready.
            guard registry.status() == .requiresApproval else {
                throw Self.failure(error)
            }
        }
        defaults.set(fingerprint, forKey: Self.recordKey)
        return state()
    }

    /// Kaldırır; çalışan yardımcı da biter / Removes it; a helper that is running ends, too
    public func unregister() async throws(HelperRegistrationError) {
        guard let registry else {
            return
        }
        do {
            try await registry.unregister()
        } catch {
            guard registry.status() == .notRegistered else {
                throw Self.failure(error)
            }
        }
        defaults.removeObject(forKey: Self.recordKey)
    }

    /// İznin verildiği sayfa / The page where the approval is given
    public func openSystemSettings() {
        registry?.openSettings()
    }

    private struct Missing: Error {
        let reason: HelperState.Reason
    }

    private func surroundings() -> Result<(any DaemonRegistry, fingerprint: String), Missing> {
        guard let names, let registry else {
            return .failure(Missing(reason: .unsigned))
        }
        guard let fingerprint = Self.fingerprint(in: bundle, names: names) else {
            return .failure(Missing(reason: .missing))
        }
        let path = bundle.resolvingSymlinksInPath().path(percentEncoded: false)
        guard path.hasPrefix(applications) else {
            return .failure(Missing(reason: .notInApplications))
        }
        return .success((registry, fingerprint))
    }

    /// Kaydın yapıldığı yardımcıyı ve ayarlarını tanır. Bir güvenlik denetimi değildir. Uygulamanın
    /// bağlandığı yardımcının imzasını bağlantı denetler; sistemin her başlatmada denetleyip
    /// denetlemediği belgeli değildir (`docs/architecture.md`).
    /// Recognises the helper and the settings that were registered. Not a security check. The
    /// connection checks the signature of the helper that the app talks to; whether the system checks
    /// it at every start is not documented (`docs/architecture.md`).
    static func fingerprint(in bundle: URL, names: HelperNames) -> String? {
        let list = bundle.appending(path: "Contents/Library/LaunchDaemons/\(names.propertyList)")
        guard let settings = try? Data(contentsOf: list),
            let values = try? PropertyListSerialization.propertyList(from: settings, format: nil),
            let program = (values as? [String: Any])?["BundleProgram"] as? String,
            let helper = try? Data(contentsOf: bundle.appending(path: program))
        else {
            return nil
        }
        var hash = SHA256()
        hash.update(data: Data(SHA256.hash(data: settings)))
        hash.update(data: helper)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func failure(_ error: any Error) -> HelperRegistrationError {
        let error = error as NSError
        return HelperRegistrationError(domain: error.domain, code: error.code)
    }
}
