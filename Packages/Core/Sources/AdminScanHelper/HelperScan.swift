import AdminScan
import Darwin
import Dispatch
import Foundation
import ScanCore
import Synchronization
import VolumeInfo

/// Yardımcıdaki tek bir tarama. Klasörler sırayla okunur; her biri okunup gönderildikten sonra
/// bırakılır, böylece bellekte en çok bir klasörün ağacı ve yoldaki birkaç dilim durur.
///
/// One scan in the helper. The folders are read one after another and each is let go once it has
/// been sent, so memory holds the tree of one folder and the few chunks on their way.
final class HelperScan: Sendable {
    /// İptal edildi ya da karşı taraf gitti; gönderecek kimse yok
    /// Cancelled, or the other side has gone; there is no one to send to
    private struct Stopped: Error {}

    private struct State {
        var isStopped = false
        var opening: FolderOpening?
        var reading: FolderReading?
    }

    private let request: ParsedRequest
    private let message: Data
    private let proof: Data
    private let check: any AdministratorCheck
    private let system: HelperSystem
    private let receiver: any AnswerReceiver
    private let state = Mutex(State())
    /// Gönderilebilecek dilimler. 0'dan başlayıp artırılır: libdispatch, başlangıç değerinin altında
    /// bırakılan semaforda süreci durdurur.
    /// The chunks that may be sent. Starts at 0 and is raised: libdispatch ends the process when a
    /// semaphore is let go below its initial value.
    private let window = DispatchSemaphore(value: 0)
    private let left = DispatchSemaphore(value: 0)

    init(
        request: ParsedRequest, message: Data, proof: Data, check: any AdministratorCheck,
        system: HelperSystem,
        receiver: any AnswerReceiver
    ) {
        self.request = request
        self.message = message
        self.proof = proof
        self.check = check
        self.system = system
        self.receiver = receiver
        for _ in 0..<system.chunksInFlight {
            window.signal()
        }
    }

    func cancel() {
        let (opening, reading) = state.withLock { state in
            state.isStopped = true
            return (state.opening, state.reading)
        }
        opening?.giveUp()
        reading?.cancel()
        window.signal()
    }

    func didLeave() {
        left.signal()
    }

    /// Testler için: taramanın iş parçacığı çıkana kadar bekler
    /// For tests: waits until the thread of the scan has left
    func waitUntilLeft(seconds: Int) -> Bool {
        defer { left.signal() }
        return left.wait(timeout: .now() + .seconds(seconds)) == .success
    }

    func run() {
        var answer = AnswerChunks(scan: request.scan, limit: system.chunkSize)
        do {
            let (ending, code) = try read(into: &answer)
            try answer.end(ending, code: code, send: send)
        } catch {
            // Yalnızca `Stopped`: iptal eden bilir, yanıt vermeyene `send` söylemiştir
            // Only `Stopped`: whoever cancelled knows, and `send` has told a side that is silent
        }
    }

    private func read(
        into answer: inout AnswerChunks
    ) throws -> (AnswerEnding, code: Int32) {
        // Onaydan önce: okunamayacaksa kullanıcıya boşuna sorulmaz
        // Before the confirmation: the user is not asked in vain if nothing can be read
        guard system.rulesAreInEffect() else {
            return (.notPrepared, 0)
        }
        guard !system.scanner.stuckWorkers.isOverLimit else {
            return (.failed, EBUSY)
        }
        // İptal edilmiş bir tarama için pencere açılmaz / No dialog for a cancelled scan
        try checkStop()
        let isConfirmed = check.isConfirmed(proof, for: message) { [self] in isStopped }
        guard isConfirmed else {
            return (.notAuthorized, 0)
        }
        var remaining = system.answerSize
        var devices: Set<Int32> = []
        for (index, folder) in request.folders.enumerated() {
            try checkStop()
            let index = UInt32(index)
            do {
                switch try open(folder) {
                case .failed(let code): return (.failed, code)
                case .refused(let outcome):
                    try answer.add(folder: index, outcome: outcome, send: send)
                case .opened(let descriptor):
                    guard let tree = try tree(of: descriptor, limit: remaining),
                        devices.union(tree.devices).count <= FolderReadings.maximumDevices
                    else {
                        try answer.add(folder: index, outcome: .leftOut, send: send)
                        continue
                    }
                    devices.formUnion(tree.devices)
                    remaining -= try answer.add(folder: index, tree: tree, send: send)
                }
            } catch let error as ScanError {
                switch error {
                case .systemFailure(let code): return (.failed, code)
                case .downloadPolicyNotInEffect: return (.notPrepared, 0)
                // Yanıt vermeyen çok sayıda sistem çağrısı / Many system calls that do not answer
                case .tooManyStuckWorkers: return (.failed, EBUSY)
                default: return (.failed, 0)
                }
            }
        }
        return (.complete, 0)
    }

