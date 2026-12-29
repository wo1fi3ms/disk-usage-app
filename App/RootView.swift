import AppKit
import BrowseCore
import FileAccess
import SwiftUI

/// Pencerenin içi: durumuna göre bir ekran. Klasör her ekrana bırakılabilir.
/// The content of the window: one screen for each state. A folder can be dropped on any of them.
struct RootView: View {
    let session: SessionModel
    var reveal: Reveal = .finder
    var openTrash: @MainActor () -> Void = TrashFolder.open

    @State private var isDropTargeted = false

    var body: some View {
        screen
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
                // Tarama sürerken bırakılan alınmaz / Nothing is taken while a scan runs
                guard !session.isScanning else {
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
            .sheet(isPresented: showsSheet) {
                TrashSheet(phase: session.trash.phase, actions: sheetActions)
                    .interactiveDismissDisabled(session.trash.isMoving)
            }
            // Taşıma sürerken pencere kapatılamaz; sonuç kaybolmasın
            // The window cannot be closed while a move runs, so that the result is not lost
            .windowDismissBehavior(session.trash.isMoving ? .disabled : .automatic)
            // Başka uygulamada açılan ya da silinen dosyalar rakamları değiştirir
            // Files added or removed elsewhere change the figures
            .onReceive(
                NotificationCenter.default.publisher(
                    for: NSApplication.didBecomeActiveNotification)
            ) { _ in
                if case .start = session.screen {
                    refresh()
                }
            }
    }

    private var showsSheet: Binding<Bool> {
        Binding {
            session.trash.isActive
        } set: { isShown in
            if !isShown {
                session.trash.cancel()
                session.trash.dismiss()
            }
        }
    }

    private var sheetActions: TrashSheetActions {
        TrashSheetActions(
            confirm: { session.trash.confirm() },
            cancel: { session.trash.cancel() },
            done: { session.trash.dismiss() },
            openTrash: openTrash,
            scanAgain: { session.rescanAfterTrash() },
            reviewAgain: { session.reviewTrashAgain() })
    }

    @ViewBuilder
    private var screen: some View {
        switch session.screen {
        case .start:
            StartView(
                disks: session.disks,
                scan: { disk in Task { await session.scanDisk(disk) } },
                chooseFolder: { Task { await session.chooseFolder() } }
            )
            // Başlangıca her dönüşte rakamlar yenilenir / Fresh figures on every return
            .task { await session.refreshDisks() }
        case .scanning(let status):
            ScanningView(status: status) { session.cancel() }
        case .browsing(let browser):
            BrowseView(
                browser: browser, reveal: reveal,
                backToStart: { session.backToStart() },
                rescan: session.canRescan ? { session.rescan() } : nil,
                withdrawChoice: session.isLookingAtChoice ? { session.cancel() } : nil,
                trash: TrashCommand(
                    refusal: session.trashRefusal, ask: { session.requestTrash() }),
                openTrash: openTrash
            )
            // Yeni sonuç yeni bir liste ister / A new result needs a new list
            .id(ObjectIdentifier(browser))
        case .problem(let problem):
            ProblemView(
                problem: problem,
                retry: session.canRescan ? { session.rescan() } : nil,
                backToResult: session.keptResult == nil ? nil : { session.backToResult() },
                chooseFolder: { Task { await session.chooseFolder() } },
                backToStart: { session.backToStart() })
        }
    }

    private func mounts(_ name: Notification.Name) -> NotificationCenter.Publisher {
        NSWorkspace.shared.notificationCenter.publisher(for: name)
    }

    private func refresh() {
        Task { await session.refreshDisks() }
    }
}
