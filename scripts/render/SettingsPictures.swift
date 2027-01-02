import AppKit
import BrowseCore
import Foundation
import LeasedAccess
import ScanCore
import SwiftUI
import TrashCore
import UpdateCheck
import VolumeInfo

/// Ayarlar penceresinin ve başlangıç ekranındaki güncelleme şeritlerinin resimleri
/// Pictures of the Settings window and of the update strips on the start screen
@MainActor
func settingsPictures() -> [Picture] {
    var pictures = [
        settings("unchanged"),
        settings("restart-offered", language: .turkish),
        settings("restart-scanning", language: .turkish, confirming: true) { scanningSession() },
        settings("restart-result", language: .english, confirming: true) { resultSession() },
        settings("restart-refused", language: .english) { refusingSession() },
        settings("restart-failed", language: .turkish, failed: true),
    ]
    let results: [(String, PictureNetwork.Answer, cask: Bool)] = [
        ("newer", .release("v9.9.9"), false), ("newer-cask", .release("v9.9.9"), true),
        ("up-to-date", .release("v1.0.0"), false), ("no-release", .status(404), false),
        ("offline", .offline, false), ("unexpected", .status(500), false),
        ("rate-limited", .status(403), false),
    ]
    pictures += results.map { name, answer, cask in
        settings("check-\(name)") {
            checked(pictureUpdates(PictureNetwork(answer), cask: cask))
        }
    }
    // Yeni sürüm bilinirken başarısız bir denetim / A failed check while a newer version is known
    pictures.append(
        settings("check-offline-known") {
            let network = PictureNetwork()
            let updates = checked(pictureUpdates(network, cask: true))
            network.answers(.offline)
            updates.checkAndTell()
            spin { network.count == 2 && !updates.isCheckingByHand }
            return updates
        })
    pictures.append(
        settings("check-running") {
            let updates = pictureUpdates(PictureNetwork(.silence))
            updates.setAutomatic(true)
            updates.checkAndTell()
            spin { updates.isCheckingByHand }
            return updates
        })
    pictures += [
        start("question") { pictureUpdates(PictureNetwork()) },
        start("newer") {
            let updates = pictureUpdates(PictureNetwork())
            updates.setAutomatic(true)
            return checked(updates)
        },
        start("newer-cask") {
            let updates = pictureUpdates(PictureNetwork(), cask: true)
            updates.setAutomatic(true)
            return checked(updates)
        },
        // Soru yanıtlanmadan elle denetlenirse ikisi birden / Both after a check by hand
        start("question-and-newer") { checked(pictureUpdates(PictureNetwork(), cask: true)) },
        // En dar pencerede en yüksek şeritler / The tallest strips in the smallest window
        start("smallest", size: CGSize(width: 900, height: 520)) {
            checked(pictureUpdates(PictureNetwork(), cask: true))
        },
        // Saklanan sonuç da varken / With a result kept too
        start("question-kept", isKeeping: true) { pictureUpdates(PictureNetwork()) },
        start("smallest-kept", size: CGSize(width: 900, height: 520), isKeeping: true) {
            checked(pictureUpdates(PictureNetwork(), cask: true))
        },
    ]
    return pictures
}

@MainActor
private func spin(until condition: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 5)
    while !condition() && Date.now < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
}

/// Elle bir denetim yapıp sonucunu bekler / Makes a check by hand and waits for its outcome
@MainActor
private func checked(_ updates: UpdateModel) -> UpdateModel {
    updates.checkAndTell()
    spin { updates.shownResult != nil && !updates.isCheckingByHand }
    return updates
}

@MainActor
private func settings(
    _ name: String, language choice: LanguageChoice = .system, confirming: Bool = false,
    failed: Bool = false, session: @escaping @MainActor () -> SessionModel = { SessionModel() },
    updates: @escaping @MainActor () -> UpdateModel = { pictureUpdates(PictureNetwork()) }
) -> Picture {
    Picture(name: "settings-\(name)", size: nil) {
        let (defaults, domain) = scratchDefaults(named: "language")
        let language = LanguageSetting(defaults: defaults, domain: domain)
        language.choose(choice)
        var view = SettingsView(
            session: session(), language: language, isConfirming: confirming, didFail: failed)
        view.updates = updates()
        return AnyView(view)
    }
}

@MainActor
private func settings(
    _ name: String, updates: @escaping @MainActor () -> UpdateModel
) -> Picture {
    settings(name, session: { SessionModel() }, updates: updates)
}

@MainActor
private func start(
    _ name: String, size: CGSize = CGSize(width: 980, height: 640), isKeeping: Bool = false,
    updates: @escaping @MainActor () -> UpdateModel
) -> Picture {
    Picture(name: "start-update-\(name)", size: size) {
        var environment = SessionEnvironment()
        let disks = Sample.disks
        environment.listDisks = { disks }
        environment.mountPoints = { ["/", "/Volumes/Made Up", "/Volumes/Spare"] }
        let session = isKeeping ? keepingSession() : SessionModel(environment: environment)
        var view = RootView(session: session)
        view.updates = updates()
        Task { await session.refreshDisks() }
        spin { !session.disks.isEmpty }
        return AnyView(view)
    }
}

/// Uydurma bir taramanın sürdüğü oturum / A session with a made-up scan running
@MainActor
private func scanningSession(_ scans: Scans = Scans()) -> SessionModel {
    var environment = SessionEnvironment()
    // Gerçek disk adları resme girmez / No real disk name gets into a picture
    let disks = Sample.disks
    environment.listDisks = { disks }
    environment.starter = HeldStarter(scans: scans)
    environment.picker = MadeUpPicker()
    environment.inspect = { path in
        ScanTarget(
            path: path, volume: VolumeLocation(mountPoint: "/Volumes/Made Up", isLocal: true))
    }
    environment.measure = { _ in nil }
    environment.mountPoints = { ["/", "/Volumes/Made Up"] }
    let session = SessionModel(environment: environment)
    Task { await session.chooseFolder() }
    spin { session.isScanning }
    return session
}

@MainActor
private func resultSession() -> SessionModel {
    let scans = Scans()
    let session = scanningSession(scans)
    scans.finish()
    spin { !session.isScanning }
    return session
}

/// Başlangıç ekranında bir sonuç saklayan oturum / A session keeping a result on the start screen
@MainActor
private func keepingSession() -> SessionModel {
    let session = resultSession()
    session.backToStart()
    Task { await session.refreshDisks() }
    return session
}

/// Sonucu belirsiz bir taşıması açık duran oturum / A session with an unclear move still open
@MainActor
private func refusingSession() -> SessionModel {
    var environment = SessionEnvironment()
    environment.trash = PictureTrashService(outcomes: [
        "Harbour.mov": .uncertain(lastKnown: URL(filePath: "/Made Up Trash/Harbour.mov"))
    ])
    environment.measureFreed = { _, _, _ in 0 }
    let session = SessionModel(environment: environment)
    let tree = Sample.tree
    let browser = BrowserModel(
        tree: PictureTree(), rootName: "Made-up HD", rootIsDisk: true,
        unread: UnreadFolders(in: tree), diskUse: Sample.diskUse(nil))
    session.trash.review(
        [tree.node(path: ["Film Archive", "Projects", "Harbour.mov"])], of: browser,
        lease: .forTesting(directory: URL(filePath: "/Made Up")))
    wait(session.trash)
    session.trash.confirm()
    wait(session.trash)
    return session
}
