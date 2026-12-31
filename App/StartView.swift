import BrowseCore
import SwiftUI
import VolumeInfo

/// Başlangıç: yerel diskler, klasör seçme ve bırakma
/// The start screen: local disks, choosing and dropping a folder
struct StartView: View {
    let disks: [Disk]
    let scan: (Disk) -> Void
    let chooseFolder: () -> Void
    /// Açıklama başlangıç diski için görülene kadar; sonra rehber Yardım menüsünde
    /// Until the explanation was seen for the start-up disk; after that the guide is in Help
    var showsGuideLink = true
    var showGuide: () -> Void = {}
    /// Bellekte saklanan sonuç; kartların üstünde durur
    /// The result kept in memory; it sits above the cards
    var keptResult: BrowserModel?
    var backToResult: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(spacing: CardGrid.spacing) {
                if let keptResult {
                    KeptResultRow(
                        name: displayName(keptResult.rootName), scannedAt: keptResult.scannedAt,
                        back: backToResult)
                }
                CardLayout {
                    ForEach(disks) { disk in
                        DiskCard(disk: disk) { scan(disk) }
                    }
                }
                dropZone
                if showsGuideLink {
                    Button("How to Allow Access…", action: showGuide)
                        .buttonStyle(.link)
                }
                if disks.contains(where: { $0.purgeable != nil }) {
                    Text(
                        "Purgeable space is counted as used here. Finder may count it as available."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: 980)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        // Sığınca ortalanır, sığmayınca baştan başlar: başlangıç diski görünür kalır
        // Centred when it fits, from the top when it does not: the startup disk stays in sight
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private var dropZone: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Drop a folder here or")
                .foregroundStyle(.secondary)
            Button("Choose Folder…", action: chooseFolder)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
    }
}

/// Saklanan sonuç: taranan yer, ne zaman tarandığı ve dönüş düğmesi. Return başlangıç diskinde
/// kalır, bu yüzden düğmenin kısayolu yoktur.
///
/// The kept result: the scanned place, when it was scanned and the button back to it. Return stays
/// with the start-up disk, so the button has no shortcut.
private struct KeptResultRow: View {
    let name: String
    let scannedAt: Date
    let back: () -> Void
    /// "Bugün" buna göre söylenir; gün değişince yenilenir, yoksa gece yarısından sonra da
    /// "bugün" denirdi
    /// "Today" is told against this; new when the day changes, or it would still say "today" after
    /// midnight
    @State private var now = Date()

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .accessibilityHidden(true)
            // VoiceOver'da tek cümle / One sentence for VoiceOver
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.primary)
                    .help(name)
                Text(verbatim: Texts.scanTime(scannedAt, now: now))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Back to Result", action: back)
        }
        .foregroundStyle(.secondary)
        .padding(14)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary)
        }
        // Bildirim herhangi bir iş parçacığından gelebilir / It can be posted on any thread
        .onReceive(
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
                .receive(on: DispatchQueue.main)
        ) { _ in now = Date() }
    }
}

/// `CardGrid` yerleşimi; kartların sırası görünümdeki sıradır
/// The layout of `CardGrid`; the cards keep the order of the views
private struct CardLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // Ölçü sorulurken en sonsuz ya da boş olabilir / The width may be none or infinite when
        // only measuring
        let proposed = proposal.width ?? CardGrid.minimumWidth
        let width = proposed.isFinite ? proposed : CardGrid.minimumWidth
        let frames = frames(subviews, width: width)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        for (subview, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        let card = ProposedViewSize(
            width: CardGrid.cardWidth(cards: subviews.count, width: width), height: nil)
        return CardGrid.frames(
            heights: subviews.map { $0.sizeThatFits(card).height }, width: width)
    }
}

private struct DiskCard: View {
    let disk: Disk
    let scan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: disk.isStartupDisk ? "laptopcomputer" : "externaldrive")
                    .accessibilityHidden(true)
                Text(displayName(disk.name))
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.primary)
                    .help(disk.name)
                Spacer(minLength: 8)
                scanButton
            }
            UsageBar(fraction: fraction)
            usage
                .fixedSize(horizontal: false, vertical: true)
            if let purgeable = disk.purgeable, purgeable > 0 {
                Text("About \(Texts.size(purgeable)) purgeable")
            }
            switch disk.viewOnly {
            case .format(let format):
                Text("\(format): view only, nothing can be moved to the Trash")
            case .readOnly:
                Text("Read only: view only, nothing can be moved to the Trash")
            case nil:
                EmptyView()
            }
        }
        .foregroundStyle(.secondary)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary)
        }
        // Kart diskin adıyla bir gruptur / A card is a group named after its disk
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: displayName(disk.name)))
    }

    private var usage: Text {
        let used = Texts.size(disk.used)
        let free = Texts.size(disk.free)
        guard let percent = Fullness.percent(used: disk.used, total: disk.total) else {
            return Text("\(used) used · \(free) free")
        }
        return Text(
            "\(used) of \(Texts.size(disk.total)) used (\(Texts.wholePercent(percent))) · \(free) free"
        )
    }

    private var fraction: Double {
        disk.total == 0 ? 0 : Double(disk.used) / Double(disk.total)
    }

    @ViewBuilder
    private var scanButton: some View {
        let button = Button("Scan Disk", action: scan)
            .accessibilityLabel(Text("Scan Disk \(displayName(disk.name))"))
        if disk.isStartupDisk {
            button
                .buttonStyle(.borderedProminent)
                .tint(Palette.primaryButton.color)
                // Return başlangıç diskini tarar / Return scans the startup disk
                .keyboardShortcut(.defaultAction)
        } else {
            button
        }
    }
}

/// Doluluk ya da ilerleme çubuğu / A bar for how full or how far
struct UsageBar: View {
    let fraction: Double
    var tone = Palette.item

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track.color)
                Capsule()
                    .fill(tone.color)
                    .frame(width: proxy.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
