import Dispatch
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import AdminScan
@testable import AdminScanClient
@testable import AdminScanHelper
@testable import AdminScanLink
@testable import ScanCore

// Bu dosyadaki dinleyiciler adsızdır: hiçbir Mach hizmeti açılmaz ve hiçbir iş kaydedilmez.
// The listeners in this file are anonymous: no Mach service is opened and no job is registered.

/// Testlerin sürecinin kendi kimliği; iki uç da bu süreçtir
/// The identity of the process of the tests; both ends are this process
private let ownRequirement = "identifier \"\(RunningCode().identifier ?? "")\""
private let otherRequirement = "identifier \"org.example.other\""

private struct Endpoint: @unchecked Sendable {
    let endpoint: NSXPCListenerEndpoint

    func connection() -> NSXPCConnection { NSXPCConnection(listenerEndpoint: endpoint) }
}

/// Gerçek yardımcı ucu, adsız bir dinleyicide / The real end of the helper, on an anonymous listener
private final class LiveHelper: Sendable {
    nonisolated(unsafe) let listener = NSXPCListener.anonymous()
    let endpoint: Endpoint
    let ended = Counter()
    private let served: HelperListener

    init(
        check: any AdministratorCheck = FakeCheck(), system helper: HelperSystem = system(),
        idleSeconds: Double = 60, peer requirement: String = ownRequirement
    ) {
        let ended = ended
        served = HelperListener(
            service: HelperService(check: check, system: helper), idleSeconds: idleSeconds,
            end: { ended.add() })
        served.start(on: listener, peer: requirement)
        endpoint = Endpoint(endpoint: listener.endpoint)
    }

    deinit {
        listener.invalidate()
    }
}

private final class Counter: Sendable {
    private let count = Atomic<Int>(0)
    var value: Int { count.load(ordering: .sequentiallyConsistent) }
    func add() { count.wrappingAdd(1, ordering: .sequentiallyConsistent) }
}

/// Yanlış davranabilen bir yardımcı / A helper that can misbehave
private final class StandInHelper: NSObject, NSXPCListenerDelegate, HelperCalls, Sendable {
    enum Step { case version, start, receive }
    enum Behaviour {
        case answers
        case isSilent
        case hangsUp
    }

    nonisolated(unsafe) let listener = NSXPCListener.anonymous()
    let calls = Mutex<[String]>([])
    private let version: UInt32
    private let reply: UInt8
    private let chunks: [Data]
    private let behaviour: @Sendable (Step) -> Behaviour

    init(
        version: UInt32 = AdminScanFormat.version, reply: UInt8 = StartReply.started.rawValue,
        chunks: [Data] = [], behaviour: @escaping @Sendable (Step) -> Behaviour = { _ in .answers }
    ) {
        self.version = version
        self.reply = reply
        self.chunks = chunks
        self.behaviour = behaviour
        super.init()
        listener.delegate = self
        listener.activate()
    }

    func listener(
        _ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection
    ) -> Bool {
        connection.exportedInterface = HelperInterfaces.helper()
        connection.exportedObject = self
        connection.remoteObjectInterface = HelperInterfaces.app()
        connection.activate()
        return true
    }

    var endpoint: Endpoint { Endpoint(endpoint: listener.endpoint) }

    private func act(_ step: Step, _ answer: () -> Void) {
        switch behaviour(step) {
        case .answers: answer()
        case .isSilent: break
        case .hangsUp: NSXPCConnection.current()?.invalidate()
        }
    }

    func version(reply: @escaping @Sendable (UInt32) -> Void) {
        calls.withLock { $0.append("version") }
        act(.version) { reply(version) }
    }

    func start(_ request: Data, proof: Data, reply: @escaping @Sendable (UInt8) -> Void) {
        calls.withLock { $0.append("start") }
        let app = NSXPCConnection.current()?.remoteObjectProxy as? any AppCalls
        act(.start) { reply(self.reply) }
        for chunk in chunks {
            app?.receive(chunk) {}
        }
        if behaviour(.receive) == .hangsUp {
            let connection = NSXPCConnection.current()
            connection?.scheduleSendBarrierBlock { connection?.invalidate() }
        }
    }

