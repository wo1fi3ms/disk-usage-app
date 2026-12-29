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

    /// Finder'da gösterilemeyen, artık yerinde olmayan öğe
    /// The item that could not be shown in Finder because it is gone
    @State private var missing: NodeID?

    static let panelWidth: CGFloat = 372

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                OutlineList(browser: browser, reveal: show, trash: trash)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                DetailPanel(
                    detail: browser.detail, isMissing: missing == browser.detail.node,
                    reveal: show,
                    diskUse: browser.selection == .item(browser.tree.root) ? browser.diskUse : nil,
                    rescan: rescan,
                    selection: browser.multipleSelection,
                    moved: browser.movedCount > 0 ? movedSize : nil,
                    trash: trash
                )
                .frame(width: Self.panelWidth)
            }
            if browser.movedCount > 0 {
                Divider()
                trashed
            }
            if browser.unreadableFolderCount > 0 {
                Divider()
                footer
            }
        }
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

    private var movedSize: String {
        Texts.size(
            browser.movedSize, isLowerBound: browser.movedSizeIsLowerBound, isUnknown: false)
    }

    /// Taşınanlar boşaltılana dek burada durur / What was moved stays here until emptied
    private var trashed: some View {
        HStack(spacing: 6) {
            Image(systemName: "trash")
                .accessibilityHidden(true)
            Text("\(movedSize) moved to the Trash, not emptied yet: no space has been freed")
            Spacer()
            Button("Open Trash", action: openTrash)
                .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock")
                .accessibilityHidden(true)
            Text("\(browser.unreadableFolderCount) folders could not be read; sizes are minimums")
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func show(_ node: NodeID) {
        let path = browser.tree.path(of: node)
        Task {
            missing = await reveal.show(path) ? nil : node
        }
    }
}
