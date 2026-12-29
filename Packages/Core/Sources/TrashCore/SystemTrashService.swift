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
                return TrashReview(target: target, verdict: .blocked(reason))
            }
            do throws(InspectionFailure) {
                return TrashReview(target: target, verdict: try inspector.inspect(target).verdict)
            } catch {
                return TrashReview(target: target, verdict: .blocked(.notVerified(error)))
            }
        }
    }

    public func move(_ items: [ConfirmedItem], lease: AccessLease) -> TrashReport {
        let inspector = ItemInspector(environment: environment, lease: lease)
        var moved: Set<NodeID> = []
        var isStopped = false
        let entries = items.map { item in
            let outcome: TrashOutcome
            if moved.contains(item.node) || item.target.enclosing.contains(where: moved.contains) {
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
                moved.insert(item.node)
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
        let inspection = try inspector.inspect(target)
        var isSynced = false
        switch inspection.verdict {
        case .blocked(let reason):
            return .notMoved(.blocked(reason))
        case .needsConfirmation(let concerns):
            let isCovered = concerns.allSatisfy { found in
                item.concerns.contains { $0.covers(found) }
            }
            guard isCovered else {
                return .notMoved(.needsConfirmation(concerns))
            }
            isSynced = concerns.contains { $0.kind == .synced }
        case .allowed:
            break
        }
        environment.didInspect()

        // Alt ağacı okumak uzun sürebilir; kimlik ve bağlama tablosu son anda yeniden okunur
        // Reading the subtree can take long; identity and mount table are read again at the end
        let opened = try inspector.open(target)
        guard let (_, name) = splitLast(target.path) else {
            throw .unexpectedLocation
        }
        let canonical = join(try opened.parent.canonicalPath(), name)
        if let mount = try inspector.mountPoint(insideCanonical: canonical) {
            return .notMoved(.blocked(.containsMountPoint(mount)))
        }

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
            return .uncertain(
                lastKnown: location(of: opened.status.key, on: inspection.fileSystemID))
        }
        return verify(
            destination, expected: opened.status, target: target, isSynced: isSynced,
            fileSystemID: inspection.fileSystemID, inspector: inspector)
    }

    // MARK: Taşımadan sonra / After the move

    private func verify(
        _ destination: URL?, expected: ItemStatus, target: TrashTarget, isSynced: Bool,
        fileSystemID: fsid_t, inspector: ItemInspector
    ) -> TrashOutcome {
        var status = stat()
        guard let destination else {
            return .uncertain(lastKnown: location(of: expected.key, on: fileSystemID))
        }
        let path = TrashCore.path(of: destination)
        guard lstat(path, &status) == 0 else {
            // Sepete bakma izni olmayabilir; öğenin yeri numarasından da sorulabilir
            // Looking into the Trash may not be allowed; the item's place can be asked by number
            let known = location(of: expected.key, on: fileSystemID)
            if let known, let found = PathComponents(TrashCore.path(of: known)),
                found == PathComponents(path)
            {
                return .moved(to: destination)
            }
            return .uncertain(lastKnown: known ?? destination)
        }
        let found = ItemStatus(status)
        if found.key == expected.key, found.kind == expected.kind {
            return .moved(to: destination)
        }
        return putBack(
            path, at: destination, target: target, isSynced: isSynced, inspector: inspector)
    }

    /// Yanlış öğe taşındı. Yalnızca eşzamanlanmadığı kesinse ve eski yeri boşsa geri konur.
    /// The wrong item was moved. It is put back only if it is certain not to be synced and its
    /// old place is free.
    private func putBack(
        _ path: String, at destination: URL, target: TrashTarget, isSynced: Bool,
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
            let parent = try OpenFolder(folder)
            if isSynced || mayBeSynced(wrong, at: path, oldPath: target.path, inspector: inspector)
            {
                return .otherItemInTrash(at: destination, .mayBeSynced)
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
            return now?.key == wrong.key ? .otherItemPutBack : .uncertain(lastKnown: nil)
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
        var state = inspector.syncState(ofItemAt: path, status: wrong)
        // Eski yolda artık öğe yok, ama üst klasörleri durur
        // The item is no longer at the old path, but the folders above it are
        state.add(inspector.syncState(ofItemAt: oldPath, status: wrong))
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

    /// Öğenin şu anki yeri, numarasından. Birden çok bağı olan dosyada herhangi biri olabilir.
    /// Where the item is now, by its number. For a file with several links it can be any of them.
    private func location(of key: FileKey, on fileSystem: fsid_t) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        var fileSystem = fileSystem
        guard fsgetpath(&buffer, buffer.count, &fileSystem, key.inode) > 0 else {
            return nil
        }
        return URL(
            filePath: String(
                decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}
