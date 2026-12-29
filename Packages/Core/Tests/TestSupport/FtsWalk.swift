import Darwin
import Foundation

/// `fts` ile görülen bir öğe; tarayıcının bağımsız karşılaştırma ölçütü.
/// An item as `fts` sees it; the independent yardstick for the scanner.
public struct FtsEntry: Sendable {
    /// Köke göre yolun baytları; kök için boş / Path bytes below the root; empty for the root
    public let relativePath: [UInt8]
    /// `st_mode & S_IFMT`
    public let type: mode_t
    public var isDirectory: Bool { type == S_IFDIR }
    public let device: Int32
    public let inode: UInt64
    public let modificationSeconds: Int
    public let modificationNanoseconds: Int
    public let allocated: UInt64
    public let logical: UInt64
}

/// `fts` ve derin ağaç silme çalışma klasörünü değiştirir; aynı anda yalnızca biri yürür.
/// `fts` and removing deep trees change the working folder; only one of them runs at a time.
let workingFolderLock = NSLock()

public func ftsEntries(of root: String) throws -> [FtsEntry] {
    try workingFolderLock.withLock {
        var paths: [UnsafeMutablePointer<CChar>?] = [strdup(root), nil]
        defer { free(paths[0]) }
        // `FTS_NOCHDIR` olmadan `PATH_MAX`'tan derine inebilir
        // Without `FTS_NOCHDIR` it can go deeper than `PATH_MAX`
        guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV, nil) else {
            throw FixtureError(operation: "fts_open", code: errno)
        }
        defer { fts_close(stream) }

        var entries: [FtsEntry] = []
        while true {
            errno = 0
            guard let item = fts_read(stream) else {
                // Yarım yürüyüş tamam sayılmasın / A partial walk must not pass as complete
                guard errno == 0 else {
                    throw FixtureError(operation: "fts_read", code: errno)
                }
                break
            }
            switch Int32(item.pointee.fts_info) {
            case FTS_DP, FTS_DNR, FTS_NS:
                // Klasör girişte sayıldı; `stat` edilemeyen öğenin verisi yok
                // A folder was counted on the way in; an item without `stat` has no data
                continue
            case FTS_ERR:
                throw FixtureError(operation: "fts_read", code: item.pointee.fts_errno)
            default:
                break
            }
            let status = item.pointee.fts_statp.pointee
            let path = Array(
                UnsafeRawBufferPointer(
                    start: item.pointee.fts_path, count: Int(item.pointee.fts_pathlen)))
            entries.append(
                FtsEntry(
                    relativePath: Array(path.dropFirst(root.utf8.count + 1)),
                    type: status.st_mode & S_IFMT,
                    device: status.st_dev,
                    inode: status.st_ino,
                    modificationSeconds: status.st_mtimespec.tv_sec,
                    modificationNanoseconds: status.st_mtimespec.tv_nsec,
                    allocated: UInt64(status.st_blocks) * 512,
                    logical: UInt64(status.st_size)))
        }
        return entries
    }
}