    /// İptal, açılmayı bekleyen taramayı da uyandırır
    /// Cancelling also wakes a scan that waits for a folder to open
    private func open(_ folder: ParsedRequest.Folder) throws -> FolderOpening.Outcome {
        guard !system.leadsToTheNetwork(folder.path) else {
            return .refused(.leftOut)
        }
        let stuck = system.scanner.stuckWorkers
        guard !stuck.isOverLimit else {
            throw ScanError.tooManyStuckWorkers
        }
        let opening = FolderOpening(stuck: stuck) { [system] in Self.open(folder, system: system) }
        let isStopped = state.withLock { state in
            state.opening = opening
            return state.isStopped
        }
        defer { state.withLock { $0.opening = nil } }
        if isStopped {
            opening.giveUp()
        }
        guard let outcome = opening.wait() else {
            throw Stopped()
        }
        return outcome
    }

    /// Açar ve açık tanıtıcının istenen klasör olduğunu denetler
    /// Opens, and checks on the open descriptor that it is the folder that was asked for
    private static func open(
        _ folder: ParsedRequest.Folder, system: HelperSystem
    ) -> FolderOpening.Outcome {
        let descriptor = system.openFolder(folder.path)
        guard descriptor >= 0 else {
            switch -descriptor {
            case EACCES: return .refused(.permissionDenied)
            case EPERM: return .refused(.privacyDenied)
            case EMFILE, ENFILE, ENOMEM: return .failed(code: -descriptor)
            default: return .refused(.changed)
            }
        }
        guard system.isLocal(descriptor) else {
            close(descriptor)
            return .refused(.leftOut)
        }
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_dev == folder.device,
            status.st_ino == folder.inode, status.st_mode & S_IFMT == S_IFDIR,
            folder.volumeID == nil || folder.volumeID == Volumes.id(ofOpenFolder: descriptor)
        else {
            close(descriptor)
            return .refused(.changed)
        }
        return .opened(descriptor)
    }

    /// Klasör sınırlara sığmıyorsa `nil` / `nil` if the folder does not fit the limits
    private func tree(of descriptor: Int32, limit: Int) throws -> ScanTree? {
        var scanner = system.scanner
        scanner.readLimit = limit
        let reading = try FolderReading(ofOpenFolder: descriptor, scanner: scanner)
        let isStopped = state.withLock { state in
            state.reading = reading
            return state.isStopped
        }
        defer { state.withLock { $0.reading = nil } }
        if isStopped {
            reading.cancel()
        }
        do throws(ScanError) {
            let tree = try reading.tree()
            return tree.depth <= FolderReadings.maximumDepth ? tree : nil
        } catch {
            switch error {
            case .treeTooLarge: return nil
            case .cancelled: throw Stopped()
            default: throw error
            }
        }
    }

    private func checkStop() throws {
        if isStopped {
            throw Stopped()
        }
    }

    private var isStopped: Bool { state.withLock { $0.isStopped } }

    /// Yolda fazla dilim varsa bekler / Waits while too many chunks are on their way
    private func send(_ chunk: Data) throws {
        let arrived = window.wait(timeout: .now() + .seconds(system.patienceInSeconds))
        try checkStop()
        guard arrived == .success else {
            receiver.didGiveUp()
            throw Stopped()
        }
        let acknowledgement = Acknowledgement(window)
        // Bu iş parçacığı bütün yanıt boyunca yaşar / This thread lives as long as the whole answer
        autoreleasepool {
            receiver.receive(chunk) { acknowledgement.give() }
        }
    }
}

/// Bir dilimin karşılığı; yinelenen çağrı pencereyi büyütmez
/// The acknowledgement of one chunk; calling it again does not widen the window
private final class Acknowledgement: Sendable {
    private let window: DispatchSemaphore
    private let isGiven = Atomic<Bool>(false)

    init(_ window: DispatchSemaphore) {
        self.window = window
    }

    func give() {
        if !isGiven.exchange(true, ordering: .relaxed) {
            window.signal()
        }
    }
}
