import BrowseCore
import ScanCore
import SwiftUI

/// Seçili öğenin ayrıntıları; en üstte gösterilen klasörün grafiği
/// The details of the selected item, with the chart of the shown folder on top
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
    /// Grafikten ya da menüden istenip bulunamayan öğenin adı; seçili olmayabilir
    /// The name of an item asked for from a chart or menu and not found; it may not be selected
    var missingName: String?

    @Environment(\.chartPlace) private var place

    /// Bundan alçak panelde ad, boyut ve eylemler altta sabit durur
    /// In a panel lower than this the name, size and actions stay pinned at the bottom
    static let pinnedBelow = 780.0
    /// Grafikten düşülen çubuk boyu: bu genişlikte görülen en uzunu. Seçim değiştikçe grafik
    /// boy değiştirmesin diye küçülmez.
    ///
    /// The height of the bar taken off the chart: the tallest seen at this width. It does not
    /// shrink, so the chart does not change size as the selection changes.
    @State private var barSize = CGSize(width: 0, height: 64)

    private var isPinned: Bool { place.size.height < Self.pinnedBelow }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    chart
                    if let missingName, !isMissing || selection != nil {
                        note(
                            "“\(missingName)” is no longer there. Scan again to update the list."
                        )
                    }
                    if let selection {
                        if !isPinned {
                            TrashSelectionSummary(selection: selection)
                            Divider()
                        }
                    } else {
                        if !isPinned {
                            summary
                            Divider()
                        }
                        if let diskUse {
                            DiskUseSection(use: diskUse, rescan: rescan, moved: moved)
                            Divider()
                        }
                        facts
                    }
                    if !isPinned {
                        if selection == nil {
                            finderButton
                                .padding(.top, 4)
                            if isMissing {
                                missingNote
                            }
                        }
                        TrashButton(trash: trash)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if isPinned {
                VStack(spacing: 0) {
                    Divider()
                    actionBar
                }
                .onGeometryChange(for: CGSize.self) {
                    $0.size
                } action: { size in
                    if size.width != barSize.width || size.height > barSize.height {
                        barSize = size
                    }
                }
            }
        }
    }

    private var chart: some View {
        var shown = place
        if isPinned {
            shown.size.height = max(place.size.height - barSize.height, 0)
        }
        return ChartSection()
            .environment(\.chartPlace, shown)
            .environment(\.chartTrash, trash)
    }

    private var finderButton: some View {
        Button {
            reveal(detail.node)
        } label: {
            Label("Show in Finder", systemImage: "folder")
                .frame(maxWidth: .infinity)
        }
    }

    private var missingNote: some View {
        note("This item is no longer there. Scan again to update the list.")
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Kaydırmadan erişilen ad, boyut ve eylemler
    /// The name, size and actions, reachable without scrolling
    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let selection {
                    Text("\(selection.count) rows selected")
                        .font(.headline)
                    Spacer(minLength: 0)
                    Text(
                        verbatim: Texts.size(
                            selection.size, isLowerBound: selection.isLowerBound, isUnknown: false))
                } else {
                    Text(verbatim: name)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(name)
                    Spacer(minLength: 0)
                    Text(verbatim: detailSize)
                        .layoutPriority(1)
                }
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
            if selection == nil, let group = selectedGroupText {
                note(group)
            }
            if isMissing, selection == nil {
                missingNote
            }
            HStack(spacing: 8) {
                if selection == nil {
                    finderButton
                }
                TrashButton(trash: trash, showsReason: false)
            }
            TrashReason(refusal: trash.refusal())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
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
            Text(verbatim: detailSize)
                .font(.title.weight(.medium))
                .monospacedDigit()
            if let group = selectedGroupText {
                Text(group)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var detailSize: String {
        Texts.size(
            detail.allocated, isLowerBound: detail.isLowerBound, isUnknown: detail.isSizeUnknown)
    }

    private var selectedGroupText: LocalizedStringKey? {
        detail.selectedGroup.map { group in
            let size = Texts.size(
                group.size, isLowerBound: group.isLowerBound,
                isUnknown: group.isLowerBound && group.size == 0)
            return "Selected: \(Texts.smallerItems(group.count)), \(size)"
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
            UnreadDetailLinks(
                states: diskUse?.showsNotSeenReasons == true ? [] : detail.states, path: detail.path
            )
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
            // Seçilebilir yazı kendini iki öğe olarak sunar; ad ve yol tek öğedir
            // Selectable text shows up as two elements; the name and the path are one
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
        }
    }

    private func fact(_ label: LocalizedStringKey, _ value: String) -> some View {
        // `GridRow` tek öğe olamaz; adı değerin öğesi taşır
        // A `GridRow` cannot be one element; the element of the value carries the name
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(verbatim: value)
                .monospacedDigit()
                .accessibilityLabel(Text(label))
                .accessibilityValue(Text(verbatim: value))
        }
    }
}