    func cancel() {
        calls.withLock { $0.append("cancel") }
    }
}

private struct FakeTicket: ConfirmationTicket {
    var form = Data(count: ConfirmationProof.formSize)
    let ended: Counter

    func end() { ended.add() }
}

private func client(
    _ endpoint: Endpoint, requirement: String = ownRequirement, ended: Counter = Counter(),
    patience: HelperClient.Patience = .init(interval: 0.1, limit: 20)
) -> HelperClient {
    HelperClient(
        connect: { endpoint.connection() }, requirement: requirement,
        ticket: { FakeTicket(ended: ended) }, patience: patience)
}

private func outcome(
    _ client: HelperClient, _ request: AdminScanRequest
) async -> Result<ScanTree, HelperClientError> {
    do throws(HelperClientError) {
        return .success(try await client.scan(request))
    } catch {
        return .failure(error)
    }
}

private func failure(
    _ client: HelperClient, _ request: AdminScanRequest
) async -> HelperClientError? {
    guard case .failure(let error) = await outcome(client, request) else {
        return nil
    }
    return error
}

/// Onayı, bırakılana ya da geri çekilene kadar bekletir
/// Holds the confirmation until it is let go or withdrawn
private final class HeldCheck: AdministratorCheck {
    let asked = Counter()
    let withdrawn = Counter()
    private let mayGoOn = Atomic<Bool>(false)

    func letGo() { mayGoOn.store(true, ordering: .sequentiallyConsistent) }

    func isConfirmed(
        _ proof: Data, for request: Data, isWithdrawn: @escaping @Sendable () -> Bool
    ) -> Bool {
        asked.add()
        while !mayGoOn.load(ordering: .sequentiallyConsistent) {
            if isWithdrawn() {
                withdrawn.add()
                return false
            }
            usleep(2_000)
        }
        return true
    }
}

private func soon(_ condition: @Sendable () -> Bool) async -> Bool {
    for _ in 0..<1_000 {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

// MARK: Bütün yol / The whole way

@Test func aScanGoesThroughTheConnection() async throws {
    let (fixture, own, request) = try closedFolder(files: 300)
    defer { fixture.remove() }
    let check = FakeCheck()
    let helper = LiveHelper(check: check, system: system { $0.chunkSize = 2_000 })
    let ended = Counter()
    let counts = Mutex<[Int]>([])

    let tree = try await client(helper.endpoint, ended: ended).scan(request) { items in
        counts.withLock { $0.append(items) }
    }

    #expect(tree.nodeCount == own.nodeCount + 300)
    #expect(Snapshot(tree) == Snapshot(try merged(own, system: system())))
    #expect(check.confirmedRequests == [request.message])
    #expect(check.proofs == [Data(count: ConfirmationProof.formSize) + [0]])
    #expect(ended.value == 1)
    let seen = counts.withLock { $0 }
    #expect(seen.count > 3 && seen == seen.sorted() && seen.last! >= 300)
}

@Test func everyScanAsksAgain() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = FakeCheck()
    let helper = LiveHelper(check: check)
    let ended = Counter()
    let client = client(helper.endpoint, ended: ended)
    for scan in 1...3 {
        _ = try await client.scan(request)
        #expect(check.proofs.count == scan)
        #expect(ended.value == scan)
    }
}

@Test func aNoReachesTheApp() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let helper = LiveHelper(check: FakeCheck { false })
    #expect(await failure(client(helper.endpoint), request) == .answer(.notAuthorized))
}

@Test func withoutATicketNothingIsCalled() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let connected = Counter()
    let helper = LiveHelper()
    let endpoint = helper.endpoint
    for ticket in [nil, FakeTicket(form: Data(count: 5), ended: Counter())] {
        let client = HelperClient(
            connect: {
                connected.add()
                return endpoint.connection()
            }, requirement: ownRequirement, ticket: { ticket })
        #expect(await failure(client, request) == .noTicket)
    }
    #expect(connected.value == 0)
}

// MARK: Karşı tarafın kimliği / The identity of the peer

