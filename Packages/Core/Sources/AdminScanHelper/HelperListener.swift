import AdminScanLink
import Dispatch
import Foundation
import Synchronization

/// Yardımcının XPC ucu: bağlantıları kabul eder ve iş kalmayınca süreci bitirtir.
/// The XPC end of the helper: accepts connections and has the process end when nothing is left.
final class HelperListener: NSObject, NSXPCListenerDelegate, Sendable {
    private let service: HelperService
    /// Tarama olmadan geçen bu süreden sonra süreç biter; açık bağlantı onu tutmaz. launchd bir işin
    /// bir süre daha kalmasını bekler, bir sonraki istekte yeniden başlatır.
    /// The process ends after this time without a scan; an open connection does not keep it. launchd
    /// expects a job to linger for a while, and starts it again on the next request.
    private let idleSeconds: Double
    private let end: @Sendable () -> Void
    private let timer: any DispatchSourceTimer
    private let idleSince = Mutex(DispatchTime.now())

    init(
        service: HelperService, idleSeconds: Double = 15, end: @escaping @Sendable () -> Void
    ) {
        self.service = service
        self.idleSeconds = idleSeconds
        self.end = end
        timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    }

    /// Koşul, dinleyici etkinleşmeden konur: uymayan taraf temsilciye hiç ulaşmaz
    /// (`NSXPCConnection.h`, `setConnectionCodeSigningRequirement`).
    /// The requirement is set before the listener is active: a peer that does not meet it never
    /// reaches the delegate (`NSXPCConnection.h`, `setConnectionCodeSigningRequirement`).
    func start(on listener: NSXPCListener, peer requirement: String) {
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = self
        listener.activate()
        // Kimse bağlanmasa ya da bağlanan reddedilse de süreç kalmaz
        // The process does not stay when nobody connects or whoever does is refused
        idleSince.withLock { $0 = .now() }
        timer.setEventHandler { [weak self] in self?.endIfIdle() }
        timer.schedule(deadline: .now(), repeating: idleSeconds / 15)
        timer.activate()
    }

    private func endIfIdle() {
        let isOver = idleSince.withLock { since in
            if service.isWorking {
                since = .now()
            }
            return DispatchTime.now() >= since + idleSeconds
        }
        if isOver {
            timer.cancel()
            end()
        }
    }

    func listener(
        _ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection
    ) -> Bool {
        let calls = ServedConnection(service.connection(to: AppEnd(connection: connection)))
        connection.exportedInterface = HelperInterfaces.helper()
        connection.exportedObject = calls
        connection.remoteObjectInterface = HelperInterfaces.app()
        connection.invalidationHandler = { calls.connection.invalidate() }
        connection.interruptionHandler = { [weak connection] in
            calls.connection.invalidate()
            connection?.invalidate()
        }
        connection.activate()
        return true
    }
}

/// Bir bağlantının açtığı çağrılar / The calls that one connection offers
private final class ServedConnection: NSObject, HelperCalls, Sendable {
    let connection: HelperConnection

    init(_ connection: HelperConnection) {
        self.connection = connection
    }

    func version(reply: @escaping @Sendable (UInt32) -> Void) {
        reply(HelperService.version)
    }

    func start(_ request: Data, proof: Data, reply: @escaping @Sendable (UInt8) -> Void) {
        reply(connection.start(request, proof: proof).rawValue)
    }

    func cancel() {
        connection.cancel()
    }
}

/// Bağlantının uygulama ucu. Bağlantı zayıf tutulur: nesneleri de o tutar. Denetimsiz `Sendable`:
/// bağlantı burada değişmez, yalnızca ileti göndermek ve bitirmek için kullanılır; XPC bunları her
/// iş parçacığından alır.
/// The app's end of the connection. It is held weakly: the connection holds the objects, too.
/// Unchecked `Sendable`: the connection is not changed here, only used to send and to end it, which
/// XPC takes from any thread.
private final class AppEnd: AnswerReceiver, @unchecked Sendable {
    private weak let connection: NSXPCConnection?

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    func receive(_ chunk: Data, done: @escaping @Sendable () -> Void) {
        let proxy = connection?.remoteObjectProxyWithErrorHandler { [weak connection] _ in
            connection?.invalidate()
        }
        (proxy as? any AppCalls)?.receive(chunk, reply: done)
    }

    func didGiveUp() {
        connection?.invalidate()
    }
}
