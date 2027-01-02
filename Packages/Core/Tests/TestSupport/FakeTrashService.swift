import LeasedAccess
import ScanCore
import Synchronization
import TrashCore

/// Diske hiç dokunmayan servis: kararları ve sonuçları verilen fonksiyonlardan alır, istenen
/// taşımaları kaydeder.
/// A service that never touches the disk: verdicts and outcomes come from the given functions,
/// and the moves it was asked for are recorded.
public final class FakeTrashService: TrashService {
    private let verdict: @Sendable (String) -> TrashVerdict
    private let outcome: @Sendable (String) -> TrashOutcome
    private let recorded = Mutex<[String]>([])

    /// İki fonksiyon da öğenin yolunu alır / Both functions take the path of the item
    public init(
        verdict: @escaping @Sendable (String) -> TrashVerdict = { _ in .allowed },
        outcome: @escaping @Sendable (String) -> TrashOutcome
    ) {
        self.verdict = verdict
        self.outcome = outcome
    }

    /// Taşınması istenen yollar, sırayla / The paths it was asked to move, in order
    public var requestedPaths: [String] {
        recorded.withLock { $0 }
    }

    public func review(
        _ nodes: [NodeID], in tree: any TreeReading, lease: AccessLease
    ) -> [TrashReview] {
        nodes.map { TrashReview(node: $0, in: tree, verdict: verdict(tree.path(of: $0))) }
    }

    public func move(_ items: [ConfirmedItem], lease: AccessLease) -> TrashReport {
        TrashReport(
            entries: items.map { item in
                recorded.withLock { $0.append(item.path) }
                return TrashReport.Entry(
                    node: item.node, path: item.path, outcome: outcome(item.path))
            })
    }
}
