import AppKit
import BrowseCore

/// Taşıma sürerken ve belirsiz bir sonuç açıkken çıkışı reddeder
/// Refuses to quit while a move runs and while an unclear result is open
final class AppDelegate: NSObject, NSApplicationDelegate {
    var session: SessionModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard session?.trash.blocksQuit == true else {
            return .terminateNow
        }
        NSSound.beep()
        return .terminateCancel
    }
}
