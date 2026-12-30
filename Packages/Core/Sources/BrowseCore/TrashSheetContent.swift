import ScanCore
import TrashCore

/// Onay ya da sonuç penceresindeki bir öğe. Taşımadan sonra da okunabilsin diye değerleri
/// inceleme anında alınır.
///
/// An item of the confirmation or the result. Its values are taken at the review, so that they can
/// still be read after the move.
public struct TrashItem: Identifiable, Hashable, Sendable {
    public let node: NodeID
    public let name: String
    /// Taranan kökten üst klasöre adlar / The names from the scanned root down to the parent
    public let location: [String]
    public let path: String
    public let size: UInt64
    public let isLowerBound: Bool
    public let isSizeUnknown: Bool

    public var id: NodeID { node }
}

/// Öğelerin toplam boyutu / The total size of some items
public struct TrashTotal: Equatable, Sendable {
    public let bytes: UInt64
    public let isLowerBound: Bool

    init(_ items: [TrashItem]) {
        bytes = items.reduce(0) { sum, item in
            let (next, overflow) = sum.addingReportingOverflow(item.size)
            return overflow ? .max : next
        }
        isLowerBound = items.contains { $0.isLowerBound || $0.isSizeUnknown }
    }
}

/// Kullanıcıya onaylatılan / What the user is asked to confirm
public struct TrashConfirmation: Sendable {
    public struct Movable: Identifiable, Sendable {
        public let item: TrashItem
        public let concerns: [Concern]
        /// Taşımayı isteyen onaya dönüşen inceleme / The review that turns into the order to move
        let review: TrashReview

        public var id: NodeID { item.node }
    }

    public struct Blocked: Identifiable, Sendable {
        public let item: TrashItem
        public let reason: BlockReason
        /// İçindeki seçili ve engelli öğenin adı; klasör bu yüzden yerinde bırakılır. `reason`
        /// o öğenin nedenidir.
        /// The name of a selected item inside it that is blocked; the folder is left in place for
        /// that. `reason` is the reason of that item.
        public var holding: String?

        public var id: NodeID { item.node }

        /// Gösterilecek neden / The reason to show
        public var phrase: Phrase {
            holding.map(Phrase.leftForWhatItHolds) ?? reason.phrase
        }
    }

    public let movable: [Movable]
    /// Nedeniyle gösterilir, hiç taşınmaz / Shown with the reason, never moved
    public let blocked: [Blocked]
    /// Seçili bir klasörün içinde olduğu için onunla giden seçili öğeler
    /// Selected items that go with a selected folder because they are inside it
    public let enclosed: [TrashItem]
    /// Taşınacakların toplamı / The total of what is to be moved
    public let total: TrashTotal
    /// Çöp Sepeti boşaltılınca en az açılacak alan; hiçbir şey söylenemiyorsa 0
    /// The least that emptying the Trash frees; 0 if nothing can be promised
    public let freedAtLeast: UInt64

    public var needsRescan: Bool {
        blocked.contains { $0.reason.needsRescan }
    }
}

/// Taşımanın sonucu / What came of a move
public struct TrashResult: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let item: TrashItem
        public let outcome: TrashOutcome
        /// `TrashConfirmation.Blocked.holding` gibi / As `TrashConfirmation.Blocked.holding`
        public var holding: String?

        public var id: NodeID { item.node }

        /// Sonuca yazılacak nedenler / The reasons to write into the result
        public var phrases: [Phrase] {
            holding.map { [.leftForWhatItHolds($0)] } ?? outcome.phrases
        }

        public enum Status: Sendable {
            case moved, notMoved
            /// Ne olduğu bilinmiyor ya da çöpte başka bir öğe var
            /// What happened is unknown, or another item is in the Trash
            case unclear
        }

        public var status: Status {
            switch outcome {
            case .moved, .movedWithEnclosingItem: .moved
            case .notMoved, .otherItemPutBack: .notMoved
            case .otherItemInTrash, .uncertain: .unclear
            }
        }

        /// Onaydan sonra çıkan nedenler / The reasons that came up after the confirmation
        public var newConcerns: [Concern] {
            if case .notMoved(.needsConfirmation(let concerns)) = outcome {
                concerns
            } else {
                []
            }
        }
    }

    /// Önce belirsizler; sonra taşınması istenenler ve incelemede engellenenler
    /// The unclear ones first, then what was to be moved and what the review blocked
    public let entries: [Entry]

    public func entries(_ status: Entry.Status) -> [Entry] {
        entries.filter { $0.status == status }
    }

    public var movedTotal: TrashTotal {
        TrashTotal(entries(.moved).map(\.item))
    }

    /// Liste artık diski göstermiyor olabilir / The list may no longer show the disk as it is
    public var needsRescan: Bool {
        entries.contains { entry in
            switch entry.outcome {
            case .otherItemPutBack, .otherItemInTrash, .uncertain: true
            case .notMoved(.blocked(let reason)): reason.needsRescan
            case .moved, .movedWithEnclosingItem, .notMoved: false
            }
        }
    }

    /// Yeniden incelenip onaylanabilecekler / What can be reviewed and confirmed again
    public var toReviewAgain: [NodeID] {
        entries.filter { !$0.newConcerns.isEmpty }.map(\.item.node)
    }
}
