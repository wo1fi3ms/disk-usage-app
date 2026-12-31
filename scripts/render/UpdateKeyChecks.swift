import AppKit
import BrowseCore
import SwiftUI
import UpdateCheck

/// Ayarlar penceresi, başlangıç ekranındaki şeritler ve güncelleme denetimi. Ağ, pano, tarayıcı,
/// Terminal ve yeniden açma sahtedir.
///
/// The Settings window, the strips of the start screen and the update check. The network, the
/// clipboard, the browser, Terminal and reopening are stand-ins.
extension KeyChecks {
    static let network = PictureNetwork()
    static let updates = pictureUpdates(network, cask: true)
    static var settingsShown = 0
    private static var opened: [String] = []
    private static var copied: [String] = []
    private static var terminals = 0
    private static var quits = 0
    private static var reopenings = 0
    /// `false` ise çıkış reddedilmiş gibi davranılır / Quitting acts refused if `false`
    private static var canQuit = true

    static var commands: AppCommands {
        var commands = AppCommands(session: session)
        commands.updates = updates
        commands.showSettings = { settingsShown += 1 }
        return commands
    }

    static var updateActions: UpdateActions {
        UpdateActions(
            openPage: { opened.append($0.absoluteString) }, copy: { copied.append($0) },
            openTerminal: { terminals += 1 })
    }

    /// Gerçek temsilci; yalnız çıkış ve yeniden açma sahtedir
    /// The real delegate; only quitting and reopening are stand-ins
    private static let delegate: AppDelegate = {
        let delegate = AppDelegate()
        delegate.session = session
        delegate.openAgain = { reopenings += 1 }
        delegate.terminate = { [unowned delegate] in
            guard canQuit, delegate.applicationShouldTerminate(NSApp) == .terminateNow else {
                return
            }
            quits += 1
            delegate.applicationWillTerminate(
                Notification(name: NSApplication.willTerminateNotification))
        }
        return delegate
    }()

    private static func press(_ name: String, _ message: String) {
        pass()
        expect(button(name)?.accessibilityPerformPress?() == true, message)
        pass()
    }

    static func updatesOnTheStartScreen() {
        wait("no question on the start screen") { button("Check Automatically") != nil }
        expect(button("Not Now") != nil, "the question cannot be declined")
        audit("start, the question about updates")
        expect(network.count == 0, "a request was made before an answer")
        expect(updates.consent == .unasked, "the question answered itself")

        press("Check Automatically", "the question cannot be answered")
        wait("agreeing did not check") { network.count == 1 }
        wait("the newer version is not told") { button("Open Release Page") != nil }
        expect(button("Check Automatically") == nil, "the question is asked twice")
        audit("start, a newer version")
        press("Open Release Page", "the release page cannot be opened")
        expect(
            opened == ["https://github.com/made-up/sample-app/releases/tag/v9.9.9"],
            "the wrong page was opened: \(opened)")
        press("Copy", "the command cannot be copied")
        expect(
            copied == ["brew upgrade --cask made-up/tap/sample-app"],
            "the wrong command was copied: \(copied)")
        expect(said.last == "Copied", "copying was not said")
        press("Open Terminal", "Terminal cannot be opened")
        expect(terminals == 1, "Terminal was not asked for")
        press("Dismiss", "the strip cannot be dismissed")
        wait("the strip stayed") { button("Open Release Page") == nil }
        expect(network.count == 1, "the start screen made more than one request")

        // Menü: denetim yapar, sonucu gösteren pencereyi açar ve sonucu söyler
        // The menu: checks, opens the window that shows the outcome and says it
        network.answers(.release("v1.0.0"))
        refreshMenus()
        let menu = NSApp.mainMenu?.items.first?.submenu
        let settings = menu?.items.first { $0.title == "Settings…" }
        // Virgül tuşu Türkçe düzende `ö` olur / The comma key is `ö` on a Turkish layout
        expect(
            [",", "ö"].contains(settings?.keyEquivalent), "there is no Settings… with ⌘,")
        if let menu, let index = menu.items.firstIndex(where: { $0.title == "Check for Updates…" })
        {
            menu.performActionForItem(at: index)
        } else {
            expect(false, "there is no Check for Updates… in the app menu")
        }
        wait("the menu did not check") { network.count == 2 }
        expect(settingsShown == 1, "the menu did not open the window with the outcome")
        wait("the outcome was not said") { said.last == "You have the latest version." }
    }

