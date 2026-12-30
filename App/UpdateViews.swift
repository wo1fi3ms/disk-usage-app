// Güncelleme denetiminin bütün ekranları. Mağaza derlemesinde `UPDATE_CHECK` tanımlanmaz ve bu
// dosya boş derlenir.
// Every screen of the update check. A store build does not define `UPDATE_CHECK`, and this file
// compiles to nothing.
#if UPDATE_CHECK
    import AppKit
    import SwiftUI
    import UpdateCheck

    /// Ekranların dışarıda yaptırdıkları; testler ve resimler yerine boş işler koyar
    /// What the screens ask of the outside; tests and pictures put stand-ins in their place
    struct UpdateActions {
        var openPage: @MainActor (URL) -> Void
        var copy: @MainActor (String) -> Void
        /// Terminal'i yalnızca açar; ona komut vermez / Only opens Terminal; gives it no command
        var openTerminal: @MainActor () -> Void

        static let system = UpdateActions(
            openPage: { NSWorkspace.shared.open($0) },
            copy: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString($0, forType: .string)
            },
            openTerminal: {
                let workspace = NSWorkspace.shared
                if let terminal = workspace.urlForApplication(
                    withBundleIdentifier: "com.apple.Terminal")
                {
                    workspace.openApplication(at: terminal, configuration: .init())
                }
            })
    }

    extension UpdateModel {
        /// Paketin kendi adresi ve sürümüyle; biri okunamazsa denetim yoktur
        /// With the address and version of the bundle; without either there is no check
        static func ofBundle(
            _ bundle: Bundle = .main, defaults: UserDefaults = .standard
        ) -> UpdateModel? {
            func value(_ key: String) -> String? {
                bundle.object(forInfoDictionaryKey: key) as? String
            }
            guard let repository = value("ReleaseRepository").flatMap(Repository.init),
                let version = value("CFBundleShortVersionString").flatMap({ AppVersion($0) })
            else {
                return nil
            }
            return UpdateModel(repository: repository, current: version, defaults: defaults)
        }

        /// Elle denetim: sonucu VoiceOver'a da söylenir
        /// A check by hand: the outcome is told to VoiceOver too
        func checkAndTell() {
            Task {
                let result = await checkNow()
                Announcer.say(result.message)
            }
        }
    }

    extension UpdateResult {
        var isNewer: Bool {
            if case .newer = self { true } else { false }
        }

        /// Sonucun yazısı; yanıttan hiçbir metin girmez
        /// The text of the outcome; no text of the answer goes into it
        var message: String {
            switch self {
            case .newer(let version):
                String(localized: "Version \(version.description) is available.")
            case .upToDate:
                String(localized: "You have the latest version.")
            case .noRelease:
                String(localized: "No version has been released yet.")
            case .offline:
                String(
                    localized: "GitHub could not be reached. Check your connection and try again.")
            case .unexpected:
                String(localized: "GitHub’s answer was not understood. Try again later.")
            case .rateLimited:
                String(
                    localized:
                        "GitHub is not taking more requests from this network for now. Try again later."
                )
            }
        }
    }

    /// Ayarlar'daki güncelleme grubu / The group of updates in Settings
    struct UpdateSettings: View {
        let model: UpdateModel
        let actions: UpdateActions

        var body: some View {
            Toggle(
                "Check automatically once a day",
                isOn: Binding(
                    get: { model.consent == .allowed },
                    set: { isOn in
                        model.setAutomatic(isOn)
                        Task { await model.checkIfDue() }
                    })
            )
            Text(
                "The app asks GitHub for the number of the latest version. Nothing about this Mac or its disks is sent; GitHub sees your IP address, as with any connection."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            Divider()
            Text("Installed version: \(model.current.description)")
            HStack(spacing: 10) {
                Button("Check for Updates…") { model.checkAndTell() }
                    .disabled(model.isCheckingByHand)
                Group {
                    if let last = model.lastCheck {
                        Text(
                            "Last checked: \(last.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Never checked")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            if model.isCheckingByHand {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(Text("Checking…"))
                    Text("Checking…")
                        .accessibilityHidden(true)
                }
            } else if let result = model.shownResult, !result.isNewer {
                Text(verbatim: result.message)
            }
            // Bilinen yeni sürüm, başarısız bir denetimin yanında da elde kalır
            // A newer version already known stays in reach, beside a failed check too
            if let version = model.availableVersion {
                Text(verbatim: UpdateResult.newer(version).message)
                Button("Open Release Page") {
                    actions.openPage(model.repository.releasePage(version))
                }
                if model.isCaskInstalled {
                    CaskUpgrade(command: model.repository.upgradeCommand, actions: actions)
                }
            }
        }
    }

    /// Cask ile kurulmuşsa komut; uygulama onu çalıştırmaz
    /// The command for a cask install; the app does not run it
    private struct CaskUpgrade: View {
        let command: String
        let actions: UpdateActions
        @State private var isCopied = false

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("Installed with Homebrew. To update, run this in Terminal:")
                Text(verbatim: command)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Button(isCopied ? "Copied" : "Copy") {
                        actions.copy(command)
                        isCopied = true
                        Announcer.say(String(localized: "Copied"))
                    }
                    Button("Open Terminal", action: actions.openTerminal)
                }
                Text("Homebrew can be a little behind GitHub.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Başlangıç ekranının üstündeki sakin şeritler: bir kez sorulan soru ve bulunan yeni sürüm.
    /// Pencere açmazlar ve hiçbirinin klavye kısayolu yoktur: Return diski taramayı sürdürür.
    ///
    /// The quiet strips at the top of the start screen: the question, asked once, and a newer
    /// version that was found. They open no window and have no keyboard shortcut: Return still
    /// scans the disk.
    struct UpdateStrips: View {
        let model: UpdateModel
        var actions = UpdateActions.system

        var body: some View {
            VStack(spacing: 0) {
                if model.consent == .unasked {
                    question
                    Divider()
                }
                if let version = model.noticeVersion {
                    notice(version)
                    Divider()
                }
            }
        }

        private var question: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("Check for new versions once a day?")
                    .fontWeight(.medium)
                    .accessibilityAddTraits(.isHeader)
                Text(
                    "The app asks GitHub for the number of the latest version. Nothing about this Mac or its disks is sent; GitHub sees your IP address, as with any connection."
                )
                .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Check Automatically") {
                        model.setAutomatic(true)
                        Task { await model.checkIfDue() }
                    }
                    Button("Not Now") { model.setAutomatic(false) }
                }
            }
            .strip()
        }

        private func notice(_ version: AppVersion) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(verbatim: UpdateResult.newer(version).message)
                        .fontWeight(.medium)
                    Spacer(minLength: 8)
                    Button("Open Release Page") {
                        actions.openPage(model.repository.releasePage(version))
                    }
                    Button("Dismiss") { model.dismissNotice() }
                }
                if model.isCaskInstalled {
                    CaskUpgrade(command: model.repository.upgradeCommand, actions: actions)
                }
            }
            .strip()
        }
    }

    extension View {
        fileprivate func strip() -> some View {
            fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 980, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
        }
    }
#endif
