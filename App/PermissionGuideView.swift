import AppKit
import BrowseCore
import SwiftUI

/// Sistem Ayarları'nı açar; testler ve resimler yerine boş bir iş koyar. Açılamazsa `false`.
/// Opens System Settings; tests and pictures put a stand-in in its place. `false` if it failed.
struct SettingsOpener {
    var open: @MainActor (URL) -> Bool

    static let system = SettingsOpener { NSWorkspace.shared.open($0) }
}

/// Ekran ve pencerenin ortak adımları / The steps shared by the screen and the sheet
private struct PermissionSteps: View {
    let guide: PermissionGuide

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(guide.stepKeys.enumerated()), id: \.element) { index, key in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(index + 1).")
                        .monospacedDigit()
                    Text(Texts.keyed(key))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            Text(Texts.keyed(guide.warningKey))
                .fixedSize(horizontal: false, vertical: true)
            Text("The app is listed as “\(Self.appName)”.")
                .foregroundStyle(.secondary)
        }
    }

    private static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "DiskUsage"
    }
}

private struct PermissionReasons: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(
                "macOS keeps some folders private from apps. With access this app can measure more of them; some places stay closed to every app."
            )
            Text("Nothing it reads leaves this Mac.")
            Text(
                "You can scan without access. macOS may then ask you several questions while it scans, and some sizes may be minimums."
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// İlk bütün disk taramasından önce; izinsiz devam etmek de tam bir seçenektir
/// Before the first scan of a whole disk; going on without access is a full choice too
struct PermissionIntroView: View {
    let guide: PermissionGuide
    let opener: SettingsOpener
    /// Ayarlar açıldı / The settings were opened
    let didOpen: () -> Void
    let scan: () -> Void
    let back: () -> Void
    /// Ekrandan bırakılmış bir sonuç varsa / If there is a result that was on screen
    var backToResult: (() -> Void)?
    /// Resimlerde açıldıktan sonraki hali / The state after opening, for the pictures
    @State var opened = false
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("To see the whole disk")
                    .font(.title3.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
                PermissionReasons()
                PermissionSteps(guide: guide)
                if opened {
                    Text(
                        "After changing access, scan. If nothing changes, quit and reopen the app."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                if failed {
                    Text("System Settings did not open. Open it from the Apple menu.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if let backToResult {
                        Button("Back to Result", action: backToResult)
                            .keyboardShortcut(.cancelAction)
                        Button("Back to Start", action: back)
                    } else {
                        Button("Back to Start", action: back)
                            .keyboardShortcut(.cancelAction)
                    }
                    Spacer()
                    Button("Scan Now", action: scan)
                        .keyboardShortcut(.return, modifiers: .command)
                    Button(Texts.keyed(guide.openButtonKey), action: openSettings)
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.primaryButton.color)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 6)
            }
            .padding(20)
            .frame(maxWidth: 560)
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }

    private func openSettings() {
        didOpen()
        failed = !opener.open(guide.settingsURL)
        opened = !failed
    }
}

/// Sonradan yeniden bakılan rehber / The guide, looked at again later
struct PermissionGuideSheet: View {
    let guide: PermissionGuide
    let opener: SettingsOpener
    /// Ayarlar açılmadan hemen önce / Just before the settings are opened
    let didOpen: () -> Void
    /// Taranacak bir sonuç yoksa `nil` / `nil` if there is nothing to scan again
    let rescan: (() -> Void)?
    let close: () -> Void
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Access to folders")
                        .font(.title3.weight(.medium))
                        .accessibilityAddTraits(.isHeader)
                    PermissionReasons()
                    PermissionSteps(guide: guide)
                    Text(
                        "The app cannot tell what you allowed. The list of unread folders shows the folders it could not read."
                    )
                    .foregroundStyle(.secondary)
                    Text(
                        "After changing access, scan again. If nothing changes, quit and reopen the app."
                    )
                    if failed {
                        Text("System Settings did not open. Open it from the Apple menu.")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack(spacing: 8) {
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if let rescan {
                    Button("Scan Again", action: rescan)
                        .keyboardShortcut("r")
                }
                Button(Texts.keyed(guide.openButtonKey)) {
                    didOpen()
                    failed = !opener.open(guide.settingsURL)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.primaryButton.color)
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 540, height: 480)
    }
}
