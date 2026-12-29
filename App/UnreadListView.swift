import BrowseCore
import ScanCore
import SwiftUI

/// Sonuç görünümünün alt parçalarına verilenler / What the parts of the result view are given
struct UnreadContext {
    var unread = UnreadFolders()
    var showList: () -> Void = {}
    var showGuide: () -> Void = {}
}

extension EnvironmentValues {
    @Entry var unreadContext = UnreadContext()
}

/// Ayrıntı panelinin yerinde: okunamayan klasörler, nedene göre. Seçilen, ana listede gösterilir.
/// In place of the detail panel: the unread folders by reason. The selected one is shown in the
/// main list.
struct UnreadListView: View {
    let browser: BrowserModel
    let reveal: (NodeID) -> Void
    let showGuide: () -> Void
    let close: () -> Void
    /// Finder'da gösterilemeyen öğe / The item that could not be shown in Finder
    var missing: NodeID?

    /// Listeden seçilen ve ana listede açtığı satır
    /// The one chosen here and the row it opened in the main list
    @State private var chosen: (node: NodeID, row: RowID)?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Unread folders")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done", action: close)
                        .keyboardShortcut(.cancelAction)
                }
                Text("Their sizes are not known.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            Divider()
            list
            if let node = chosenNode {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        reveal(node)
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    if missing == node {
                        Text("This item is no longer there. Scan again to update the list.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }
        }
        .onAppear { isFocused = true }
    }

    private var chosenNode: NodeID? {
        guard let chosen, chosen.row == browser.selection else {
            return nil
        }
        return chosen.node
    }

    private var selection: Binding<NodeID?> {
        Binding(
            get: { chosenNode },
            set: { node in
                guard let node else {
                    return
                }
                browser.reveal(node)
                chosen = (node, browser.selection)
            })
    }

    private var list: some View {
        List(selection: selection) {
            ForEach(browser.unread.reasons, id: \.self) { reason in
                Section {
                    explanation(reason)
                        .selectionDisabled()
                    ForEach(browser.unread.entries(of: reason)) { entry in
                        row(entry)
                    }
                    let more = browser.unread.unlisted(of: reason)
                    if more > 0 {
                        Text("\(more) more are not listed here")
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                } header: {
                    Text(
                        "\(Texts.keyed(reason.titleKey)) (\(browser.unread.count(of: reason)))")
                }
            }
        }
        .focused($isFocused)
        .accessibilityLabel(Text("Unread folders"))
    }

    private func explanation(_ reason: UnreadReason) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Texts.keyed(reason.explanationKey))
            Text(Texts.keyed(reason.helpKey))
                .foregroundStyle(.secondary)
            if reason == .privacy {
                Button("How to Allow Access…", action: showGuide)
                    .controlSize(.small)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    private func row(_ entry: UnreadFolders.Entry) -> some View {
        let path = displayName(entry.path)
        let url = URL(filePath: path)
        return VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: url.deletingLastPathComponent().path(percentEncoded: false))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: path))
        .tag(entry.id)
    }
}
