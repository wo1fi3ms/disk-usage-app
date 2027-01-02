import Foundation
import ScanCore

/// Yanıtın neden kullanılmadığı; hiçbirinde kullanıcının kendi sonucu değişmez
/// Why an answer is not used; in none of these does the user's own result change
public enum AdminScanError: Error, Equatable, Sendable {
    /// Biçime uymayan ya da istenmeyen bir şey söyleyen yanıt
    /// An answer that does not fit the format or tells what nobody asked for
    case malformedAnswer
    case answerTooLarge
    /// Yardımcı yönetici onayı almadı / The helper got no administrator confirmation
    case notAuthorized
    /// Yardımcının süreci okumaya hazır değil / The process of the helper is not ready to read
    case helperNotPrepared
    /// Yardımcı durdu (`errno`, bilinmiyorsa 0) / The helper stopped (`errno`, 0 if unknown)
    case helperFailed(code: Int32)
    /// Bağlantı yanıt bitmeden koptu ya da yanıt henüz bitmedi
    /// The connection ended before the answer did, or the answer has not ended yet
    case incomplete
    /// Birleşen ağaç çok büyük / The merged tree is too large
    case treeTooLarge
    case cancelled
}

/// Yardımcıdan gelen yanıt, dilim dilim. Hiçbir şeye güvenilmez: sayılar, sıralar, adlar, üst
/// düğümler ve boyut sınırı ağaca bir şey eklenmeden önce denetlenir. İlk hatadan sonra yanıt
/// bütünüyle geçersizdir.
///
/// The answer of the helper, chunk by chunk. Nothing is trusted: counts, order, names, parents and
/// the size limit are checked before anything is added to a tree. After the first error the whole
/// answer is void.
public struct AdminScanAnswer: Sendable {
    private let request: AdminScanRequest
    private var readings = FolderReadings()
    private var nextChunk: UInt32 = 0
    private var nextFolder = 0
    /// Süren klasörün gelmemiş öğeleri / Items of the current folder that have not arrived
    private var missingItems = 0
    private var size = 0
    private var state = State.receiving

    private enum State: Sendable {
        case receiving
        case complete
        case failed(AdminScanError)
    }

    public init(to request: AdminScanRequest) {
        self.request = request
    }

    /// Şimdiye kadar gelen öğeler / The items that have arrived so far
    public var itemCount: Int { readings.itemCount }

    /// Sıradaki dilim. Yanıt bittiyse `true`; sonra gelen her dilim hatadır. Başka bir taramanın
    /// geciken dilimi atlanır.
    /// The next chunk. `true` once the answer is complete; any chunk after that is an error. A late
    /// chunk of another scan is skipped.
    @discardableResult
    public mutating func add(_ chunk: Data) throws(AdminScanError) -> Bool {
        if case .failed(let error) = state {
            throw error
        }
        let result: Result<Void, AdminScanError> = chunk.withUnsafeBytes { bytes in
            do throws(AdminScanError) {
                return .success(try read(bytes))
            } catch {
                return .failure(error)
            }
        }
        if case .failure(let error) = result {
            state = .failed(error)
            readings = FolderReadings()
            throw error
        }
        if case .complete = state {
            return true
        }
        return false
    }

    /// Yeni ağaç; isteğin yapıldığı ağaç olduğu gibi kalır. Dosya sistemine bakmaz, ama uzun
    /// sürebilir: ana iş parçacığında çağrılmamalıdır.
    /// The new tree; the one the request was made for stays as it is. Does not look at the file
    /// system but can take long: not to be called on the main thread.
    public func merged(
        isCancelled: () -> Bool = { false }
    ) throws(AdminScanError) -> ScanTree {
        switch state {
        case .failed(let error): throw error
        case .receiving: throw .incomplete
        case .complete: break
        }
        do {
            return try request.tree.adding(readings, isCancelled: isCancelled)
        } catch {
            switch error {
            case .cancelled: throw .cancelled
            case .treeTooLarge: throw .treeTooLarge
            default: throw .malformedAnswer
            }
        }
    }

    private mutating func read(_ bytes: UnsafeRawBufferPointer) throws(AdminScanError) {
        guard bytes.count <= AdminScanFormat.maximumChunkSize else {
            throw .malformedAnswer
        }
        var reader = MessageReader(bytes)
        do {
            guard try reader.read(UInt32.self) == AdminScanFormat.version else {
                throw AdminScanError.malformedAnswer
            }
            guard try reader.read(UInt64.self) == request.scan else {
                return
            }
            // Boş dilim kabul edilmez: yoksa akış sonsuza dek sürebilirdi
            // An empty chunk is refused: otherwise the stream could go on for ever
            guard case .receiving = state, try reader.read(UInt32.self) == nextChunk,
                !reader.isAtEnd
            else {
                throw AdminScanError.malformedAnswer
            }
            nextChunk += 1
            while !reader.isAtEnd {
                guard case .receiving = state, let kind = RecordKind(rawValue: try reader.read())
                else {
                    throw AdminScanError.malformedAnswer
                }
                switch kind {
                case .folder: try readFolder(&reader)
                case .item: try readItem(&reader)
                case .end: try readEnd(&reader)
                }
            }
        } catch {
            throw error as? AdminScanError ?? .malformedAnswer
        }
    }

    private mutating func readFolder(_ reader: inout MessageReader) throws {
        let index = Int(try reader.read(UInt32.self))
        let outcome = FolderOutcome(rawValue: try reader.read())
        let flags = NodeFlags(rawValue: try reader.read())
        let allocated = try reader.read(UInt64.self)
        let items = Int(try reader.read(UInt32.self))
        guard missingItems == 0, index == nextFolder, index < request.folders.count, let outcome
        else {
            throw AdminScanError.malformedAnswer
        }
        nextFolder += 1
        let folder = request.folders[index]
        let reason: NodeFlags
        switch outcome {
        case .read:
            try readings.addRead(folder, flags: flags, allocatedSize: allocated)
            missingItems = items
            return
        // Yardımcının okumak istemediği klasör, taramanın bulduğu nedenle okunmamış kalır
        // A folder the helper would not read stays unread for the reason the scan found
        case .permissionDenied, .leftOut: reason = .permissionDenied
        case .privacyDenied: reason = .privacyDenied
        case .changed: reason = .readFailed
        }
        guard flags.isEmpty, allocated == 0, items == 0 else {
            throw AdminScanError.malformedAnswer
        }
        try readings.addUnread(folder, reason: reason)
    }

    private mutating func readItem(_ reader: inout MessageReader) throws {
        let item = try reader.readItem()
        guard missingItems > 0 else {
            throw AdminScanError.malformedAnswer
        }
        missingItems -= 1
        size += TreeScanner.readSize(nameLength: item.name.count)
        guard size <= AdminScanFormat.maximumAnswerSize else {
            throw AdminScanError.answerTooLarge
        }
        try readings.add(item.node, name: item.name, parent: item.parent)
    }

    private mutating func readEnd(_ reader: inout MessageReader) throws {
        let ending = AnswerEnding(rawValue: try reader.read())
        let code = try reader.read(Int32.self)
        guard let ending, reader.isAtEnd else {
            throw AdminScanError.malformedAnswer
        }
        switch ending {
        case .complete:
            guard missingItems == 0, nextFolder == request.folders.count, code == 0 else {
                throw AdminScanError.malformedAnswer
            }
            state = .complete
        case .notAuthorized: throw AdminScanError.notAuthorized
        case .notPrepared: throw AdminScanError.helperNotPrepared
        case .failed: throw AdminScanError.helperFailed(code: code)
        }
    }
}
