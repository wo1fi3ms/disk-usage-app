import BrowseCore
import ScanCore
import SwiftUI

/// Sonuç: solda liste, sağda ayrıntı paneli, altta okunamayanların sayısı
/// The result: the list on the left, the detail panel on the right, unread folders below
struct BrowseView: View {
    let browser: BrowserModel
    let reveal: Reveal
    let backToStart: () -> Void
    /// Şu an yeniden taranamıyorsa `nil` / `nil` while it cannot be rescanned
    let rescan: (() -> Void)?
    /// Yeni bir seçime bakılırken onu geri alır / Takes a new choice back while it is looked at
    var withdrawChoice: (() -> Void)?
    var trash = TrashCommand()
    var openTrash: () -> Void = {}
    var showGuide: () -> Void = {}

    /// Finder'da gösterilemeyen, artık yerinde olmayan öğe
    /// The item that could not be shown in Finder because it is gone
    @State private var missing: NodeID?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ChartSplit(browser: browser, reveal: show) {
                OutlineList(browser: browser, reveal: show, trash: trash)
            } panel: {
                Group {
                    if browser.isUnreadListShown {
                        UnreadListView(
                            browser: browser, reveal: show, showGuide: showGuide,
                            close: { browser.isUnreadListShown = false },
                            usesEscape: withdrawChoice == nil, missing: missing)
                    } else {
                        DetailPanel(
                            detail: browser.detail, isMissing: missing == browser.detail.node,
                            reveal: show,
                            diskUse: browser.selection == .item(browser.tree.root)
                                ? browser.diskUse : nil,
                            rescan: rescan,
                            selection: browser.multipleSelection,
                            moved: TrashStrip.size(of: browser),
                            trash: trash,
                            missingName: missing.map { browser.name(of: $0) }
                        )
                    }
                }
                .environment(
                    \.unreadContext,
                    UnreadContext(
                        unread: browser.unread, scanned: browser.scannedUnread,
                        showList: { browser.isUnreadListShown = true }, showGuide: showGuide))
            }
            if let moved = TrashStrip.size(of: browser) {
                Divider()
                TrashStrip(moved: moved, openTrash: openTrash)
            }
            if browser.unreadableFolderCount + browser.unread.otherCount > 0 {
                Divider()
                footer
            }
        }
        .onChange(of: browser.finderRequest) { _, request in
            if let request {
                show(request.node)
            }
        }
        // Kapanan listenin odağı ana listeye döner / The focus of a closed list goes back to the
        // main one
        .onChange(of: browser.isUnreadListShown) { _, isShown in
            if !isShown {
                browser.focusList()
            }
        }
        // Başka bir seçim ya da ağaç eski uyarıyı bırakır
        // Another selection or tree drops the old note
        .onChange(of: browser.selection) { missing = nil }
        .onChange(of: browser.treeRevision) { missing = nil }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: backToStart) {
                Label("Back to Start", systemImage: "chevron.backward")
            }
            Text(displayName(browser.rootName))
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.middle)
            if let use = browser.diskUse {
                figures(use)
            }
            Spacer()
            if let withdrawChoice {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text("Checking the new location…")
                    .foregroundStyle(.secondary)
                Button("Cancel", action: withdrawChoice)
                    .keyboardShortcut(.cancelAction)
            }
            Button {
                rescan?()
            } label: {
                Label("Scan Again", systemImage: "arrow.clockwise")
            }
            .disabled(rescan == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Sığan en uzun biçim; hiçbiri kesilmez
    /// The longest form that fits; none is cut
    private func figures(_ use: DiskUse) -> some View {
        ViewThatFits(in: .horizontal) {
            if let capacity = use.capacity, let percent = use.usedPercent {
                let used = Texts.size(use.used)
                let total = Texts.size(capacity.total)
                let share = Texts.wholePercent(percent)
                Text("\(used) of \(total) used (\(share)) · \(Texts.size(capacity.free)) free")
                    .fixedSize()
                Text("\(used) of \(total) used (\(share))")
                    .fixedSize()
                Text("\(share) used")
                    .fixedSize()
            } else {
                Text("\(Texts.size(use.used)) used")
                    .fixedSize()
            }
        }
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock")
                .accessibilityHidden(true)
            if browser.unreadableFolderCount > 0 {
                Text(
                    "\(browser.unreadableFolderCount) folders could not be read; sizes are minimums"
                )
            } else {
                Text(
                    "Files and other items that could not be read: \(browser.unread.otherCount); sizes are minimums"
                )
            }
            Spacer()
            // Yalnızca dosyalar okunamadıysa liste boş olurdu
            // With unread files alone the list would be empty
            if browser.unreadableFolderCount > 0 {
                Button("Show Unread Folders") { browser.isUnreadListShown = true }
                    .disabled(browser.isUnreadListShown)
            }
            if browser.unread.has(.privacy) {
                Button("How to Allow Access…", action: showGuide)
            }
        }
        .controlSize(.small)
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func show(_ node: NodeID) {
        let path = browser.tree.path(of: node)
        let name = browser.name(of: node)
        Task {
            if await reveal.show(path) {
                missing = nil
            } else {
                missing = node
                Announcer.say(
                    String(
                        localized:
                            "“\(name)” is no longer there. Scan again to update the list."))
            }
        }
    }
}
