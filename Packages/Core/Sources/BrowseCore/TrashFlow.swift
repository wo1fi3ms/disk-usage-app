import Foundation
import LeasedAccess
import Observation
import ScanCore
import TrashCore

/// Çöp Sepeti'ne taşımanın akışı: inceleme, onay, taşıma, sonuç. Diske bakan her iş ana
/// aktörün dışındadır. Aynı anda tek bir akış olur.
///
/// The flow of a move to the Trash: review, confirmation, moving, result. Everything that looks at
/// the disk is off the main actor. There is one flow at a time.
@MainActor
@Observable
public final class TrashFlow {
    public enum Phase: Sendable {
        case idle
        case reviewing(count: Int)
        case confirming(TrashConfirmation)
        case moving(count: Int)
        case finished(TrashResult)
    }

    /// Verilen öğelerin boşaltınca en az açacağı alan; ana iş parçacığı dışında çağrılır
    /// The least that emptying frees for the given items; called off the main thread
    public typealias Measure =
        @Sendable (_ nodes: [NodeID], _ tree: any TreeReading, _ lease: AccessLease) -> UInt64

    public private(set) var phase: Phase = .idle

    @ObservationIgnored private let service: (any TrashService)?
    @ObservationIgnored private let measure: Measure
    /// İncelenen ağacın göstericisi ve kirası / The browser and lease of the tree under review
    @ObservationIgnored private var context: (browser: BrowserModel, lease: AccessLease)?
    /// Her yeni incelemede ve vazgeçişte artar / Rises with every new review and every cancel
    @ObservationIgnored private var attempt = 0
    /// Testlerin beklediği süren iş / The work under way, which tests wait for
    @ObservationIgnored private(set) var work: Task<Void, Never>?

    /// `package`: resim aracı da uydurma bir servisle kurar
    /// `package`: the picture tool sets one up too, with a made-up service
    package init(service: (any TrashService)?, measure: @escaping Measure) {
        self.service = service
        self.measure = measure
    }

    public var isActive: Bool {
        if case .idle = phase { false } else { true }
    }

    public var isMoving: Bool {
        if case .moving = phase { true } else { false }
    }

    /// Taşıma sürerken ve belirsiz bir sonuç henüz kapatılmamışken uygulamadan çıkılmaz
    /// The app is not quit while a move runs, nor with an unclear result still open
    public var blocksQuit: Bool {
        switch phase {
        case .moving: true
        case .finished(let result): !result.entries(.unclear).isEmpty
        case .idle, .reviewing, .confirming: false
        }
    }

    /// Öğeleri inceler ve onaya sunar; hiçbir şey taşımaz
    /// Reviews the items and puts them up for confirmation; moves nothing
    package func review(_ nodes: [NodeID], of browser: BrowserModel, lease: AccessLease) {
        let tree = browser.tree
        let nodes = nodes.filter { $0 != tree.root }
        guard case .idle = phase, let service, !nodes.isEmpty else {
            return
        }
        attempt += 1
        let number = attempt
        context = (browser, lease)
        phase = .reviewing(count: nodes.count)
        let items = Dictionary(
            nodes.map { ($0, browser.trashItem($0)) }, uniquingKeysWith: { first, _ in first })
        let measure = measure
        work = Task { [weak self] in
            let reviews = await offMain { service.review(nodes, in: tree, lease: lease) }
            guard number == self?.attempt else {
                return
            }
            // Taşınabilecek seçili klasörlerin içindekiler ayrıca taşınmaz
            // What is inside a selected folder that may be moved is not moved on its own
            var folders: Set<NodeID> = []
            for review in reviews {
                if case .blocked = review.verdict {
                    continue
                }
                folders.insert(review.node)
            }
            // Engellenen seçili bir öğe, klasörüyle birlikte de taşınmaz. Bir paketin içi
            // olmak bunun dışındadır: yapılacak iş zaten paketin tamamını taşımaktır.
            // A selected item that is blocked does not go with its folder either. Being inside a
            // package is the exception: moving the whole package is what is advised for it.
            var holding: [NodeID: (name: String, reason: BlockReason)] = [:]
            for review in reviews {
                guard case .blocked(let reason) = review.verdict, reason != .insidePackage,
                    let item = items[review.node]
                else {
                    continue
                }
                var current = review.node
                while let parent = tree.parent(of: current) {
                    if folders.contains(parent), holding[parent] == nil {
                        holding[parent] = (item.name, reason)
                    }
                    current = parent
                }
            }
            folders.subtract(holding.keys)
            var movable: [TrashConfirmation.Movable] = []
            var blocked: [TrashConfirmation.Blocked] = []
            var enclosed: [TrashItem] = []
            for review in reviews {
                guard let item = items[review.node] else {
                    continue
                }
                if let held = holding[review.node] {
                    blocked.append(.init(item: item, reason: held.reason, holding: held.name))
                    continue
                }
                if tree.isEnclosed(review.node, in: folders) {
                    enclosed.append(item)
                    continue
                }
                switch review.verdict {
                case .allowed:
                    movable.append(.init(item: item, concerns: [], review: review))
                case .needsConfirmation(let concerns):
                    movable.append(.init(item: item, concerns: concerns, review: review))
                case .blocked(let reason):
                    blocked.append(.init(item: item, reason: reason))
                }
            }
            // Uyarılı öğeler başta: uzun listede kaydırmadan görünsünler
            // Items with warnings come first, so that a long list shows them without scrolling
            movable =
                movable.filter { !$0.concerns.isEmpty } + movable.filter { $0.concerns.isEmpty }
            let moving = movable.map(\.item.node)
            let freed = moving.isEmpty ? 0 : await offMain { measure(moving, tree, lease) }
            guard let self, number == attempt else {
                return
            }
            phase = .confirming(
                TrashConfirmation(
                    movable: movable, blocked: blocked, enclosed: enclosed,
                    total: TrashTotal(movable.map(\.item)), freedAtLeast: freed))
        }
    }

