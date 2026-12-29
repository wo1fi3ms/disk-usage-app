import Darwin
import FileAccess
import Foundation
import ScanCore

/// `FileManager.trashItem` ile taşır. O çağrı yolla çalıştığı için son kimlik denetimiyle taşıma
/// arasında kısa bir pencere kalır; taşınan öğenin kimliği bu yüzden sonra bir kez daha okunur.
///
/// Moves with `FileManager.trashItem`. That call works by path, so a short window remains between
/// the last identity check and the move; that is why the identity of what was moved is read once
/// more afterwards.
public struct SystemTrashService: TrashService {
    private let environment: TrashEnvironment

    /// Uygulama açılırken kurulmalıdır: uygulamanın kendi kimliği o anda okunur
    /// To be created when the application starts: that is when its own identity is read
    public init() {
        self.init(environment: .system)
    }

    init(environment: TrashEnvironment) {
        self.environment = environment
    }

    public func review(
        _ nodes: [NodeID], in tree: any TreeReading, lease: AccessLease
    ) -> [TrashReview] {
        let inspector = ItemInspector(environment: environment, lease: lease)
        return nodes.map { node in
            let target = TrashTarget(node, in: tree)
            // Ağaçtan bilinen engel için diske bakılmaz
            // A block known from the tree does not need the disk
            if let reason = target.scanBlock {
                return TrashReview(target: target, verdict: .blocked(reason), volumeID: nil)
            }
            do throws(InspectionFailure) {
                let result = try inspector.inspect(target)
                return TrashReview(
                    target: target, verdict: result.verdict, volumeID: result.volumeID)
            } catch {
                return TrashReview(
                    target: target, verdict: .blocked(.notVerified(error)), volumeID: nil)
            }
        }
    }

    public func move(_ items: [ConfirmedItem], lease: AccessLease) -> TrashReport {
        let inspector = ItemInspector(environment: environment, lease: lease)
        // Düğüm numarası yalnızca kendi ağacında anlamlıdır, bu yüzden yola bakılır
        // A node number means something in its own tree only, so paths are compared
        var moved: [String] = []
        var isStopped = false
        let entries = items.map { item in
            let outcome: TrashOutcome
            if moved.contains(where: { item.path.utf8.starts(with: ($0 + "/").utf8) }) {
                outcome = .movedWithEnclosingItem
            } else if isStopped {
                outcome = .notMoved(.stoppedEarlier)
            } else {
                do throws(InspectionFailure) {
                    outcome = try move(item, inspector: inspector)
                } catch {
                    outcome = .notMoved(.blocked(.notVerified(error)))
                }
            }
            if case .moved = outcome {
                moved.append(item.path)
            }
            isStopped = isStopped || outcome.stopsRemainingWork
            return TrashReport.Entry(node: item.node, path: item.path, outcome: outcome)
        }
        return TrashReport(entries: entries)
    }

    /// Yalnızca hiçbir şey taşınmadan önceki hatalar fırlatılır
    /// Only failures from before anything was moved are thrown
    private func move(
        _ item: ConfirmedItem, inspector: ItemInspector
    ) throws(InspectionFailure) -> TrashOutcome {
        let target = item.target
        let first = try inspector.inspect(target)
        if let reason = reasonNotToMove(item, first) {
            return .notMoved(reason)
        }
        environment.didInspect()

        // Alt ağacı okumak uzun sürebilir: onun dışındaki her şey yeniden sorulur ve politika bir
        // daha uygulanır. Kimlik ve bağlama tablosu en son okunur.
        // Reading the subtree can take long: everything else is asked for again and the policy is
        // applied once more. Identity and mount table are read last.
        let inspection = try inspector.inspect(target, known: first.contents)
        if let reason = reasonNotToMove(item, inspection) {
            return .notMoved(reason)
        }
        var isSynced = false
        if case .needsConfirmation(let concerns) = inspection.verdict {
            isSynced = concerns.contains { $0.kind == .synced }
        }
        environment.didRecheck()
        let opened = try inspector.open(target)
        guard opened.parent.volumeID() == item.volumeID else {
            throw .changedSinceScan
        }
        guard let (_, name) = splitLast(target.path) else {
            throw .unexpectedLocation
        }
        let canonical = join(try opened.parent.canonicalPath(), name)
        if let mount = try inspector.mountPoint(insideCanonical: canonical) {
            return .notMoved(.blocked(.containsMountPoint(mount)))
        }

        let tracked = TrackedItem(
            name, in: opened.parent, key: opened.status.key, fileSystemID: inspection.fileSystemID)
        let url = URL(
            filePath: target.path,
            directoryHint: opened.status.kind == .folder ? .isDirectory : .notDirectory)
        let destination: URL?
        do {
            destination = try environment.moveToTrash(url)
        } catch {
            if let now = try? inspector.open(target), now.status.key == opened.status.key {
                return .notMoved(.failed(MoveFailure(error)))
            }
            return .uncertain(lastKnown: tracked.path().map { URL(filePath: $0) })
        }
        return verify(
            destination, expected: opened.status, tracked: tracked, target: target,
            isSynced: isSynced, inspector: inspector)
    }

    private func reasonNotToMove(
        _ item: ConfirmedItem, _ inspection: ItemInspector.Result
    ) -> NotMovedReason? {
        switch inspection.verdict {
        case .blocked(let reason):
            return .blocked(reason)
        case .needsConfirmation(let concerns):
            let isCovered = concerns.allSatisfy { found in
                item.concerns.contains { $0.covers(found) }
            }
            if !isCovered {
                return .needsConfirmation(concerns)
            }
        case .allowed:
            break
        }
        // Aynı yere bağlanan başka bir diskte aygıt numarası ve inode da aynı olabilir
        // On another disk mounted at the same place, device number and inode can be the same too
        guard let id = item.volumeID, id == inspection.volumeID else {
            return .blocked(.notVerified(.changedSinceScan))
        }
        return nil
    }

