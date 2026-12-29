import BrowseCore
import SwiftUI

/// Kök seçiliyken: diskin boyutu, dolu ve boş alanı, dolu alanın dökümü
/// With the root selected: the size of the disk, what is used and free, and what the used space
/// is made of
struct DiskUseSection: View {
    let use: DiskUse
    /// Sayılar tutmadığında sunulur / Offered when the numbers do not agree
    let rescan: (() -> Void)?
    /// Taramadan sonra Çöp Sepeti'ne taşınanların boyutu
    /// The size of what went to the Trash since the scan
    var moved: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Rakamlar taramanındır: çöptekiler yer tutmaya devam eder
            // The figures are those of the scan: what is in the Trash still takes space
            if let moved {
                Text(
                    "These figures are from the scan and still include \(moved) moved to the Trash."
                )
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                if let capacity = use.capacity {
                    row("Capacity", Texts.size(capacity.total))
                    row("Used", Texts.usedWithPercent(use))
                    purgeable
                    row("Free", Texts.size(capacity.free))
                } else {
                    row("Used", Texts.size(use.used))
                    purgeable
                }
            }
            bar
            VStack(alignment: .leading, spacing: 4) {
                ForEach(use.parts, id: \.part) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        PartFill(part: entry.part)
                            .frame(width: 10, height: 10)
                            .clipShape(RoundedRectangle(cornerRadius: 2))
                            .accessibilityHidden(true)
                        Text(Texts.keyed(entry.part.labelKey))
                        Spacer(minLength: 8)
                        Text(
                            verbatim: Texts.size(
                                entry.bytes, isLowerBound: entry.isAtLeast, isUnknown: false)
                        )
                        .monospacedDigit()
                        .layoutPriority(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            explanation
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Dolu alanın içindedir, o yüzden onun altında yazılır
    /// Part of what is used, so it is written below that
    @ViewBuilder
    private var purgeable: some View {
        if let bytes = use.purgeable, bytes > 0 {
            row("of which purgeable (estimate)", Texts.size(bytes))
        }
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    /// Bulunan, görülmeyen (taralı), öteki; kalan yol boş alandır
    /// Found, not seen (hatched), other; the rest of the track is free
    private var bar: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(use.shares, id: \.part) { entry in
                    PartFill(part: entry.part)
                        .frame(width: proxy.size.width * entry.share)
                }
                Spacer(minLength: 0)
            }
            .background(Palette.track.color)
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var explanation: some View {
        if let key = use.unseen.explanationKey {
            Text(Texts.keyed(key))
        } else if case .mismatch(let volumeUsed, let counted) = use.unseen {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "The numbers do not agree: the scanned volumes use \(Texts.size(volumeUsed)) and the scan found \(Texts.size(counted))."
                )
                if let rescan {
                    Button("Scan Again", action: rescan)
                }
            }
        }
    }
}

/// Bir parçanın dolgusu: gri, taralı ya da açık gri. Mavi "en büyük"e ayrılmıştır.
/// The fill of a part: grey, hatched or light grey. Blue is kept for "largest".
private struct PartFill: View {
    let part: DiskUse.Part

    var body: some View {
        switch part {
        case .found:
            Rectangle().fill(Palette.item.color)
        case .other:
            Rectangle().fill(Palette.group.color)
        case .notSeen:
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(track))
                var lines = Path()
                for x in stride(from: -size.height, through: size.width, by: 4) {
                    lines.move(to: CGPoint(x: x, y: size.height))
                    lines.addLine(to: CGPoint(x: x + size.height, y: 0))
                }
                context.stroke(lines, with: .color(Palette.item.color), lineWidth: 1.5)
            }
        }
    }

    private var track: Color { Palette.track.color }
}
