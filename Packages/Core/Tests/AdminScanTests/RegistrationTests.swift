import Foundation
import Synchronization
import Testing

@testable import AdminScanClient
@testable import AdminScanLink

/// Sistemdeki kaydın yerine geçer; hiçbir launchd işi kaydedilmez
/// Stands in for the registration in the system; no launchd job is registered
private final class FakeRegistry: DaemonRegistry {
    private struct State {
        var status: DaemonStatus
        var calls: [String] = []
    }

    private let state: Mutex<State>
    private let afterRegistering: DaemonStatus
    private let failsToRegister: Bool
    private let failsToUnregister: Bool

    init(
        _ status: DaemonStatus = .notRegistered, afterRegistering: DaemonStatus = .enabled,
        failsToRegister: Bool = false, failsToUnregister: Bool = false
    ) {
        state = Mutex(State(status: status))
        self.afterRegistering = afterRegistering
        self.failsToRegister = failsToRegister
        self.failsToUnregister = failsToUnregister
    }

    var calls: [String] { state.withLock { $0.calls } }

    func set(_ status: DaemonStatus) {
        state.withLock { $0.status = status }
    }

    func status() -> DaemonStatus { state.withLock { $0.status } }

    func register() throws {
        state.withLock {
            $0.calls.append("register")
            $0.status = afterRegistering
        }
        if failsToRegister {
            throw NSError(domain: "SMAppServiceErrorDomain", code: 1)
        }
    }

    func unregister() async throws {
        state.withLock { $0.calls.append("unregister") }
        if failsToUnregister {
            throw NSError(domain: "SMAppServiceErrorDomain", code: 2)
        }
        state.withLock { $0.status = .notRegistered }
    }

    func openSettings() {
        state.withLock { $0.calls.append("settings") }
    }
}

/// Geçici klasörde, yardımcısı olan bir uygulama / An app with a helper, in a temporary folder
private struct SampleApp {
    let folder: URL
    let bundle: URL
    let names = HelperNames(app: "org.example.sample")
    /// Ayar alanı geçici klasörde bir yoldur; testler `~/Library/Preferences` içinde dosya bırakmaz
    /// The settings domain is a path in the temporary folder; tests leave no file in
    /// `~/Library/Preferences`
    var suite: String { folder.appending(path: "defaults").path(percentEncoded: false) }

    init() throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "admin-scan-\(UUID().uuidString)", directoryHint: .isDirectory)
        bundle = folder.appending(path: "Sample.app", directoryHint: .isDirectory)
        let lists = bundle.appending(path: "Contents/Library/LaunchDaemons")
        try FileManager.default.createDirectory(at: lists, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: bundle.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: ["BundleProgram": "Contents/MacOS/SampleHelper"], format: .xml,
            options: 0
        ).write(to: lists.appending(path: names.propertyList))
        try update(to: "first")
    }

    func update(to contents: String) throws {
        try Data(contents.utf8).write(to: bundle.appending(path: "Contents/MacOS/SampleHelper"))
    }

    func registration(
        _ registry: FakeRegistry?, names: HelperNames? = HelperNames(app: "org.example.sample"),
        applications: String? = nil
    ) -> HelperRegistration {
        HelperRegistration(
            bundle: bundle, names: names, registry: registry,
            defaults: UserDefaults(suiteName: suite)!,
            applications: applications ?? folder.path(percentEncoded: false))
    }

    func remove() {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
}

@Test func registeringLeadsToReady() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    let registry = FakeRegistry()
    let registration = app.registration(registry)

    #expect(await registration.state() == .notRegistered)
    // Sormak hiçbir şey kaydetmez / Asking registers nothing
    #expect(registry.calls.isEmpty)
    #expect(try await registration.register() == .ready)
    #expect(registry.calls == ["register"])
    // Kayıt, uygulama yeniden açılınca da bilinir / The record is known after a relaunch, too
    #expect(await app.registration(registry).state() == .ready)

    try await registration.unregister()
    #expect(await registration.state() == .notRegistered)
    #expect(registry.calls == ["register", "unregister"])
}

