import FileAccess
import Foundation
import ScanCore

/// Taranmış öğeleri Çöp Sepeti'ne taşır. Önce `review`, kullanıcı onaylayınca `move` çağrılır.
/// İkisi de diski okur ve çağıran iş parçacığını engeller; ana iş parçacığında çağrılmamalıdır.
/// Kalıcı silme yoktur, taşıma başarısız olduğunda da.
///
/// Moves scanned items to the Trash. `review` comes first, then, once the user confirms, `move`.
/// Both read the disk and block the calling thread; do not call them on the main thread. There is
/// no permanent delete, not even when a move fails.
public protocol TrashService: Sendable {
    /// Her düğüm için bir sonuç, aynı sırada. Hiçbir şey taşımaz. `lease` ağacın taradığı konum
    /// olmalıdır.
    /// One result per node, in the same order. Moves nothing. `lease` has to be the location the
    /// tree was scanned from.
    func review(
        _ nodes: [NodeID], in tree: any TreeReading, lease: AccessLease
    ) -> [TrashReview]

    /// Her öğe için bir sonuç, aynı sırada. Öğeler tek tek işlenir; olağan bir hata ötekileri
    /// durdurmaz. Kira bırakılırsa kalanlar taşınmaz.
    /// One result per item, in the same order. Items are handled one by one; an ordinary failure
    /// does not stop the rest. Once the lease is released the rest is not moved.
    func move(_ items: [ConfirmedItem], lease: AccessLease) -> TrashReport
}

/// Bir öğe için karar. Taşımadan hemen önce güncel bilgiyle yeniden verilir.
/// The decision about an item. It is made again with fresh data just before the move.
public struct TrashReview: Sendable {
    public let node: NodeID
    public let path: String
    public let verdict: TrashVerdict
    let target: TrashTarget
    /// Bakılan birim; taşıma yalnızca onda yapılır / The volume looked at; the only one moved on
    let volumeID: UUID?

    package init(node: NodeID, in tree: any TreeReading, verdict: TrashVerdict) {
        self.init(target: TrashTarget(node, in: tree), verdict: verdict, volumeID: nil)
    }

    init(target: TrashTarget, verdict: TrashVerdict, volumeID: UUID?) {
        node = target.node
        path = target.path
        self.verdict = verdict
        self.target = target
        self.volumeID = volumeID
    }

    /// Kullanıcı, `verdict` içindeki nedenleri görerek onayladıysa çağrılır. Engellenen öğe
    /// onaylanamaz.
    /// To be called when the user has confirmed, having seen the reasons in `verdict`. A blocked
    /// item cannot be confirmed.
    public func confirmed() -> ConfirmedItem? {
        switch verdict {
        case .allowed: ConfirmedItem(target: target, volumeID: volumeID, concerns: [])
        case .needsConfirmation(let concerns):
            ConfirmedItem(target: target, volumeID: volumeID, concerns: concerns)
        case .blocked: nil
        }
    }
}

/// Kullanıcının taşınmasını onayladığı öğe; yalnızca bir `TrashReview`'dan gelir.
/// An item the user has confirmed; it only comes from a `TrashReview`.
public struct ConfirmedItem: Sendable {
    let target: TrashTarget
    let volumeID: UUID?
    /// Onaylanan nedenler / The reasons that were confirmed
    public let concerns: [Concern]

    public var node: NodeID { target.node }
    public var path: String { target.path }
    /// Üst klasörden köke / From the parent to the root
    package var enclosing: [NodeID] { target.enclosing }
}

public enum TrashOutcome: Hashable, Sendable {
    /// Taşındı ve yeni yerindeki öğenin kimliği doğrulandı
    /// Moved, and the identity of the item in its new place was verified
    case moved(to: URL)
    /// Aynı işte, taramada onu içeren klasör taşındı; öğeye ayrıca bakılmadı
    /// The folder that held it in the scan was moved in the same run; the item itself was not
    /// looked at
    case movedWithEnclosingItem
    case notMoved(NotMovedReason)
    /// Son anda araya giren başka bir öğe taşındı ve eski yerine geri kondu
    /// Another item that got in at the last moment was moved and has been put back
    case otherItemPutBack
    /// Araya giren öğe geri konmadı, Çöp Sepeti'nde duruyor
    /// The item that got in was not put back and is in the Trash
    case otherItemInTrash(at: URL, PutBackObstacle)
    /// Ne olduğu doğrulanamadı; bilinen son yer
    /// What happened could not be verified; the last known location
    case uncertain(lastKnown: URL?)

    /// Bunlardan sonra kalan öğelere dokunulmaz / After these the rest is left alone
    var stopsRemainingWork: Bool {
        switch self {
        case .otherItemPutBack, .otherItemInTrash, .uncertain: true
        case .moved, .movedWithEnclosingItem, .notMoved: false
        }
    }
}

public enum NotMovedReason: Hashable, Sendable {
    case blocked(BlockReason)
    /// Onaydan sonra yeni nedenler çıktı; tamamı yeniden gösterilmelidir
    /// New reasons came up after the confirmation; all of them have to be shown again
    case needsConfirmation([Concern])
    case failed(MoveFailure)
    /// Önceki bir öğede işin durması gerekti / An earlier item made the work stop
    case stoppedEarlier
}

/// Sistemin bildirdiği taşıma hatası; öğe yerinde duruyor
/// An error the system gave for the move; the item is still in place
public enum MoveFailure: Hashable, Sendable {
    case permissionDenied
    case noTrashOnVolume
    case readOnlyVolume
    case other(domain: String, code: Int)

    init(_ error: any Error) {
        let error = error as NSError
        let cause = error.underlyingErrors.first as NSError?
        self =
            switch (error.domain, error.code) {
            case (NSCocoaErrorDomain, NSFileWriteNoPermissionError): .permissionDenied
            case (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError): .readOnlyVolume
            case (NSCocoaErrorDomain, NSFeatureUnsupportedError): .noTrashOnVolume
            case (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
                .permissionDenied
            default:
                if let cause, cause.domain == NSPOSIXErrorDomain,
                    cause.code == Int(EPERM) || cause.code == Int(EACCES)
                {
                    .permissionDenied
                } else {
                    .other(domain: error.domain, code: error.code)
                }
            }
    }
}

/// Yanlışlıkla taşınan öğenin neden geri konmadığı / Why an item moved by mistake was not put back
public enum PutBackObstacle: Hashable, Sendable {
    /// Öğe eşzamanlanıyor ya da eşzamanlanmadığı kesin değil
    /// The item is synced, or it is not certain that it is not
    case mayBeSynced
    case oldPathOccupied
    /// Eski yolda artık başka bir klasör var / Another folder is at the old path now
    case oldFolderChanged
    case failed(code: Int32)
}

public struct TrashReport: Sendable {
    public struct Entry: Sendable {
        public let node: NodeID
        public let path: String
        public let outcome: TrashOutcome

        package init(node: NodeID, path: String, outcome: TrashOutcome) {
            self.node = node
            self.path = path
            self.outcome = outcome
        }
    }

    /// Verilen öğelerin sırasında / In the order of the items given
    public let entries: [Entry]

    package init(entries: [Entry]) {
        self.entries = entries
    }

    /// `TreeOverlay`'den çıkarılacak düğümler / The nodes to take out of a `TreeOverlay`
    public var movedNodes: [NodeID] {
        entries.compactMap { entry in
            switch entry.outcome {
            case .moved, .movedWithEnclosingItem: entry.node
            default: nil
            }
        }
    }
}
