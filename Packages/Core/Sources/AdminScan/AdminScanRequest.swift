import Darwin
import Foundation
import ScanCore

/// Uygulamanın yardımcıdan istediği: taramanın dosya izniyle kapalı bulduğu klasörler, her dalın en
/// üsttekileri, taramada görülen kimlikleriyle.
///
/// What the app asks of the helper: the folders that the scan found closed by file permissions,
/// the topmost of each branch, with the identity the scan saw.
public struct AdminScanRequest: Sendable {
    let tree: ScanTree
    let folders: [ClosedFolder]
    /// Geciken bir dilim önceki taramanınsa tanınsın diye rastgele
    /// Random, so that a late chunk of an earlier scan is told apart
    let scan: UInt64
    /// Yardımcıya gidecek ileti / The message for the helper
    public let message: Data

    /// İstenecek klasör yoksa `nil` / `nil` if there is no folder to ask for
    public init?(for tree: ScanTree) {
        self.init(for: tree, scan: .random(in: .min ... .max))
    }

    package init?(for tree: ScanTree, scan: UInt64) {
        var fitting: [ClosedFolder] = []
        var writer = MessageWriter()
        for folder in tree.closedFolders(limit: AdminScanFormat.maximumFolders) {
            guard
                writer.bytes.count + Self.entrySize + folder.path.count
                    <= AdminScanFormat.maximumRequestSize - Self.headerSize
            else {
                break
            }
            writer.add(folder.device)
            writer.add(folder.inode)
            writer.add(folder.volumeID)
            writer.add(UInt16(folder.path.count))
            writer.add(folder.path)
            fitting.append(folder)
        }
        guard !fitting.isEmpty else {
            return nil
        }
        var header = MessageWriter()
        header.add(AdminScanFormat.version)
        header.add(scan)
        header.add(UInt32(fitting.count))
        self.tree = tree
        self.scan = scan
        folders = fitting
        message = Data(header.bytes + writer.bytes)
    }

    /// Sınırlar yüzünden istenmeyenler okunmamış kalır
    /// Those left out because of the limits stay unread
    public var folderCount: Int { folders.count }

    private static let headerSize = 16
    private static let entrySize = 30
}

/// Yardımcının okuduğu istek. Gönderene güvenilmez: yollar mutlak ve sade, sırası artan, yani tekrar
/// etmeyen ve iç içe olmayan yollardır.
///
/// The request as the helper reads it. The sender is not trusted: the paths are absolute and
/// plain, and in rising order, hence without repeats and not inside one another.
/// Yardımcı, bir klasörün kullanıcıya gerçekten kapalı olup olmadığını bilemez: onay, istekteki
/// bütün klasörleri kapsar.
///
/// The helper cannot tell whether a folder really is closed to the user: the confirmation covers
/// every folder in the request.
package struct ParsedRequest: Sendable {
    package struct Folder: Sendable, Equatable {
        package let path: [UInt8]
        package let device: Int32
        package let inode: UInt64
        /// Başka bir disk aynı aygıt numarasını ve inode'u taşıyabilir; bilinmiyorsa `nil`
        /// Another disk can have the same device number and inode; `nil` if not known
        package let volumeID: UUID?
    }

    package enum Failure: Error, Equatable {
        case otherVersion
        case malformed
    }

    package let scan: UInt64
    package let folders: [Folder]

    package init(_ message: Data) throws(Failure) {
        guard message.count <= AdminScanFormat.maximumRequestSize else {
            throw .malformed
        }
        // `Data` tipli hata geçirmez / `Data` does not pass typed errors on
        let result: Result<(UInt64, [Folder]), Failure> = message.withUnsafeBytes { bytes in
            do throws(Failure) {
                return .success(try Self.parse(bytes))
            } catch {
                return .failure(error)
            }
        }
        (scan, folders) = try result.get()
    }

    private static func parse(
        _ bytes: UnsafeRawBufferPointer
    ) throws(Failure) -> (UInt64, [Folder]) {
        var reader = MessageReader(bytes)
        var folders: [Folder] = []
        var identities: Set<[UInt64]> = []
        do {
            guard try reader.read(UInt32.self) == AdminScanFormat.version else {
                throw Failure.otherVersion
            }
            let scan = try reader.read(UInt64.self)
            let count = try reader.read(UInt32.self)
            guard count > 0, count <= AdminScanFormat.maximumFolders else {
                throw Failure.malformed
            }
            for _ in 0..<count {
                let device = try reader.read(Int32.self)
                let inode = try reader.read(UInt64.self)
                let volumeID = try reader.readVolumeID()
                let length = Int(try reader.read(UInt16.self))
                let path = Array(try reader.read(length))
                guard isPlainPath(path),
                    folders.last.map({ comesAfter(path, $0.path) }) ?? true,
                    identities.insert([UInt64(bitPattern: Int64(device)), inode]).inserted
                else {
                    throw Failure.malformed
                }
                folders.append(
                    Folder(path: path, device: device, inode: inode, volumeID: volumeID))
            }
            guard reader.isAtEnd else {
                throw Failure.malformed
            }
            return (scan, folders)
        } catch {
            throw error as? Failure ?? .malformed
        }
    }

    private static let slash = UInt8(ascii: "/")

    /// Mutlak; boş, `.` ya da `..` bileşeni, sonda `/` ve NUL yok; `PATH_MAX`'a sığar
    /// Absolute; no empty, `.` or `..` component, no trailing `/`, no NUL; fits in `PATH_MAX`
    private static func isPlainPath(_ path: [UInt8]) -> Bool {
        guard path.first == slash, path.count < Int(PATH_MAX), !path.contains(0) else {
            return false
        }
        let dot = UInt8(ascii: ".")
        return path.count == 1
            || path.dropFirst().split(separator: slash, omittingEmptySubsequences: false)
                .allSatisfy { name in
                    !name.isEmpty && !(name.count <= 2 && name.allSatisfy { $0 == dot })
                }
    }

    /// Ad ad karşılaştırmada sonra gelir ve öncekinin içinde değildir. Bu sırada bir klasörün
    /// içindekiler hemen ardından gelir, o yüzden yalnızca öncekine bakmak yeter.
    /// Comes later when compared name by name and is not inside the one before. In this order the
    /// contents of a folder come right after it, so looking at the one before is enough.
    private static func comesAfter(_ path: [UInt8], _ previous: [UInt8]) -> Bool {
        let inside = previous.last == slash ? previous : previous + [slash]
        guard !path.starts(with: inside) else {
            return false
        }
        // `/` adı bitirir, yani bütün baytlardan önce gelir / `/` ends a name: before all bytes
        func rank(_ byte: UInt8) -> UInt8 { byte == slash ? 0 : byte }
        return previous.lazy.map(rank).lexicographicallyPrecedes(path.lazy.map(rank))
    }
}
