import AdminScan
import AdminScanLink
import Dispatch
import Foundation
import ScanCore
import Synchronization

/// Yönetici taramasının neden sonuç vermediği; hiçbirinde kullanıcının kendi sonucu değişmez
/// Why an administrator scan gave no result; in none of these does the user's own result change
public enum HelperClientError: Error, Equatable, Sendable {
    /// Çalışan yardımcı başka bir sürüm; yeniden kaydedilmelidir
    /// The running helper is another version; it has to be registered again
    case otherVersion
    /// Başka bir tarama sürüyor ya da iptal edilen henüz bitmedi
    /// Another scan is running, or a cancelled one has not ended yet
    case busy
    /// Bağlantı kurulamadı, koptu, karşı tarafın imzası tutmadı ya da yardımcı yanıt vermiyor
    /// No connection, a lost one, a peer with the wrong signature, or a helper that is silent
    case connectionLost
    /// Yetki nesnesi yapılamadı / The authorization object could not be made
    case noTicket
    case answer(AdminScanError)
}

/// Yardımcıyla konuşan uygulama ucu. Kendiliğinden hiçbir şey yapmaz; her tarama yeni bir bağlantı
/// açar ve onu bitirir.
/// The app's end that talks to the helper. It does nothing by itself; every scan opens a connection
/// of its own and ends it.
public final class HelperClient: Sendable {
    struct Patience: Sendable {
        /// Yardımcının yaşadığı bu aralıkla sorulur / How often the helper is asked for a sign of life
        var interval = 15.0
        /// launchd bir işi en çok 10 saniyede bir başlatır, o yüzden daha uzun
        /// launchd starts a job at most once in 10 seconds, hence longer than that
        var limit = 45.0
    }

    private let connect: @Sendable () -> NSXPCConnection
    private let requirement: String
    private let ticket: @Sendable () -> (any ConfirmationTicket)?
    private let patience: Patience
    private let language: ConfirmationProof.Language

    /// Developer ID imzası olmayan kopyada `nil` / `nil` in a copy without a Developer ID signature
    public convenience init?() {
        guard let own = SignedIdentity(of: RunningCode()) else {
            return nil
        }
        let names = HelperNames(app: own.identifier)
        guard let requirement = own.requirement(for: names.helper) else {
            return nil
        }
        self.init(
            connect: { NSXPCConnection(machServiceName: names.helper, options: .privileged) },
            requirement: requirement, ticket: { SystemTicket() },
            language: .init(Bundle.main.preferredLocalizations.first))
    }

    init(
        connect: @escaping @Sendable () -> NSXPCConnection, requirement: String,
        ticket: @escaping @Sendable () -> (any ConfirmationTicket)?,
        patience: Patience = Patience(),
        language: ConfirmationProof.Language = .english
    ) {
        self.connect = connect
        self.requirement = requirement
        self.ticket = ticket
        self.patience = patience
        self.language = language
    }

    /// Yardımcıya okutur ve birleşmiş ağacı verir. Yardımcı bu çağrıda bir yöneticiye sorar. Görevin
    /// iptali taramayı hemen bitirir ve açık soruyu geri çeker. `progress` şimdiye kadar gelen öğe
    /// sayısını bağlantının kuyruğunda alır.
    ///
    /// Has the helper read and gives the merged tree. The helper asks an administrator in this call.
    /// Cancelling the task ends the scan at once and withdraws an open question. `progress` gets the
    /// number of items so far, on the queue of the connection.
    public func scan(
        _ request: AdminScanRequest, progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async throws(HelperClientError) -> ScanTree {
        guard let ticket = ticket() else {
            throw .noTicket
        }
        defer { ticket.end() }
        guard let proof = ConfirmationProof(form: ticket.form, language: language) else {
            throw .noTicket
        }
        let scan = ClientScan(
            request: request, proof: proof.message, patience: patience, progress: progress)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                scan.run(over: connect(), peer: requirement) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            scan.finish(.failure(.answer(.cancelled)))
        }
        let answer = try result.get()
        do throws(AdminScanError) {
            return try answer.merged { Task.isCancelled }
        } catch {
            throw .answer(error)
        }
    }
}

/// Denetimsiz `Sendable`: kurulduktan sonra bağlantı yalnızca ileti göndermek ve bitirmek için
/// kullanılır; XPC bunları her iş parçacığından alır.
/// Unchecked `Sendable`: once it is set up the connection is only used to send and to end it, which
/// XPC takes from any thread.
private struct OpenConnection: @unchecked Sendable {
    let connection: NSXPCConnection
}

/// Tek bir tarama ve bağlantısı. Sonuç bir kez verilir; ne olursa olsun bağlantı onunla biter.
/// One scan and its connection. The outcome is given once; whatever it is, the connection ends with
/// it.
private final class ClientScan: NSObject, AppCalls, Sendable {
    typealias Outcome = Result<AdminScanAnswer, HelperClientError>

    private struct State {
        var answer: AdminScanAnswer
        var open: OpenConnection?
        var outcome: Outcome?
        var deliver: (@Sendable (Outcome) -> Void)?
        var timer: (any DispatchSourceTimer)?
        /// Yanıtı gelmemiş en eski yaşam sorusu / The oldest sign of life asked for and not given
        var askedAt: DispatchTime?
    }