    /// Onaylanmadan vazgeçer. Süren taşıma durdurulamaz.
    /// Gives up before the confirmation. A move under way cannot be stopped.
    public func cancel() {
        switch phase {
        case .reviewing, .confirming:
            attempt += 1
            context = nil
            phase = .idle
        case .idle, .moving, .finished:
            break
        }
    }

    /// Yalnızca kullanıcının onay penceresindeki tıklamasıyla çağrılır: `confirmed()`'ı çağıran
    /// tek yer burasıdır.
    ///
    /// To be called by the user's click in the confirmation only: this is the one place that calls
    /// `confirmed()`.
    public func confirm() {
        guard case .confirming(let confirmation) = phase, let context, let service,
            (try? context.lease.location()) != nil
        else {
            return
        }
        let items = confirmation.movable.compactMap { $0.review.confirmed() }
        guard !items.isEmpty else {
            return
        }
        phase = .moving(count: items.count)
        // Taşıma sürerken sistem uygulamayı kendiliğinden sonlandırmasın
        // The system is not to end the app by itself while a move runs
        ProcessInfo.processInfo.disableSuddenTermination()
        let lease = context.lease
        let browser = context.browser
        // Sonuç kaybolmasın diye iş akışı tutar ve hiçbir şey onu iptal etmez
        // The task holds the flow and nothing cancels it, so the result is not lost
        work = Task {
            let report = await offMain { service.move(items, lease: lease) }
            let moved = report.movedNodes
            let tree = browser.tree
            if let removal = await offMain({ BrowserModel.removal(of: moved, from: tree) }) {
                browser.apply(removal)
            }
            phase = .finished(Self.result(of: report, confirmation))
            self.context = nil
            ProcessInfo.processInfo.enableSuddenTermination()
        }
    }

    private static func result(
        of report: TrashReport, _ confirmation: TrashConfirmation
    ) -> TrashResult {
        let outcomes = Dictionary(
            report.entries.map { ($0.node, $0.outcome) }, uniquingKeysWith: { first, _ in first })
        let asked = confirmation.movable.map { entry in
            // Sonucu gelmeyen öğe için hiçbir şey söylenemez
            // Nothing can be said about an item that no outcome came back for
            TrashResult.Entry(
                item: entry.item,
                outcome: outcomes[entry.item.node] ?? .uncertain(lastKnown: nil))
        }
        let refused = confirmation.blocked.map {
            TrashResult.Entry(
                item: $0.item, outcome: .notMoved(.blocked($0.reason)), holding: $0.holding)
        }
        // Ne olduğu bilinmeyenler başta: uzun listede gözden kaçmasın
        // What is unclear comes first, so that a long list cannot hide it
        let entries = asked + refused
        return TrashResult(
            entries: entries.filter { $0.status == .unclear }
                + entries.filter { $0.status != .unclear })
    }

    /// Sonucu kapatır / Closes the result
    public func dismiss() {
        if case .finished = phase {
            phase = .idle
        }
    }

    /// İncelenen konum gitti: onay geri çekilir. Süren taşıma ve sonucu kalır.
    /// The location under review went away: the confirmation is withdrawn. A move under way and
    /// its result stay.
    func abandon() {
        cancel()
    }
}

extension TrashFlow {
    /// Boşalacak alanı diskten okur. Okunamayan öğe için hiçbir şey vaat edilmez.
    /// Reads the space to be freed from disk. Nothing is promised for an item that cannot be read.
    public nonisolated static let measureOnDisk: Measure = { nodes, tree, lease in
        guard let scanned = (tree as? ScanTree) ?? (tree as? TreeOverlay)?.base else {
            return 0
        }
        let scanner = TreeScanner()
        return nodes.reduce(0) { total, node in
            let bytes =
                (try? scanner.freedSpaceLowerBound(of: node, in: scanned, lease: lease)) ?? 0
            let (sum, overflow) = total.addingReportingOverflow(bytes)
            return overflow ? .max : sum
        }
    }
}
