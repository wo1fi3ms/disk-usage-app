import BrowseCore
import SwiftUI

/// Birden çok satır seçiliyken panelin özeti / The panel's summary with several rows selected
struct TrashSelectionSummary: View {
    let selection: BrowserModel.SelectionSummary

    var body: some View {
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
}

/// Panelin altındaki düğme ve kapalıysa nedeni. Üç nokta: önce onay penceresi açılır.
/// The button at the bottom of the panel, with the reason if it is off. The ellipsis: a
/// confirmation opens first.
struct TrashButton: View {
    let trash: TrashCommand
    /// Sabit çubukta neden düğmelerin altında yazılır
    /// In the pinned bar the reason is written below the buttons
    var showsReason = true

    var body: some View {
        let refusal = trash.refusal()
        Button(action: trash.ask) {
            Label("Move to Trash…", systemImage: "trash")
                .frame(maxWidth: .infinity)
        }
        .disabled(refusal != nil)
        if showsReason {
            TrashReason(refusal: refusal)
        }
    }
}

/// Komutun kapalı olma nedeni / Why the command is off
struct TrashReason: View {
    let refusal: TrashRefusal?

    var body: some View {
        if let phrase = refusal?.phrase {
            Text(verbatim: Texts.phrase(phrase))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Bu taramadan beri taşınanlar listenin altında yazar. Sepetin sonradan boşaltılıp
/// boşaltılmadığı bilinmez, bu yüzden söz geçmişi anlatır.
/// What was moved since this scan is written under the list. Whether the Trash was emptied
/// later is not known, so the words tell of the past.
struct TrashStrip: View {
    let moved: String
    let openTrash: () -> Void

    /// Hiçbir şey taşınmadıysa `nil` / `nil` if nothing was moved
    static func size(of browser: BrowserModel) -> String? {
        guard browser.movedCount > 0 else {
            return nil
        }
        return Texts.size(
            browser.movedSize, isLowerBound: browser.movedSizeIsLowerBound, isUnknown: false)
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "trash")
                .accessibilityHidden(true)
            Text(
                "\(moved) moved to the Trash since this scan. Space is freed only when the Trash is emptied."
            )
            Spacer()
            Button("Open Trash", action: openTrash)
                .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// Disk rakamları taramanındır: çöptekiler yer tutmaya devam eder
/// The disk figures are those of the scan: what is in the Trash still takes space
struct TrashFiguresNote: View {
    let moved: String

    var body: some View {
        Text("These figures are from the scan and still include \(moved) moved to the Trash.")
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }
}