    // MARK: Taşımadan sonra / After the move

    private func verify(
        _ destination: URL?, expected: ItemStatus, tracked: borrowing TrackedItem,
        target: TrashTarget, isSynced: Bool, inspector: ItemInspector
    ) -> TrashOutcome {
        let known = tracked.path()
        let lastKnown = known.map { URL(filePath: $0) }
        guard let destination else {
            return .uncertain(lastKnown: lastKnown)
        }
        var status = stat()
        let path = TrashCore.path(of: destination)
        guard lstat(path, &status) == 0 else {
            let isDenied = errno == EACCES || errno == EPERM
            // Sepete bakma izni olmayabilir; izlenen öğe yerini yine de söyler
            // Looking into the Trash may not be allowed; the tracked item still tells its place
            if isDenied, let known, let place = PathComponents(known),
                let expected = try? PathComponents(inspector.withoutLinks(path)), place == expected
            {
                return .moved(to: destination)
            }
            return .uncertain(lastKnown: lastKnown ?? destination)
        }
        let found = ItemStatus(status)
        if found.key == expected.key, found.kind == expected.kind {
            return .moved(to: destination)
        }
        // Beklenen öğe de sepetteyse doğru öğe taşınmış, sepet sonra değişmiştir
        // If the expected item is in the Trash too, the right one was moved and the Trash changed
        // afterwards
        if let place = known.flatMap(PathComponents.init),
            let other = (try? inspector.withoutLinks(path)).flatMap(PathComponents.init),
            PathComponents.startsFolded(place.names, with: other.names.dropLast())
        {
            return .uncertain(lastKnown: lastKnown)
        }
        return putBack(
            found.key, path, at: destination, target: target, isSynced: isSynced,
            inspector: inspector)
    }

    /// Yanlış öğe taşındı. Yalnızca eşzamanlanmadığı kesinse ve eski yeri boşsa geri konur.
    /// The wrong item was moved. It is put back only if it is certain not to be synced and its
    /// old place is free.
    private func putBack(
        _ key: FileKey, _ path: String, at destination: URL, target: TrashTarget, isSynced: Bool,
        inspector: ItemInspector
    ) -> TrashOutcome {
        guard let (folder, name) = splitLast(target.path) else {
            return .uncertain(lastKnown: destination)
        }
        do throws(InspectionFailure) {
            // Dönen yolda `/var` gibi bir sembolik bağ olabilir
            // The returned path may hold a symbolic link such as `/var`
            let path = try inspector.withoutLinks(path)
            let wrong = try ItemStatus(of: path, environment: environment)
            guard wrong.key == key else {
                return .uncertain(lastKnown: destination)
            }
            let parent = try OpenFolder(folder)
            guard try parent.key() == target.parentIdentity.map(FileKey.init) else {
                return .otherItemInTrash(at: destination, .oldFolderChanged)
            }
            if isSynced || mayBeSynced(wrong, at: path, oldPath: target.path, inspector: inspector)
            {
                return .otherItemInTrash(at: destination, .mayBeSynced)
            }
            // İçine bakmak uzun sürmüş olabilir / Looking into it may have taken long
            guard try ItemStatus(of: path, environment: environment).key == key else {
                return .uncertain(lastKnown: destination)
            }
            // `RENAME_EXCL` var olanın üzerine yazmaz / never replaces what exists
            guard
                renameatx_np(AT_FDCWD, path, parent.descriptor, name, UInt32(RENAME_EXCL)) == 0
            else {
                let code = errno
                return .otherItemInTrash(
                    at: destination, code == EEXIST ? .oldPathOccupied : .failed(code: code))
            }
            let now = try? ItemStatus(of: name, in: parent.descriptor, environment: environment)
            return now?.key == wrong.key
                ? .otherItemPutBack
                : .uncertain(lastKnown: URL(filePath: target.path))
        } catch {
            let code: Int32 =
                switch error {
                case .missing: ENOENT
                case .symbolicLinkInPath: ELOOP
                case .permissionDenied: EACCES
                case .pathTooLong: ENAMETOOLONG
                case .systemError(let code): code
                default: EINVAL
                }
            return .otherItemInTrash(at: destination, .failed(code: code))
        }
    }

    /// Öğenin kendisi, eski üst klasörleri ya da içi. Okunamayan bölüm de "belki" sayılır.
    /// The item itself, the folders it was in, or its contents. A part that cannot be read counts
    /// as "maybe" too.
    private func mayBeSynced(
        _ wrong: ItemStatus, at path: String, oldPath: String, inspector: ItemInspector
    ) -> Bool {
        var state = inspector.syncState(ofItemAt: path, isFolder: wrong.kind == .folder)
        state.isSynced = state.isSynced || wrong.isSynced
        // Eski yolda artık öğe yok, ama üst klasörleri durur
        // The item is no longer at the old path, but the folders above it are
        if let (folder, _) = splitLast(oldPath) {
            state.add(inspector.syncState(ofItemAt: folder, isFolder: true))
        }
        var current = oldPath
        while !state.isSynced, let (folder, _) = splitLast(current), folder != current {
            guard let status = try? ItemStatus(of: folder, environment: environment) else {
                return true
            }
            state.isSynced = status.isSynced
            current = folder
        }
        if state.isSynced {
            return true
        }
        guard wrong.kind == .folder else {
            return false
        }
        return inspector.mayHoldSyncedItems(at: path, key: wrong.key)
    }
}
