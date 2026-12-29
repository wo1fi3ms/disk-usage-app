import AppKit
import BrowseCore
import SwiftUI

/// Komut yalnızca onay penceresini açar; hiçbir kısayol taşımayı başlatmaz
/// The command only opens the confirmation; no shortcut starts a move
struct TrashCommands: View {
    let session: SessionModel

    var body: some View {
        Button("Move to Trash…") {
            session.requestTrash()
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(session.trashRefusal != nil)
    }
}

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
