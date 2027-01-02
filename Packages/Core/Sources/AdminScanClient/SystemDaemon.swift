import Foundation
import ServiceManagement

/// Gerçek kayıt. Bir launchd işini kaydedebilen tek yer burasıdır; hiçbir test kullanmaz
/// (`scripts/check_privileges.py`).
/// The real registration. This is the only place that can register a launchd job; no test uses it
/// (`scripts/check_privileges.py`).
struct SystemDaemon: DaemonRegistry {
    let propertyList: String

    private var service: SMAppService { .daemon(plistName: propertyList) }

    func status() -> DaemonStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        // Hiç kaydedilmemiş bir iş için sistem `notFound` da diyebilir
        // For a job that was never registered the system may also say `notFound`
        case .notRegistered, .notFound: .notRegistered
        @unknown default: .notRegistered
        }
    }

    func register() throws {
        try service.register()
    }

    func unregister() async throws {
        try await service.unregister()
    }

    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
