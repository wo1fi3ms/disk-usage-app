import BrowseCore
import SwiftUI

/// Menü çubuğu: fareyle yapılan her iş buradan da yapılır. Resim aracı da aynısını kurup tuşlarla
/// sınar.
///
/// The menu bar: everything done with the mouse is in it too. The render tool builds the same one
/// and tries it with keys.
struct AppCommands: Commands {
    let session: SessionModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            SessionCommands(session: session)
            Divider()
            ItemCommands(session: session)
        }
        CommandGroup(after: .toolbar) {
            ViewCommands(session: session)
            Divider()
        }
        CommandGroup(after: .help) {
            Button("How to Allow Access…") {
                session.isGuideShown = true
            }
            .disabled(session.trash.isActive)
        }
    }
}

/// Dosya menüsü: konum / The File menu: the location
private struct SessionCommands: View {
    let session: SessionModel

    var body: some View {
        Button("Choose Folder…") {
            Task { await session.chooseFolder() }
        }
        .keyboardShortcut("o")
        .disabled(!session.canChooseLocation)
        Menu("Scan Disk") {
            ForEach(session.disks) { disk in
                Button {
                    Task { await session.scanDisk(disk) }
                } label: {
                    Text(verbatim: displayName(disk.name))
                }
            }
        }
        .disabled(!session.canChooseLocation || session.disks.isEmpty)
        Button("Scan Again") {
            session.rescan()
        }
        .keyboardShortcut("r")
        .disabled(!session.canRescan)
        Button("Back to Start") {
            session.backToStart()
        }
        .keyboardShortcut("[")
        .disabled(isAtStart || session.trash.isActive)
    }

    private var isAtStart: Bool {
        if case .start = session.screen {
            return true
        }
        return false
    }
}

/// Dosya menüsü: grafikte işaretli olan ya da seçili öğe
/// The File menu: the item marked in a chart, or selected
private struct ItemCommands: View {
    let session: SessionModel

    var body: some View {
        Button("Show in Finder") {
            session.commandBrowser?.showInFinder()
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        // Okunamayanlar listesinin kendi düğmesi ve seçimi vardır; menü başka öğeyi göstermesin
        // The unread list has its own button and selection; the menu is not to show another item
        .disabled(session.commandBrowser?.isUnreadListShown != false)
        // Komut yalnızca onay penceresini açar; hiçbir kısayol taşımayı başlatmaz
        // The command only opens the confirmation; no shortcut starts a move
        Button {
            session.requestTrash()
        } label: {
            Text("Move to Trash…")
            if let phrase = session.trashRefusal?.phrase {
                Text(verbatim: Texts.phrase(phrase))
            }
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(session.trashRefusal != nil)
    }
}

/// Görünüm menüsü: grafik, panel genişliği ve okunamayanlar
/// The View menu: the chart, the width of the panel and the unread folders
private struct ViewCommands: View {
    let session: SessionModel
    @AppStorage(ChartKind.storageKey) private var stored: String?

    var body: some View {
        let browser = session.commandBrowser
        let kind = ChartKind(stored: stored)
        ForEach(ChartKind.allCases, id: \.self) { each in
            Toggle(
                each == .nodes ? "Nodes" : "Ring",
                isOn: Binding(get: { kind == each }, set: { _ in stored = each.rawValue })
            )
            .keyboardShortcut(each == .nodes ? "1" : "2")
            .disabled(browser == nil)
        }
        Divider()
        Button("Wider Detail Panel") {
            browser?.changePanel(.wider)
        }
        .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
        .disabled(browser == nil)
        Button("Narrower Detail Panel") {
            browser?.changePanel(.narrower)
        }
        .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
        .disabled(browser == nil)
        Button("Automatic Panel Width") {
            browser?.changePanel(.automatic)
        }
        .keyboardShortcut("0", modifiers: [.command, .option])
        .disabled(browser == nil)
        Divider()
        Button("Show Unread Folders") {
            browser?.isUnreadListShown = true
        }
        .keyboardShortcut("u", modifiers: [.command, .shift])
        .disabled(browser.map { $0.unreadableFolderCount == 0 || $0.isUnreadListShown } ?? true)
    }
}
