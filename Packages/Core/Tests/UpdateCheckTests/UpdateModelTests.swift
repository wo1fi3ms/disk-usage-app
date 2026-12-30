import Foundation
import Synchronization
import Testing

@testable import UpdateCheck

/// İstekleri sayan sahte ağ; yanıtı test söyler / A stand-in network that counts the requests
private final class Network: ReleaseTransport {
    private struct State {
        var requests: [URLRequest] = []
        var answer: Result<ReleaseResponse, TransportFailure> = .success(published("v1.2.4"))
        var held: [CheckedContinuation<Void, Never>] = []
        var isHeld = false
    }

    private let state = Mutex(State())

    var requests: [URLRequest] { state.withLock { $0.requests } }

    func answers(_ answer: Result<ReleaseResponse, TransportFailure>) {
        state.withLock { $0.answer = answer }
    }

    /// Yanıtlar `answerHeld` çağrılana dek bekler / Answers wait until `answerHeld` is called
    func hold() {
        state.withLock { $0.isHeld = true }
    }

    func answerHeld() {
        let held = state.withLock {
            $0.isHeld = false
            defer { $0.held = [] }
            return $0.held
        }
        for continuation in held {
            continuation.resume()
        }
    }

    func send(
        _ request: URLRequest, limit: Int
    ) async throws(TransportFailure) -> ReleaseResponse {
        await withCheckedContinuation { continuation in
            let goOn = state.withLock {
                $0.requests.append(request)
                if $0.isHeld {
                    $0.held.append(continuation)
                }
                return !$0.isHeld
            }
            if goOn {
                continuation.resume()
            }
        }
        return try state.withLock { $0.answer }.get()
    }
}

