import BrowseCore
import SwiftUI
import VolumeInfo

/// Başlangıç: yerel diskler, klasör seçme ve bırakma
/// The start screen: local disks, choosing and dropping a folder
struct StartView: View {
    let disks: [Disk]
    let scan: (Disk) -> Void
    let chooseFolder: () -> Void
    var showGuide: () -> Void = {}

    private let columns = [GridItem(.adaptive(minimum: 300, maximum: 480), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(disks) { disk in
                        DiskCard(disk: disk) { scan(disk) }
                    }
                }
                dropZone
                Button("How to Allow Access…", action: showGuide)
                    .buttonStyle(.link)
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