/// Yanlış kimlik ve Developer ID'si olmayan imza, iki yönde de
/// A wrong identity and a signature without a Developer ID, in both directions
@Test(arguments: [
    otherRequirement,
    SignedIdentity.requirement(identifier: RunningCode().identifier ?? "", team: "A1B2C3D4E5")
        ?? "",
])
func aPeerThatDoesNotMeetTheRequirementIsRefused(requirement: String) async throws {
    try #require(!requirement.isEmpty)
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = FakeCheck()
    // Yardımcı uygulamayı reddeder / The helper refuses the app
    let strict = LiveHelper(check: check, peer: requirement)
    #expect(await failure(client(strict.endpoint), request) == .connectionLost)
    // Uygulama yardımcıyı reddeder / The app refuses the helper
    let helper = LiveHelper(check: check)
    #expect(
        await failure(client(helper.endpoint, requirement: requirement), request)
            == .connectionLost)
    #expect(check.proofs.isEmpty)
}

// MARK: Tek tarama ve iptal / One scan and cancelling

@Test func anotherAppIsToldThatTheHelperIsBusy() async throws {
    let (fixture, own, request) = try closedFolder()
    defer { fixture.remove() }
    let check = HeldCheck()
    let helper = LiveHelper(check: check)
    let endpoint = helper.endpoint
    let first = Task { await outcome(client(endpoint), request) }
    #expect(await soon { check.asked.value == 1 })

    #expect(await failure(client(endpoint), request) == .busy)

    check.letGo()
    #expect(try await first.value.get().nodeCount == own.nodeCount + 50)
}

@Test func cancellingWithdrawsTheQuestionAndFreesTheHelper() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = HeldCheck()
    let helper = LiveHelper(check: check)
    let (endpoint, ended) = (helper.endpoint, Counter())
    let scan = Task { await outcome(client(endpoint, ended: ended), request) }
    #expect(await soon { check.asked.value == 1 })

    scan.cancel()

    guard case .failure(.answer(.cancelled)) = await scan.value else {
        Issue.record("the scan was not cancelled")
        return
    }
    #expect(ended.value == 1)
    #expect(await soon { check.withdrawn.value == 1 })
    check.letGo()
    #expect(
        await soonSucceeds { (try? await client(endpoint).scan(request)) != nil })
}

private func soonSucceeds(_ attempt: () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await attempt() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@Test func aScanCancelledBeforeItStartsNeverReachesTheHelper() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let helper = StandInHelper()
    let endpoint = helper.endpoint
    let scan = Task {
        while !Task.isCancelled {
            await Task.yield()
        }
        return await outcome(client(endpoint), request)
    }
    scan.cancel()
    guard case .failure(.answer(.cancelled)) = await scan.value else {
        Issue.record("the scan was not cancelled")
        return
    }
    #expect(helper.calls.withLock { $0 }.contains("start") == false)
}

// MARK: Giden taraflar / Sides that go away

@Test func anAppThatGoesAwayWithdrawsTheQuestion() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = HeldCheck()
    let helper = LiveHelper(check: check, idleSeconds: 0.5)
    let app = RawApp(helper.endpoint)
    app.helper?.start(request.message, proof: Data()) { _ in }
    #expect(await soon { check.asked.value == 1 })

    app.connection.invalidate()

    #expect(await soon { check.withdrawn.value == 1 })
    #expect(await soon { helper.ended.value == 1 })
}

@Test func anAppThatGoesAwayInTheMiddleStopsTheReading() async throws {
    let (fixture, _, request) = try closedFolder(files: 500)
    defer { fixture.remove() }
    let helper = LiveHelper(
        system: system {
            $0.chunkSize = 1_000
            $0.chunksInFlight = 1
        }, idleSeconds: 0.5)
    let received = Counter()
    let app = RawApp(helper.endpoint) { connection, reply in
        received.add()
        if received.value == 3 {
            connection?.invalidate()
        } else {
            reply()
        }
    }
    app.helper?.start(request.message, proof: Data()) { _ in }

    #expect(await soon { helper.ended.value == 1 })
    #expect(received.value == 3)
    #expect(try fixture.openDescriptorCount() == 0)
}