private func published(_ tag: String) -> ReleaseResponse {
    ReleaseResponse(
        status: 200,
        body: Data(#"{"tag_name":"\#(tag)","draft":false,"prerelease":false}"#.utf8))
}

private final class Clock {
    var now = Date(timeIntervalSince1970: 1_700_000_000)
}

/// Kendi ayar alanı olan bir model; bitince alan silinir
/// A model with a preference domain of its own, removed afterwards
@MainActor
private final class Fixture {
    // Geçici klasörde bir dosya: ~/Library/Preferences'ta iz kalmaz
    // A file in the temporary folder: nothing is left in ~/Library/Preferences
    let suite = FileManager.default.temporaryDirectory
        .appending(path: "update-check-tests-\(UUID().uuidString)").path
    let defaults: UserDefaults
    let network = Network()
    let clock = Clock()
    var folders: Set<String> = []

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }

    func model(_ current: String = "1.2.3", consent: Bool? = nil) -> UpdateModel {
        let model = UpdateModel(
            repository: Repository("made-up/sample-app")!, current: AppVersion(current)!,
            defaults: defaults, transport: network, now: { [clock] in clock.now },
            isFolder: { [unowned self] in folders.contains($0) })
        if let consent {
            model.setAutomatic(consent)
        }
        return model
    }
}

private let day: TimeInterval = 86_400
private let newer = AppVersion("1.2.4")!

@MainActor @Test func nothingIsRequestedBeforeTheUserAgrees() async {
    let fixture = Fixture()
    let model = fixture.model()
    #expect(model.consent == .unasked)
    await model.checkIfDue()
    fixture.clock.now += 40 * day
    await model.checkIfDue()
    await fixture.model().checkIfDue()
    #expect(fixture.network.requests.isEmpty)
}

@MainActor @Test func nothingIsRequestedAfterTheUserDeclines() async {
    let fixture = Fixture()
    let model = fixture.model(consent: false)
    await model.checkIfDue()
    let next = fixture.model()
    #expect(next.consent == .declined)
    await next.checkIfDue()
    #expect(fixture.network.requests.isEmpty)
}

@MainActor @Test func agreeingDoesNotRequestByItself() {
    let fixture = Fixture()
    _ = fixture.model(consent: true)
    #expect(fixture.network.requests.isEmpty)
}

@MainActor @Test func aButtonChecksWithoutConsentAndDoesNotAnswerTheQuestion() async {
    let fixture = Fixture()
    let model = fixture.model()
    let result = await model.checkNow()
    #expect(result == .newer(newer))
    #expect(fixture.network.requests.count == 1)
    #expect(model.consent == .unasked)
}

@MainActor @Test func theAutomaticCheckRunsOnceADay() async {
    let fixture = Fixture()
    let model = fixture.model(consent: true)
    await model.checkIfDue()
    await model.checkIfDue()
    #expect(fixture.network.requests.count == 1)

    fixture.clock.now += day - 1
    await fixture.model().checkIfDue()
    #expect(fixture.network.requests.count == 1)

    fixture.clock.now += 1
    await fixture.model().checkIfDue()
    #expect(fixture.network.requests.count == 2)
}

@MainActor @Test func aCheckByHandCountsForTheDay() async {
    let fixture = Fixture()
    let model = fixture.model(consent: true)
    await model.checkNow()
    await model.checkIfDue()
    #expect(fixture.network.requests.count == 1)
}

@MainActor @Test func aFailedCheckCountsForTheDayButIsNotShownAsTheLastOne() async {
    let fixture = Fixture()
    fixture.network.answers(.failure(.unreachable))
    let model = fixture.model(consent: true)
    await model.checkIfDue()
    await model.checkIfDue()
    #expect(fixture.network.requests.count == 1)
    #expect(model.lastCheck == nil)
    #expect(model.shownResult == nil)
}

@MainActor @Test(arguments: [-day, -365 * day])
func aClockSetBackDoesNotStopTheCheck(back: TimeInterval) async {
    let fixture = Fixture()
    let model = fixture.model(consent: true)
    await model.checkIfDue()
    fixture.clock.now += back
    await model.checkIfDue()
    #expect(fixture.network.requests.count == 2)
    await model.checkIfDue()
    #expect(fixture.network.requests.count == 2)
}

@MainActor @Test func aClockSetBackALittleDoesNotCheckAgain() async {
    let fixture = Fixture()
    let model = fixture.model(consent: true)
    await model.checkIfDue()
    fixture.clock.now -= 3600
    await model.checkIfDue()
    #expect(fixture.network.requests.count == 1)
}

@MainActor @Test func checksAtTheSameTimeAreOneRequest() async {
    let fixture = Fixture()
    fixture.network.hold()
    let model = fixture.model(consent: true)
    async let automatic: Void = model.checkIfDue()
    while fixture.network.requests.isEmpty {
        await Task.yield()
    }
    async let first = model.checkNow()
    async let second = model.checkNow()
    while !model.isCheckingByHand {
        await Task.yield()
    }
    fixture.network.answerHeld()
    _ = await automatic
    let results = await [first, second]
    #expect(results == [.newer(newer), .newer(newer)])
    #expect(fixture.network.requests.count == 1)
    #expect(!model.isCheckingByHand)
}

/// Süren kendiliğinden denetime katılan elle denetimin sonucu ekranda kalır
/// The outcome of a check by hand that joins an automatic one stays on screen
@MainActor
@Test(arguments: [
    (ReleaseResponse(status: 404), UpdateResult.noRelease),
    (published("v1.2.3"), .upToDate),
])
func aCheckByHandThatJoinsAnAutomaticOneKeepsItsOutcome(
    answer: ReleaseResponse, expected: UpdateResult
) async {
    let fixture = Fixture()
    fixture.network.answers(.success(answer))
    fixture.network.hold()
    let model = fixture.model(consent: true)
    async let automatic: Void = model.checkIfDue()
    while fixture.network.requests.isEmpty {
        await Task.yield()
    }
    async let byHand = model.checkNow()
    while !model.isCheckingByHand {
        await Task.yield()
    }
    fixture.network.answerHeld()
    _ = await automatic
    #expect(await byHand == expected)
    #expect(model.shownResult == expected)
    #expect(fixture.network.requests.count == 1)
}

@MainActor
@Test(arguments: [
    (Result<ReleaseResponse, TransportFailure>.failure(.unreachable), UpdateResult.offline),
    (.failure(.tooLarge), .unexpected),
    (.success(ReleaseResponse(status: 404)), .noRelease),
    (.success(ReleaseResponse(status: 403)), .rateLimited),
    (.success(ReleaseResponse(status: 429)), .rateLimited),
    (.success(published("v1.2.3")), .upToDate),
    (.success(published("v1.0.0")), .upToDate),
    (.success(published("latest")), .unexpected),
])
func aCheckByHandAlwaysTellsItsResult(
    answer: Result<ReleaseResponse, TransportFailure>, expected: UpdateResult
) async {
    let fixture = Fixture()
    fixture.network.answers(answer)
    let model = fixture.model()
    let result = await model.checkNow()
    #expect(result == expected)
    #expect(model.shownResult == expected)
    #expect(model.noticeVersion == nil)
    #expect((model.lastCheck != nil) == expected.isAnswer)
}

@MainActor @Test func theAutomaticCheckSaysNoError() async {
    let fixture = Fixture()
    for answer in [
        Result<ReleaseResponse, TransportFailure>.failure(.unreachable),
        .success(ReleaseResponse(status: 500)), .success(ReleaseResponse(status: 403)),
    ] {
        fixture.network.answers(answer)
        fixture.clock.now += day
        let model = fixture.model(consent: true)
        await model.checkIfDue()
        #expect(model.shownResult == nil)
        #expect(model.noticeVersion == nil)
    }
}

@MainActor @Test func aFoundVersionStaysAfterARestart() async {
    let fixture = Fixture()
    await fixture.model(consent: true).checkIfDue()
    let next = fixture.model()
    #expect(next.noticeVersion == newer)
    #expect(next.shownResult == .newer(newer))
    #expect(next.lastCheck == fixture.clock.now)
    #expect(fixture.network.requests.count == 1)
    // Güncellendikten sonra gösterilmez / Not shown once updated
    #expect(fixture.model("1.2.4").noticeVersion == nil)
    #expect(fixture.model("1.3.0").noticeVersion == nil)
}

@MainActor @Test func aFailureKeepsWhatIsKnownAndAnAnswerReplacesIt() async {
    let fixture = Fixture()
    let model = fixture.model(consent: true)
    await model.checkIfDue()

    fixture.network.answers(.failure(.unreachable))
    fixture.clock.now += day
    await model.checkIfDue()
    #expect(model.noticeVersion == newer)

    fixture.network.answers(.success(published("v1.2.3")))
    fixture.clock.now += day
    await model.checkIfDue()
    #expect(model.noticeVersion == nil)
    #expect(fixture.model().noticeVersion == nil)
}

@MainActor @Test func anAutomaticAnswerReplacesAnOlderErrorByHand() async {
    let fixture = Fixture()
    fixture.network.answers(.failure(.unreachable))
    let model = fixture.model(consent: true)
    await model.checkNow()
    #expect(model.shownResult == .offline)

    fixture.network.answers(.success(published("v1.2.4")))
    fixture.clock.now += day
    await model.checkIfDue()
    #expect(model.shownResult == .newer(newer))
}

@MainActor @Test func aDismissedVersionStaysDismissedUntilANewerOne() async {
    let fixture = Fixture()
    let model = fixture.model(consent: true)
    await model.checkIfDue()
    model.dismissNotice()
    #expect(model.noticeVersion == nil)
    // Ayarlar onu yine gösterir / Settings still shows it
    #expect(model.shownResult == .newer(newer))
    #expect(fixture.model().noticeVersion == nil)

    fixture.clock.now += day
    await model.checkIfDue()
    #expect(model.noticeVersion == nil)

    fixture.network.answers(.success(published("v1.3.0")))
    fixture.clock.now += day
    await model.checkIfDue()
    #expect(model.noticeVersion == AppVersion("1.3.0"))
}

@MainActor @Test func aStoredVersionThatIsNotOneIsIgnored() {
    let fixture = Fixture()
    fixture.defaults.set("9.0.0; rm -rf", forKey: UpdateModel.Keys.found)
    fixture.defaults.set("yes please", forKey: UpdateModel.Keys.consent)
    fixture.defaults.set("yesterday", forKey: UpdateModel.Keys.check)
    let model = fixture.model()
    #expect(model.noticeVersion == nil)
    #expect(model.consent == .unasked)
    #expect(model.lastCheck == nil)
}

@MainActor @Test(arguments: ["/opt/homebrew", "/usr/local"])
func theCaskIsSeenInTheCaskroom(prefix: String) async {
    let fixture = Fixture()
    #expect(!fixture.model().isCaskInstalled)
    fixture.folders = ["\(prefix)/Caskroom/sample-app"]
    let model = fixture.model()
    #expect(model.isCaskInstalled)
}

@MainActor @Test func anotherCaskDoesNotCount() async {
    let fixture = Fixture()
    fixture.folders = [
        "/opt/homebrew/Caskroom/other", "/opt/homebrew/Cellar/sample-app",
        "/Caskroom/sample-app",
    ]
    #expect(!fixture.model().isCaskInstalled)
}

/// Cask sonradan kurulup kaldırılabilir; her yanıtta yeniden bakılır
/// The cask can be installed or removed later; it is looked at again with every answer
@MainActor @Test func theCaskroomIsLookedAtAgainAfterACheck() async {
    let fixture = Fixture()
    let model = fixture.model()
    fixture.folders = ["/opt/homebrew/Caskroom/sample-app"]
    await model.checkNow()
    #expect(model.isCaskInstalled)
}

@Test func aFolderOnDiskIsToldFromAFileAndNothing() {
    #expect(UpdateModel.isFolderOnDisk("/usr/share"))
    #expect(!UpdateModel.isFolderOnDisk("/usr/bin/true"))
    #expect(!UpdateModel.isFolderOnDisk("/no/such/folder"))
}
