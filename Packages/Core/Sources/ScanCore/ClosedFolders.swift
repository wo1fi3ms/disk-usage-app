import Darwin
import Foundation

/// Dosya izinlerinin taramaya kapattığı bir klasör / A folder that file permissions closed to the scan
package struct ClosedFolder: Sendable {
    package let node: NodeID
    /// Tam yolun baytları / The bytes of the full path
    package let path: [UInt8]
    package let device: Int32
    package let inode: UInt64
    /// Taramada okunduysa klasörün birimi / The volume of the folder, if the scan read it
    package let volumeID: UUID?

    package init(
        node: NodeID, path: [UInt8], device: Int32, inode: UInt64, volumeID: UUID? = nil
    ) {
        self.node = node
        self.volumeID = volumeID
        self.path = path
        self.device = device
        self.inode = inode
    }
}

extension ScanTree {
    /// Her dalın en üstteki, yalnızca dosya izniyle (`EACCES`) kapalı klasörü, yol sırasında.
    ///
    /// Atlananlar: yolu `PATH_MAX`'a sığmayanlar; firmlink'ler (`/` taramasında hedef Data
    /// yolundan istenir); kimliği listede zaten bulunan sabit bağlı klasörler.
    ///
    /// The topmost folder of each branch that only file permissions (`EACCES`) closed, in path
    /// order.
    ///
    /// Left out: those whose path does not fit in `PATH_MAX`; firmlinks (in a scan of `/` the
    /// target is asked for by its path on Data); linked folders whose identity is in the list
    /// already.
    package func closedFolders(limit: Int = .max) -> [ClosedFolder] {
        var result: [ClosedFolder] = []
        var known: Set<FileID> = []
        var pending: [(node: NodeID, path: [UInt8])] = [(root, Array(rootPath.utf8))]
        while let (folder, path) = pending.popLast(), result.count < limit {
            let flags = flags(of: folder)
            if flags.contains(.permissionDenied) {
                let identity = identity(of: folder)
                let file = FileID(device: identity.device, inode: identity.inode)
                if flags.isDisjoint(with: [
                    .privacyDenied, .readFailed, .notLocal, .mountPoint, .firmlink,
                    .countedElsewhere,
                ]), path.count < Int(PATH_MAX), known.insert(file).inserted {
                    result.append(
                        ClosedFolder(
                            node: folder, path: path, device: file.device, inode: file.inode,
                            volumeID: volumeID(of: folder)))
                }
                continue
            }
            // Eksik boyut yukarı doğru işaretlidir; gerisine bakmak gerekmez
            // A missing size is marked upwards; the rest need not be looked at
            pending += children(of: folder)
                .filter { self.flags(of: $0).isSuperset(of: [.directory, .sizeIsLowerBound]) }
                .sorted { bytes(of: $1).lexicographicallyPrecedes(bytes(of: $0)) }
                .map { child in
                    let separator = path.last == UInt8(ascii: "/") ? [] : [UInt8(ascii: "/")]
                    return (child, path + separator + bytes(of: child))
                }
        }
        return result
    }
}
