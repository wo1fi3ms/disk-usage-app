import AppKit
import BrowseCore
import FileAccess
import SwiftUI

#if UPDATE_CHECK
    import UpdateCheck
#endif

/// Pencerenin içi: durumuna göre bir ekran. Klasör her ekrana bırakılabilir.
/// The content of the window: one screen for each state. A folder can be dropped on any of them.
struct RootView: View {
    let session: SessionModel
    var reveal: Reveal = .finder
    var openTrash: @MainActor () -> Void = TrashFolder.open
    var opener: SettingsOpener = .system
    var guide = PermissionGuide.current
    #if UPDATE_CHECK
        var updates: UpdateModel?
        var updateActions = UpdateActions.system
    #endif

    @State private var isDropTargeted = false

    var body: some View {
        screen
            .sheet(
                isPresented: Binding(
                    get: { session.isGuideShown }, set: { session.isGuideShown = $0 })
            ) {
                PermissionGuideSheet(
                    guide: guide, opener: opener,
                    didOpen: { session.markGuideSettingsOpened() },
                    rescan: session.canRescan
                        ? {
                            session.isGuideShown = false
                            session.rescan()
                        } : nil,
                    close: { session.isGuideShown = false })
            }
            .frame(minWidth: 900, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
            .background(Palette.background.color)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Palette.largest.color, lineWidth: 3)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                // Tarama ya da taşıma sürerken bırakılan alınmaz
                // Nothing is taken while a scan or a move is on
                guard session.canChooseLocation else {
                    return false
                }
                // Okuma bırakma sürerken başlar / Loading starts while the drop is still there
                let access = DroppedLocationAccess(providers: providers)
                Task { await session.drop(access) }
                return true
            }
            .onReceive(mounts(NSWorkspace.didUnmountNotification)) { notification in
                if let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                    session.volumeDidUnmount(url.path(percentEncoded: false))
                }
                refresh()
            }
            .onReceive(mounts(NSWorkspace.didMountNotification)) { _ in refresh() }
            .onReceive(mounts(NSWorkspace.didRenameVolumeNotification)) { notification in
                let info = notification.userInfo
                let old = info?[NSWorkspace.oldVolumeURLUserInfoKey] as? URL
                if let old, old != info?[NSWorkspace.volumeURLUserInfoKey] as? URL {
                    session.volumeDidRename(from: old.path(percentEncoded: false))
                }
                refresh()
            }
            .modifier(TrashSheetPresentation(session: session, openTrash: openTrash))
            // Taramanın bitişi ekran değişiminden söylenir / The end of a scan is told from the
            // change of screen
            .onChange(of: session.isScanning) { _, isScanning in
                if !isScanning {
                    announceEndOfScan()
                }
            }
            // Başka uygulamada açılan ya da silinen dosyalar rakamları değiştirir
            // Files added or removed elsewhere change the figures
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSApplication.didBecomeActiveNotification)
            ) { _ in
                if case .start = session.screen {
                    refresh()
                }
                checkForUpdates()
            }
            // Kullanıcı izin vermediyse hiçbir şey yapmaz / Does nothing unless the user agreed
            .task { checkForUpdates() }
    }

    private func checkForUpdates() {
        #if UPDATE_CHECK
            Task { await updates?.checkIfDue() }
        #endif
    }

    @ViewBuilder
    private var screen: some View {
        switch session.screen {
        case .start:
            VStack(spacing: 0) {
                #if UPDATE_CHECK
                    if let updates {
                        UpdateStrips(model: updates, actions: updateActions)
                    }
                #endif
                StartView(
                    disks: session.disks,
                    scan: { disk in Task { await session.scanDisk(disk) } },
                    chooseFolder: { Task { await session.chooseFolder() } },
                    showsGuideLink: !session.isStartupAccessExplained,
                    showGuide: { session.isGuideShown = true },
                    keptResult: session.keptResult,
                    backToResult: { session.backToResult() }
                )
            }
            // Başlangıca her dönüşte rakamlar yenilenir / Fresh figures on every return
            .task { await session.refreshDisks() }
        case .explainingAccess:
            PermissionIntroView(
                guide: guide, opener: opener,
                didOpen: { session.markAccessExplained() },
                scan: { session.scanAfterExplanation() },
                back: { session.backToStart() },
                backToResult: session.keptResult == nil ? nil : { session.backToResult() })
        case .scanning(let status):
            ScanningView(status: status) { session.cancel() }
        case .browsing(let browser):
            BrowseView(
                browser: browser, reveal: reveal,
                backToStart: { session.backToStart() },
                rescan: session.canRescan ? { session.rescan() } : nil,
                withdrawChoice: session.isLookingAtChoice ? { session.cancel() } : nil,
                trash: TrashCommand(
                    refusal: { session.selectionTrashRefusal },
                    ask: { session.requestSelectionTrash() },
                    targetRefusal: { session.trashRefusal(for: $0) },
                    askFor: { session.requestTrash($0) }),
                openTrash: openTrash,
                showGuide: { session.isGuideShown = true }
            )
            // Yeni sonuç yeni bir liste ister / A new result needs a new list
            .id(ObjectIdentifier(browser))
        case .problem(let problem):
            ProblemView(
                problem: problem,
                retry: session.canRescan ? { session.rescan() } : nil,
                backToResult: session.keptResult == nil ? nil : { session.backToResult() },
                chooseFolder: { Task { await session.chooseFolder() } },
                backToStart: { session.backToStart() },
                showGuide: { session.isGuideShown = true })
        }
    }

    private func announceEndOfScan() {
        switch session.screen {
        case .browsing(let browser):
            let root = browser.row(.item(browser.tree.root))
            let size = Texts.size(
                root.size, isLowerBound: root.isLowerBound, isUnknown: root.isSizeUnknown)
            Announcer.say(
                String(localized: "Scan finished. \(displayName(browser.rootName)), \(size)"))
        case .problem(let problem):
            Announcer.say(Texts.keyed(problem.titleKey))
        case .start:
            Announcer.say(String(localized: "Scan cancelled"))
        case .explainingAccess, .scanning:
            break
        }
    }

    private func mounts(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NSWorkspace.shared.notificationCenter.publisher(for: name)
    }

    private func refresh() {
        Task { await session.refreshDisks() }
    }
}