/// Dilimleri karşılamayan uygulama: yardımcı bırakır ve bağlantıyı keser
/// An app that does not acknowledge chunks: the helper gives up and ends the connection
@Test func anAppThatDoesNotAcknowledgeLosesTheConnection() async throws {
    let (fixture, _, request) = try closedFolder(files: 500)
    defer { fixture.remove() }
    let helper = LiveHelper(
        system: system {
            $0.chunkSize = 1_000
            $0.patienceInSeconds = 1
        }, idleSeconds: 0.5)
    let app = RawApp(helper.endpoint) { _, _ in }
    app.helper?.start(request.message, proof: Data()) { _ in }

    #expect(await soon { app.lost.value > 0 })
    #expect(await soon { helper.ended.value == 1 })
}

@Test(arguments: [0, 1, 2])
func aHelperThatGoesAwayEndsTheScan(at step: Int) async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let first = Array(answerChunks(to: request, system: system { $0.chunkSize = 1_000 }).prefix(1))
    let steps: [StandInHelper.Step] = [.version, .start, .receive]
    let helper = StandInHelper(chunks: first) { $0 == steps[step] ? .hangsUp : .answers }
    let ended = Counter()
    #expect(await failure(client(helper.endpoint, ended: ended), request) == .connectionLost)
    #expect(ended.value == 1)
}

@Test(arguments: [0, 1])
func aSilentHelperIsNotWaitedForForEver(at step: Int) async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let isSilent = Atomic<Bool>(step == 0)
    let helper = StandInHelper { step in
        if step == .start {
            isSilent.store(true, ordering: .sequentiallyConsistent)
        }
        return isSilent.load(ordering: .sequentiallyConsistent) ? .isSilent : .answers
    }
    let client = client(helper.endpoint, patience: .init(interval: 0.1, limit: 0.5))
    #expect(await failure(client, request) == .connectionLost)
}

/// Uzun süren sessiz bir tarama ise kopmuş sayılmaz
/// A scan that is quiet for long does not count as lost, though
@Test func aQuietHelperThatIsAliveIsWaitedFor() async throws {
    let (fixture, own, request) = try closedFolder()
    defer { fixture.remove() }
    let check = HeldCheck()
    let helper = LiveHelper(check: check, idleSeconds: 0.3)
    let endpoint = helper.endpoint
    let scan = Task {
        await outcome(
            client(endpoint, patience: .init(interval: 0.1, limit: 4)), request)
    }
    #expect(await soon { check.asked.value == 1 })
    // Sınırdan uzun; sınır, yüklü bir Mac'te geciken yanıta da yeter
    // Longer than the limit, which leaves room for a late reply on a busy Mac
    try await Task.sleep(for: .seconds(6))
    // Soru açıkken süreç de bitmez / Nor does the process end while the question is open
    #expect(helper.ended.value == 0)
    check.letGo()
    #expect(try await scan.value.get().nodeCount == own.nodeCount + 50)
}

// MARK: Başka sürüm ve bozuk ileti / Another version and malformed messages

@Test func aHelperOfAnotherVersionIsNotStarted() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let other = StandInHelper(version: AdminScanFormat.version + 1)
    #expect(await failure(client(other.endpoint), request) == .otherVersion)
    #expect(!other.calls.withLock { $0 }.contains("start"))
    let late = StandInHelper(reply: StartReply.otherVersion.rawValue)
    #expect(await failure(client(late.endpoint), request) == .otherVersion)
}

@Test(arguments: [StartReply.malformedRequest.rawValue, StartReply.connectionEnded.rawValue, 200])
func anUnexpectedReplyEndsTheScan(reply: UInt8) async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let helper = StandInHelper(reply: reply)
    #expect(await failure(client(helper.endpoint), request) == .connectionLost)
}

@Test func aMalformedOrOversizedChunkEndsTheScan() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    for chunk in [
        Data([1, 2, 3]), Data(),
        filledChunk(scan: request.scan, over: AdminScanFormat.maximumChunkSize),
    ] {
        let helper = StandInHelper(chunks: [chunk])
        #expect(await failure(client(helper.endpoint), request) == .answer(.malformedAnswer))
    }
}

