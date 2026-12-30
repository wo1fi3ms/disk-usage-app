import AppKit

/// Uygulamayı yeniden açar. Yalnızca çıkış kesinleşince çağrılır: böylece reddedilen bir çıkışta
/// iki kopya kalmaz. Açma işini macOS yapar; uygulama bir alt program başlatmaz.
///
/// Opens the app again. Called only once quitting is certain, so that a refused quit does not leave
/// two copies. macOS does the opening; the app starts no child process.
enum Relaunch {
    static func openNewInstance() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let asked = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL, configuration: configuration
        ) { _, _ in
            asked.signal()
        }
        // Süreç, istek iletilmeden sonlanmasın / The process is not to end before the request is in
        _ = asked.wait(timeout: .now() + 10)
    }
}
