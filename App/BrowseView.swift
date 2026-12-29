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

    /// Finder'da gösterilemeyen, artık yerinde olmayan öğe
    /// The item that could not be shown in Finder because it is gone
    @State private var missing: NodeID?

    static let panelWidth: CGFloat = 372

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                OutlineList(browser: browser, reveal: show)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                DetailPanel(
                    detail: browser.detail, isMissing: missing == browser.detail.node,
                    reveal: show
                )
                .frame(width: Self.panelWidth)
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
