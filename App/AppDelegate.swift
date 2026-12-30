import AppKit
import BrowseCore

/// Taşıma sürerken ve belirsiz bir sonuç açıkken çıkışı reddeder. Yeniden başlatma da bir çıkıştır
/// ve aynı kurala uyar.
///
/// Refuses to quit while a move runs and while an unclear result is open. A restart is a quit too
/// and obeys the same rule.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var session: SessionModel?
    /// Testler yerine kendi işlerini koyar / Tests put stand-ins in their place
    var terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
    var openAgain: @MainActor () -> Void = Relaunch.openNewInstance
    private var isRestarting = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard session?.trash.blocksQuit == true else {
            return .terminateNow
        }
        NSSound.beep()
        return .terminateCancel
    }

    /// Çıkar ve yeniden açar. Geri dönerse çıkış reddedilmiştir ve hiçbir şey yapılmamıştır.
    /// Quits and opens again. If it returns, quitting was refused and nothing was done.
    func restart() {
        isRestarting = true
        terminate()
        isRestarting = false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if isRestarting {
            openAgain()
        }
    }
}