    private let message: Data
    private let proof: Data
    private let patience: HelperClient.Patience
    private let progress: @Sendable (Int) -> Void
    private let state: Mutex<State>

    init(
        request: AdminScanRequest, proof: Data, patience: HelperClient.Patience,
        progress: @escaping @Sendable (Int) -> Void
    ) {
        message = request.message
        self.proof = proof
        self.patience = patience
        self.progress = progress
        state = Mutex(State(answer: AdminScanAnswer(to: request)))
    }

    /// Koşul, bağlantı etkinleşmeden konur: uymayan bir yardımcının yanıtı okunmaz
    /// The requirement is set before the connection is active: no reply of a helper that does not
    /// meet it is read
    func run(
        over connection: sending NSXPCConnection, peer requirement: String,
        deliver: @escaping @Sendable (Outcome) -> Void
    ) {
        let open = OpenConnection(connection: connection)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = HelperInterfaces.helper()
        connection.exportedInterface = HelperInterfaces.app()
        connection.exportedObject = self
        // Kopan bağlantı yeniden kurulmaz: yeni bir yardımcı bu taramayı bilmez
        // A lost connection is not made again: a new helper does not know this scan
        connection.invalidationHandler = { [weak self] in self?.lose() }
        connection.interruptionHandler = { [weak self] in self?.lose() }
        connection.activate()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.setEventHandler { [weak self] in self?.checkForLife() }
        timer.schedule(deadline: .now() + patience.interval, repeating: patience.interval)
        timer.activate()
        let early = state.withLock { state -> Outcome? in
            // Tarama başlamadan iptal edilmiş olabilir / It may have been cancelled before it began
            guard state.outcome == nil else {
                return state.outcome
            }
            state.open = open
            state.timer = timer
            state.deliver = deliver
            state.askedAt = .now()
            return nil
        }
        if let early {
            timer.cancel()
            connection.invalidate()
            deliver(early)
            return
        }
        calls(open)?.version { [weak self] in self?.start($0) }
    }

    /// Yalnızca ilk çağrının etkisi vardır / Only the first call has an effect
    func finish(_ outcome: Outcome) {
        let ended = state.withLock { state -> State? in
            guard state.outcome == nil else {
                return nil
            }
            let ended = state
            state.outcome = outcome
            state.open = nil
            state.timer = nil
            state.deliver = nil
            return ended
        }
        guard let ended else {
            return
        }
        ended.timer?.cancel()
        if let open = ended.open {
            if case .failure = outcome {
                // Kopmuş bir bağlantıda etkisizdir / Has no effect on a connection that is lost
                calls(open)?.cancel()
            }
            open.connection.scheduleSendBarrierBlock { open.connection.invalidate() }
        }
        ended.deliver?(outcome)
    }

    private func lose() {
        finish(.failure(.connectionLost))
    }

    private func calls(_ open: OpenConnection) -> (any HelperCalls)? {
        open.connection.remoteObjectProxyWithErrorHandler { [weak self] _ in self?.lose() }
            as? any HelperCalls
    }

    private func start(_ version: UInt32) {
        guard version == AdminScanFormat.version else {
            finish(.failure(.otherVersion))
            return
        }
        isAlive()
        guard let open = state.withLock({ $0.open }) else {
            return
        }
        calls(open)?.start(message, proof: proof) { [weak self] reply in
            switch StartReply(rawValue: reply) {
            case .started: self?.isAlive()
            case .busy: self?.finish(.failure(.busy))
            case .otherVersion: self?.finish(.failure(.otherVersion))
            case .malformedRequest, .connectionEnded, nil: self?.lose()
            }
        }
    }

    private func isAlive() {
        state.withLock { $0.askedAt = nil }
    }

    /// Okuma uzun sürebilir ve sessizdir; yardımcının kendisi ise hep yanıt verir
    /// Reading can take long and is silent; the helper itself always answers
    private func checkForLife() {
        let (open, isSilent) = state.withLock { state in
            if let asked = state.askedAt {
                return (OpenConnection?.none, DispatchTime.now() > asked + patience.limit)
            }
            state.askedAt = .now()
            return (state.open, false)
        }
        if isSilent {
            lose()
        } else if let open {
            calls(open)?.version { [weak self] _ in self?.isAlive() }
        }
    }

    /// Dilimler sırayla gelir ve ancak işlendikten sonra yanıtlanır
    /// Chunks come in order and are answered only once they have been dealt with
    func receive(_ chunk: Data, reply: @escaping @Sendable () -> Void) {
        defer { reply() }
        let (outcome, items) = state.withLock { state -> (Outcome?, Int) in
            guard state.outcome == nil else {
                return (nil, 0)
            }
            do throws(AdminScanError) {
                let isComplete = try state.answer.add(chunk)
                return (isComplete ? .success(state.answer) : nil, state.answer.itemCount)
            } catch {
                return (.failure(.answer(error)), 0)
            }
        }
        if items > 0 {
            progress(items)
        }
        if let outcome {
            finish(outcome)
        }
    }
}