/// Uygulamanın denetimsiz hâli: istediğini gönderir
/// The app without its checks: it sends what it likes
private final class RawApp: NSObject, AppCalls, @unchecked Sendable {
    typealias Receive = @Sendable (NSXPCConnection?, @escaping @Sendable () -> Void) -> Void

    let connection: NSXPCConnection
    let lost = Counter()
    private let didReceive: Receive

    init(
        _ endpoint: Endpoint, interface: NSXPCInterface = HelperInterfaces.helper(),
        didReceive: @escaping Receive = { _, reply in reply() }
    ) {
        connection = endpoint.connection()
        self.didReceive = didReceive
        super.init()
        connection.remoteObjectInterface = interface
        connection.exportedInterface = HelperInterfaces.app()
        connection.exportedObject = self
        let lost = lost
        connection.invalidationHandler = { lost.add() }
        connection.interruptionHandler = { lost.add() }
        connection.activate()
    }

    deinit {
        connection.invalidate()
    }

    var proxy: Any {
        let lost = lost
        return connection.remoteObjectProxyWithErrorHandler { _ in lost.add() }
    }
    var helper: (any HelperCalls)? { proxy as? any HelperCalls }

    func receive(_ chunk: Data, reply: @escaping @Sendable () -> Void) {
        didReceive(connection, reply)
    }
}

@Test func anOversizedRequestOrProofIsRefused() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let check = FakeCheck()
    let helper = LiveHelper(check: check)
    let app = RawApp(helper.endpoint)
    let oversized = Data(count: AdminScanFormat.maximumRequestSize + 1)
    for (message, proof) in [
        (oversized, Data()), (Data(), Data()), (request.message.dropLast(), Data()),
        (request.message, Data(count: HelperService.maximumProofSize + 1)),
    ] {
        let reply = await withCheckedContinuation { continuation in
            app.helper?.start(Data(message), proof: proof) { continuation.resume(returning: $0) }
        }
        #expect(reply == StartReply.malformedRequest.rawValue)
    }
    #expect(check.proofs.isEmpty)
}

/// Aynı adlı çağrı, başka sınıflarla / The call of the same name, with other classes
@objc private protocol OtherCalls {
    func start(_ request: NSArray, proof: NSString, reply: @escaping @Sendable (UInt8) -> Void)
}

@Test func argumentsOfOtherClassesAreRefused() async throws {
    let check = FakeCheck()
    let helper = LiveHelper(check: check)
    let app = RawApp(helper.endpoint, interface: NSXPCInterface(with: OtherCalls.self))
    let replied = Counter()
    (app.proxy as? any OtherCalls)?.start([["a": 1]], proof: "proof") { _ in replied.add() }
    #expect(await soon { app.lost.value > 0 })
    #expect(replied.value == 0)
    #expect(check.proofs.isEmpty)
}

// MARK: Boşta kalınca bitme / Ending when idle

@Test func anUnusedHelperEnds() async {
    let helper = LiveHelper(idleSeconds: 0.3)
    #expect(await soon { helper.ended.value == 1 })
}

/// Açık duran ama tarama istemeyen bir bağlantı süreci tutmaz
/// A connection that stays open without asking for a scan does not keep the process
@Test func anOpenConnectionDoesNotKeepTheHelper() async {
    let helper = LiveHelper(idleSeconds: 0.5)
    let app = RawApp(helper.endpoint)
    let answers = Counter()
    for _ in 0..<5 {
        app.helper?.version { _ in answers.add() }
    }
    #expect(await soon { answers.value == 5 })
    #expect(await soon { helper.ended.value == 1 })
}

@Test func theHelperEndsSomeTimeAfterTheLastScan() async throws {
    let (fixture, _, request) = try closedFolder()
    defer { fixture.remove() }
    let helper = LiveHelper(idleSeconds: 0.6)
    _ = try await client(helper.endpoint).scan(request)
    #expect(helper.ended.value == 0)
    #expect(await soon { helper.ended.value == 1 })
}
