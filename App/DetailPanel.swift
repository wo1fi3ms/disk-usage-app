import BrowseCore
import ScanCore
import SwiftUI

/// Seçili öğenin ayrıntıları. Grafik görünümü (sonraki adım) `chart` yerine gelir.
/// The details of the selected item. The chart view (a later step) takes the place of `chart`.
struct DetailPanel: View {
    let detail: ItemDetail
    let isMissing: Bool
    let reveal: (NodeID) -> Void
    /// Kök seçiliyken diskin rakamları / The figures of the disk while the root is selected
    var diskUse: DiskUse?
    var rescan: (() -> Void)?
    /// Birden çok satır seçiliyse / With several rows selected
    var selection: BrowserModel.SelectionSummary?
    /// Bu taramadan sonra Çöp Sepeti'ne taşınanların boyutu
    /// The size of what went to the Trash since this scan
    var moved: String?
    var trash = TrashCommand()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                chart
                if let selection {
                    several(selection)
                    Divider()
                } else {
                    summary
                    Divider()
                    if let diskUse {
                        DiskUseSection(use: diskUse, rescan: rescan, moved: moved)
                        Divider()
                    }
                    facts
                    Button {
                        reveal(detail.node)
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 4)
                    if isMissing {
                        Text("This item is no longer there. Scan again to update the list.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                trashButton
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Grafiğin yeri; henüz boş, o yüzden hiçbir şey çizilmez
    /// Where the chart goes; empty for now, so nothing is drawn
    private var chart: some View {
        EmptyView()
    }

    private var name: String {
        detail.states.contains(.otherSystemData)
            ? Texts.keyed(ItemState.otherSystemData.shortKey) : detail.name
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: name)
                .font(.headline)
                .lineLimit(3)
                .truncationMode(.middle)
                .help(name)
            Text(
                verbatim: Texts.size(
                    detail.allocated, isLowerBound: detail.isLowerBound,
                    isUnknown: detail.isSizeUnknown)
            )
            .font(.title.weight(.medium))
            .monospacedDigit()
            if let group = detail.selectedGroup {
                let size = Texts.size(
                    group.size, isLowerBound: group.isLowerBound,
                    isUnknown: group.isLowerBound && group.size == 0)
                Text("Selected: \(Texts.smallerItems(group.count)), \(size)")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func several(_ selection: BrowserModel.SelectionSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(selection.count) rows selected")
                .font(.headline)
            Text(
                verbatim: Texts.size(
                    selection.size, isLowerBound: selection.isLowerBound, isUnknown: false)
            )
            .font(.title.weight(.medium))
            .monospacedDigit()
        }
    }

    /// Üç nokta: önce onay penceresi açılır / The ellipsis: a confirmation opens first
    @ViewBuilder
    private var trashButton: some View {
        Button(action: trash.ask) {
            Label("Move to Trash…", systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .disabled(trash.refusal != nil)
        if let phrase = trash.refusal?.phrase {
            Text(verbatim: Texts.phrase(phrase))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                fact("Kind", Texts.keyed(detail.kind.labelKey))
                fact(
                    "On disk",
                    Texts.size(
                        detail.allocated, isLowerBound: detail.isLowerBound,
                        isUnknown: detail.isSizeUnknown))
                if let fileSize = detail.fileSize {
                    fact(
                        "File size",
                        Texts.size(
                            fileSize, isLowerBound: detail.isLowerBound,
                            isUnknown: detail.isSizeUnknown))
                }
                if let share = detail.share {
                    fact("Share of parent", Texts.percent(share))
                }
            }
            ForEach(detail.states, id: \.self) { state in
                Text(Texts.keyed(state.explanationKey))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = detail.lengthNote {
                Text(Texts.keyed(note.explanationKey))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Path")
                    .foregroundStyle(.secondary)
                Text(verbatim: detail.path)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
        }
    }

    private func fact(_ label: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