    /// Ayarlar penceresini görünmeden kurar ve işi onun üstünde yürütür
    /// Sets the Settings window up unseen and runs `work` on it
    private static func inSettings(_ work: (LanguageSetting) -> Void) {
        let (defaults, domain) = scratchDefaults(named: "language")
        let language = LanguageSetting(defaults: defaults, domain: domain)
        var view = SettingsView(session: session, language: language)
        view.restart = { delegate.restart() }
        view.updates = updates
        view.updateActions = updateActions
        let hosting = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        hosting.frame = CGRect(x: 0, y: 0, width: SettingsView.width, height: 760)
        hosting.sizingOptions = []
        let settings = NSWindow(
            contentRect: hosting.frame, styleMask: [.titled, .closable], backing: .buffered,
            defer: false)
        settings.isReleasedWhenClosed = false
        settings.alphaValue = 0
        settings.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        settings.contentView = hosting
        settings.ignoresMouseEvents = true
        settings.orderBack(nil)
        let (mainWindow, mainRoot) = (window, root)
        (window, root) = (settings, hosting)
        pass(0.4)
        work(language)
        settings.orderOut(nil)
        settings.contentView = nil
        (window, root) = (mainWindow, mainRoot)
        pass()
    }

    /// Pencereye verilen Esc yalnızca Ayarlar penceresini kapatır; denetim sürsün diye pencere
    /// geri getirilir. Kanıtlanan, `SettingsView`'ın pencereye gelen bir Esc ile ne yaptığıdır. Bu
    /// pencere `Settings` sahnesinin kendisi değildir ve anahtar pencere olamaz: çalışan
    /// uygulamanın tuşu ona nasıl ulaştırdığı burada sınanmaz, elle denenir.
    ///
    /// Esc given to the window closes the Settings window and no other; the window is brought back
    /// so that the checks go on. What is proven is what `SettingsView` does with an Esc that
    /// reaches its window. This window is not that of the `Settings` scene itself and cannot be
    /// the key window: how the running app gets the key to it is not checked here but by hand.
    private static func escapeCloses(_ when: String) {
        let settings: NSWindow = window
        let others = NSApp.windows.filter { $0 !== settings && $0.isVisible }
        expect(settings.isVisible, "Settings is not there to close, \(when)")
        sendEscape()
        expect(!settings.isVisible, "Escape does not close Settings, \(when)")
        expect(others.allSatisfy(\.isVisible), "Escape closed another window, \(when)")
        settings.orderBack(nil)
        pass()
    }

    private static func radio(_ name: String) -> AnyObject? {
        elements("AXRadioButton").first { words($0) == name }
    }

    static func settingsAtTheStart() {
        inSettings { language in
            audit("settings")
            for name in ["System", "Türkçe", "English"] {
                expect(radio(name) != nil, "there is no choice \(name)")
            }
            expect(button("Restart Now") == nil, "a restart is offered without a change")
            window.makeFirstResponder(nil)
            escapeCloses("with nothing focused")
            // SwiftUI denetimlerinin kendi `NSView`'ları yoktur; odak barındıran görünümdedir
            // SwiftUI controls have no `NSView` of their own; the hosting view holds the focus
            expect(window.makeFirstResponder(root), "the settings view takes no focus")
            escapeCloses("with the view focused")
            expect(language.choice == .system, "closing changed the language")
            _ = radio("Türkçe")?.accessibilityPerformPress?()
            wait("Turkish was not chosen") { language.choice == .turkish }
            wait("no restart is offered") { button("Restart Now") != nil }
            audit("settings, another language")
            canQuit = false
            press("Restart Now", "the app cannot be restarted")
            expect(quits == 0 && reopenings == 0, "a refused quit reopened the app")
            expect(said.last?.hasPrefix("The app did not restart.") == true, "no word on failure")
            canQuit = true
            press("Restart Now", "the app cannot be restarted again")
            expect(quits == 1 && reopenings == 1, "the app was not reopened once")
            // Olağan bir çıkış yeniden açmaz / An ordinary quit does not reopen
            delegate.applicationWillTerminate(
                Notification(name: NSApplication.willTerminateNotification))
            expect(reopenings == 1, "an ordinary quit reopened the app")
            _ = radio("System")?.accessibilityPerformPress?()
            wait("the choice cannot be undone") { language.choice == .system }
            wait("a restart is still offered") { button("Restart Now") == nil }

            network.answers(.offline)
            let before = network.count
            press("Check for Updates…", "Settings cannot check")
            wait("Settings did not check") { network.count == before + 1 }
            wait("the failure was not said") {
                said.last == "GitHub could not be reached. Check your connection and try again."
            }
            audit("settings, a check without a connection")
            network.answers(.release("v9.9.9"))
            press("Check for Updates…", "Settings cannot check again")
            wait("the newer version is not shown") { button("Open Release Page") != nil }
            expect(button("Copy") != nil, "no command for a cask install")
            audit("settings, a newer version")

            let toggle = elements("AXCheckBox").first
            expect(updates.consent == .allowed, "the answer is not shown in Settings")
            _ = toggle?.accessibilityPerformPress?()
            wait("the automatic check cannot be turned off") { updates.consent == .declined }
            _ = toggle?.accessibilityPerformPress?()
            wait("the automatic check cannot be turned on") { updates.consent == .allowed }
        }
    }