/// Sistem izin beklerken hata da döndürür; bu bir başarısızlık değildir
/// While the system waits for the approval it also gives an error; that is no failure
@Test(arguments: [true, false])
func theApprovalOfAnAdministratorIsWaitedFor(fails: Bool) async throws {
    let app = try SampleApp()
    defer { app.remove() }
    let registry = FakeRegistry(afterRegistering: .requiresApproval, failsToRegister: fails)
    let registration = app.registration(registry)

    #expect(try await registration.register() == .waitingForApproval)
    await registration.openSystemSettings()
    #expect(registry.calls == ["register", "settings"])
    registry.set(.enabled)
    #expect(await registration.state() == .ready)
}

/// Hatadan sonra etkin görünen kayıt eskisi olabilir; hazır denmez
/// A registration that is enabled after an error may be the old one; it is not called ready
@Test func anErrorIsNotTakenForReady() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    let registration = app.registration(
        FakeRegistry(afterRegistering: .enabled, failsToRegister: true))
    await #expect(throws: HelperRegistrationError.self) { try await registration.register() }
    #expect(await registration.state() == .otherVersion)
}

@Test func anUpdatedHelperIsRegisteredAgain() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    let registry = FakeRegistry()
    let registration = app.registration(registry)
    _ = try await registration.register()

    try app.update(to: "second")

    #expect(await registration.state() == .otherVersion)
    #expect(registry.calls == ["register"])
    #expect(try await registration.register() == .ready)
    // Önce kaldırılır / Removed first
    #expect(registry.calls == ["register", "unregister", "register"])
}

/// Kaydı bu uygulama yapmamışsa hangi sürüm olduğu bilinmez
/// If this app did not make the registration, its version is not known
@Test func aRegistrationWithoutARecordIsAnotherVersion() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    #expect(await app.registration(FakeRegistry(.enabled)).state() == .otherVersion)
}

@Test func aFailedRegistrationIsReported() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    let registration = app.registration(
        FakeRegistry(afterRegistering: .notRegistered, failsToRegister: true))
    await #expect(
        throws: HelperRegistrationError(domain: "SMAppServiceErrorDomain", code: 1)
    ) { try await registration.register() }
    #expect(await registration.state() == .notRegistered)
}

@Test func aFailedRemovalIsReportedAndKeepsTheRecord() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    _ = try await app.registration(FakeRegistry()).register()
    let registry = FakeRegistry(.enabled, failsToUnregister: true)
    let registration = app.registration(registry)
    await #expect(
        throws: HelperRegistrationError(domain: "SMAppServiceErrorDomain", code: 2)
    ) { try await registration.unregister() }
    #expect(await registration.state() == .ready)

    // Yenisi eskisi kaldırılamadan kaydedilmez / No new one without removing the old one
    try app.update(to: "second")
    await #expect(throws: HelperRegistrationError.self) { try await registration.register() }
    #expect(!registry.calls.contains("register"))
}

@Test func copiesThatCannotHaveAHelperOfferNone() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    let registry = FakeRegistry()

    let unsigned = app.registration(nil, names: nil)
    #expect(await unsigned.state() == .unavailable(.unsigned))
    #expect(try await unsigned.register() == .unavailable(.unsigned))

    let elsewhere = app.registration(registry, applications: "/Applications/")
    #expect(try await elsewhere.register() == .unavailable(.notInApplications))

    try FileManager.default.removeItem(
        at: app.bundle.appending(path: "Contents/MacOS/SampleHelper"))
    #expect(try await app.registration(registry).register() == .unavailable(.missing))
    #expect(registry.calls.isEmpty)
}

/// Uygulamalar klasöründeki bir bağ, uygulamayı oraya taşımış sayılmaz
/// A link in the Applications folder does not count as having moved the app there
@Test func aLinkInTheApplicationsFolderDoesNotCount() async throws {
    let app = try SampleApp()
    defer { app.remove() }
    let applications = app.folder.appending(path: "Applications", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
    let link = applications.appending(path: "Sample.app")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app.bundle)
    let registration = HelperRegistration(
        bundle: link, names: app.names, registry: FakeRegistry(),
        defaults: UserDefaults(suiteName: app.suite)!,
        applications: applications.path(percentEncoded: false))
    #expect(await registration.state() == .unavailable(.notInApplications))
}
