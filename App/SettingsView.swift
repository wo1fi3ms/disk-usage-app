import BrowseCore
import SwiftUI

#if UPDATE_CHECK
    import UpdateCheck
#endif

/// Ayarlar penceresi (⌘,): dil ve, doğrudan kanalda, güncellemeler
/// The Settings window (⌘,): the language and, in the direct channel, the updates
struct SettingsView: View {
    let session: SessionModel
    let language: LanguageSetting
    /// Uygulamayı yeniden başlatır; geri dönerse başlatamamıştır
    /// Restarts the app; if it returns, it could not
    var restart: @MainActor () -> Void = {}
    #if UPDATE_CHECK
        var updates: UpdateModel?
        var updateActions = UpdateActions.system
    #endif
    /// Resimlerde onay sorusu açıkken / With the question open, for the pictures
    @State var isConfirming = false
    @State var didFail = false

    static let width: CGFloat = 480

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: Text("Language")) {
                languageChoice
            }
            #if UPDATE_CHECK
                if let updates {
                    SettingsGroup(title: Text("Updates")) {
                        UpdateSettings(model: updates, actions: updateActions)
                    }
                }
            #endif
        }
        .padding(20)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.background.color)
        // Soru açıkken Esc yalnızca soruyu kapatır (İptal düğmesi)
        // With the question open Esc only closes the question (the Cancel button)
        .background(EscapeClosesWindow(isOn: !isAsking))
        .onAppear { language.refresh() }
        // Pencere kapanınca görünüm yok edilmez; soru yeniden açılışta beklemesin
        // Closing the window does not destroy the view; the question is not to wait for the next
        // opening
        .onDisappear { isConfirming = false }
        // Dil Sistem Ayarları'ndan da değişebilir / The language can change in System Settings too
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in language.refresh() }
        // Söylenen engel kaldırılıp pencereye dönülünce eski yazı kalmasın
        // Once the obstacle is gone and the window is back, the old message is not to stay
        .onReceive(
            NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
        ) { _ in didFail = false }
        .onChange(of: session.restartCost) { _, cost in
            didFail = false
            // Kaybedilecek bir şey kalmayınca ya da yeniden başlatma reddedilince soru düşer;
            // yoksa sıradaki taramada sorulmadan geri gelirdi
            // With nothing left to lose, or a restart refused, the question goes; otherwise it
            // would be back unasked at the next scan
            if cost == .nothing || cost == .refused {
                isConfirming = false
            }
        }
    }

    @ViewBuilder
    private var languageChoice: some View {
        Picker(
            "Language",
            selection: Binding(
                get: { language.choice },
                set: {
                    language.choose($0)
                    isConfirming = false
                    didFail = false
                })
        ) {
            ForEach(LanguageChoice.allCases, id: \.self) { choice in
                if let name = choice.ownName {
                    Text(verbatim: name).tag(choice)
                } else {
                    Text("System").tag(choice)
                }
            }
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
        Text("Numbers and dates follow the region of this Mac.")
            .font(.callout)
            .foregroundStyle(.secondary)
        if language.needsRestart {
            Divider()
            Text("The new language appears after the app restarts.")
            restartControls
        }
    }

    /// Yeniden başlatma sorusu ve İptal düğmesi ekranda / The restart question, with its Cancel
    /// button, is on screen
    private var isAsking: Bool {
        let cost = session.restartCost
        return language.needsRestart && isConfirming && cost != .nothing && cost != .refused
    }

    /// Yeniden başlatma, çıkışın kuralına uyar ve bir taramayı söylemeden kaybetmez
    /// A restart obeys the rule of quitting and loses no scan without saying so
    @ViewBuilder
    private var restartControls: some View {
        let cost = session.restartCost
        if cost == .refused {
            Text(
                "The app cannot restart while items are moving to the Trash, or while an unclear result of a move is open."
            )
            .foregroundStyle(.secondary)
            Button("Restart Now") {}
                .disabled(true)
        } else if isAsking {
            Text(
                cost == .losesRunningScan
                    ? "The running scan will be stopped."
                    : "The scan result will be lost. Nothing on your disks is changed."
            )
            HStack {
                Button("Cancel") { isConfirming = false }
                    .keyboardShortcut(.cancelAction)
                Button("Restart Anyway", action: restartNow)
            }
        } else {
            Button("Restart Now") {
                if cost == .nothing {
                    restartNow()
                } else {
                    isConfirming = true
                }
            }
        }
        if didFail {
            Text("The app did not restart. Close the open dialog, or quit and open the app again.")
        }
    }

    private func restartNow() {
        restart()
        // Buraya yalnızca uygulama kapanmadıysa gelinir / Reached only if the app did not quit
        didFail = true
        isConfirming = false
        Announcer.say(
            String(
                localized:
                    "The app did not restart. Close the open dialog, or quit and open the app again."
            ))
    }
}

/// Esc'ye basılınca içinde olduğu pencereyi kapatır. SwiftUI'nin `onExitCommand`'i odak ister;
/// AppKit ise bir tuş kısayolunu odağa bakmadan pencerenin bütün görünümlerine sorar.
///
/// Closes the window it is in when Esc is pressed. SwiftUI's `onExitCommand` needs the focus;
/// AppKit offers a key equivalent to every view of the window, wherever the focus is.
private struct EscapeClosesWindow: NSViewRepresentable {
    let isOn: Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }

    func updateNSView(_ view: Catcher, context: Context) {
        view.isOn = isOn
    }

    final class Catcher: NSView {
        var isOn = false

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            // Basılı tutulan Esc, soruyu kapattıktan sonra pencereyi de kapatmasın
            // An Esc held down is not to close the window after it closed the question
            guard isOn, let window, event.window === window, !event.isARepeat,
                event.charactersIgnoringModifiers == "\u{1b}",
                event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
            else {
                return super.performKeyEquivalent(with: event)
            }
            window.performClose(nil)
            return true
        }
    }
}

/// Başlıklı, çerçeveli bir ayar grubu; disk kartlarıyla aynı görünüm
/// A framed group of settings with a title, looking like the disk cards
private struct SettingsGroup<Content: View>: View {
    let title: Text
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            title
                .fontWeight(.medium)
                .accessibilityAddTraits(.isHeader)
            content
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}