    /// Süren bir taramayı yeniden başlatma söylemeden kaybetmez
    /// A restart does not give up a running scan without saying so
    static func settingsDuringAScan() {
        // Sonuçtan yeniden tarama başlatıp ayarlara bakar, sonra sonuca döner
        // Starts a rescan from the result, looks at the settings, and returns to a result
        session.rescan()
        wait("no rescan to restart over") { session.isScanning }
        restartAsks("The running scan will be stopped.", answers: false)
        scans.finish()
        wait("the rescan did not end") { !session.isScanning }
        wait("the list does not have the focus again") { isListFocused }
    }

    static func settingsWithAResult() {
        restartAsks(
            "The scan result will be lost. Nothing on your disks is changed.", answers: true)
    }

    /// Soru açıkken saklanan sonucun diski çıkarılırsa soru düşer ve sıradaki taramada
    /// sorulmadan geri gelmez
    /// With the disk of the kept result ejected while the question is up, the question goes and is
    /// not back unasked at the next scan
    static func settingsQuestionFallsAway() {
        Task { await session.chooseFolder() }
        wait("no scan to keep a result of") { session.isScanning }
        scans.finish()
        wait("the scan did not end") { !session.isScanning }
        session.backToStart()
        inSettings { language in
            language.choose(.english)
            press("Restart Now", "the app cannot be restarted")
            wait("no question over a kept result") { button("Restart Anyway") != nil }
            session.volumeDidUnmount("/Volumes/Made Up")
            expect(session.restartCost == .nothing, "the kept result did not go with its disk")
            wait("the question stays with nothing to lose") { button("Restart Anyway") == nil }
            Task { await session.chooseFolder() }
            wait("no scan after the ejection") { session.isScanning }
            expect(button("Restart Anyway") == nil, "the question is back unasked")
            expect(button("Restart Now") != nil, "no restart is offered during the next scan")
        }
        session.cancel()
        pass()
    }

    private static func restartAsks(_ warning: String, answers: Bool) {
        inSettings { language in
            language.choose(.english)
            let before = reopenings
            press("Restart Now", "the app cannot be restarted")
            expect(reopenings == before, "the app restarted without asking")
            wait("nothing is said about what is lost") { button("Restart Anyway") != nil }
            expect(
                elements("AXStaticText").contains { words($0) == warning },
                "the warning is not \(warning)")
            audit("settings, \(warning)")
            press("Cancel", "the restart cannot be cancelled")
            expect(reopenings == before && button("Restart Anyway") == nil, "Cancel restarted")
            press("Restart Now", "no question for Escape")
            wait("no question to close with Escape") { button("Restart Anyway") != nil }
            let settings: NSWindow = window
            sendEscape()
            expect(settings.isVisible, "Escape closed Settings over the question")
            expect(
                reopenings == before && button("Restart Anyway") == nil,
                "Escape did not cancel the question")
            // Tuş basılı kalırsa yinelenen Esc pencereyi kapatmaz
            // With the key held down, the repeated Esc does not close the window
            sendEscape(isRepeat: true)
            expect(settings.isVisible, "a held Escape closed Settings after the question")
            escapeCloses("after the question")
            if answers {
                press("Restart Now", "no second try")
                press("Restart Anyway", "the restart cannot be confirmed")
                expect(reopenings == before + 1, "the confirmed restart did not happen")
            }
        }
    }
}
