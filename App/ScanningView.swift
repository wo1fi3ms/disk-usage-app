import BrowseCore
import SwiftUI

/// Tarama sürerken: bulunanlar, okunan klasör ve İptal
/// While a scan runs: what was found, the folder being read and Cancel
struct ScanningView: View {
    let status: ScanStatus
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading
                .font(.title3.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(Texts.size(status.bytes)) found")
                .font(.title.weight(.medium))
                .monospacedDigit()
                .padding(.top, 8)
            counts
                .foregroundStyle(.secondary)
                .monospacedDigit()
            progress
                .padding(.vertical, 6)
            current
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Scanning only reads; it changes nothing.")
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            HStack {
                Spacer()
                Button(action: cancel) {
                    HStack(spacing: 6) {
                        Text("Cancel")
                        // Tuşun üstündeki ad; çevrilmez / The name on the key, not translated
                        Text(verbatim: "esc")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 6)
        }
        .frame(width: 420)
        .padding(20)
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var heading: Text {
        status.title.isEmpty
            ? Text("Preparing the scan…") : Text("Scanning \(displayName(status.title))")
    }

    private var counts: Text {
        let items = Text("\(status.items) items")
        guard let fraction = status.fraction else {
            return items
        }
        return Text("\(items) · about \(Texts.percent(fraction))")
    }

    @ViewBuilder
    private var progress: some View {
        if status.isFinishing {
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel(Text("Putting the results together…"))
        } else if let fraction = status.fraction {
            UsageBar(fraction: fraction, tone: Palette.largest)
        } else {
            // Klasör taramasında yüzde yoktur / A folder scan has no percentage
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel(Text("Scanning"))
        }
    }

    private var current: Text {
        if status.isFinishing {
            return Text("Putting the results together…")
        }
        let names = status.folder.isEmpty ? [status.title] : status.folder
        return Text(verbatim: names.map(displayName).joined(separator: " › "))
    }
}
