import Darwin
import Foundation

/// Başlangıç ekranında gösterilen yerel bir disk. Rakamlar birim bilgisidir; dosya listelenmez.
/// A local disk shown on the start screen. The figures are those of the volume; no files are
/// listed.
public struct Disk: Equatable, Sendable, Identifiable {
    /// Diskte neden hiçbir şey Çöp Sepeti'ne taşınamayacağı
    /// Why nothing on the disk can be moved to the Trash
    public enum ViewOnlyReason: Equatable, Sendable {
        /// APFS ya da HFS+ değil; dosya sisteminin adı taşınır
        /// Not APFS or HFS+; carries the name of the file system
        case format(String)
        case readOnly
    }

    public var id: String { mountPoint }
    public let mountPoint: String
    public let name: String
    public let total: UInt64
    /// Şu an boş; silinebilir alan bunun içinde değildir
    /// Free right now; purgeable space is not part of it
    public let free: UInt64
    /// Toplam eksi boş; silinebilir alan bunun içindedir
    /// Total minus free; purgeable space is part of it
    public var used: UInt64 { total - min(free, total) }
    public let purgeable: UInt64?
    public let viewOnly: ViewOnlyReason?
    public let isStartupDisk: Bool

    package init(
        mountPoint: String, name: String, total: UInt64, free: UInt64, purgeable: UInt64?,
        viewOnly: ViewOnlyReason?, isStartupDisk: Bool
    ) {
        self.mountPoint = mountPoint
        self.name = name
        self.total = total
        self.free = free
        self.purgeable = purgeable
        self.viewOnly = viewOnly
        self.isStartupDisk = isStartupDisk
    }
}

/// Bir diskin boyutu ve şu an boş olanı. APFS'te kapsayıcınınkiler.
/// The size of a disk and what is free right now. On APFS those of the container.
public struct VolumeCapacity: Equatable, Sendable {
    public let total: UInt64
    public let free: UInt64
    /// Toplam eksi boş / Total minus free
    public var used: UInt64 { total - min(free, total) }

    public init(total: UInt64, free: UInt64) {
        self.total = total
        self.free = free
    }
}

/// Bir yolun bulunduğu birim / The volume a path is on
public struct VolumeLocation: Equatable, Sendable {
    public let mountPoint: String
    public let isLocal: Bool

    public init(mountPoint: String, isLocal: Bool) {
        self.mountPoint = mountPoint
        self.isLocal = isLocal
    }
}

extension Volumes {
    /// `path`'in bulunduğu birim; sembolik bağlar izlenir. Yol yoksa `nil`. Ağ biriminde
    /// bekleyebilir, ana iş parçacığında çağrılmamalıdır.
    /// The volume `path` is on; symbolic links are followed. `nil` if there is no such path. It
    /// can wait on a network volume and must not be called on the main thread.
    public static func location(of path: String) -> VolumeLocation? {
        var status = statfs()
        guard statfs(path, &status) == 0 else {
            return nil
        }
        return VolumeLocation(
            mountPoint: string(status.f_mntonname),
            isLocal: status.f_flags & UInt32(MNT_LOCAL) != 0)
    }

    /// Kullanıcıya gösterilecek yerel diskler: başlangıç diski önce, ötekiler ada göre. Ağ
    /// birimleri ve sistemin gizlediği birimler listelenmez. Ana iş parçacığında çağrılmamalıdır.
    /// The local disks to show: the start-up disk first, the others by name. Network volumes and
    /// volumes the system hides are not listed. Must not be called on the main thread.
    public static func disks() -> [Disk] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else {
            return []
        }
        var table: [statfs] = Array(repeating: statfs(), count: Int(count) + 8)
        let size = Int32(table.count * MemoryLayout<statfs>.stride)
        let filled = getfsstat(&table, size, MNT_NOWAIT)
        guard filled > 0 else {
            return []
        }
        return table.prefix(Int(filled))
            .filter { isListed(flags: $0.f_flags, fileSystem: string($0.f_fstypename)) }
            .compactMap(disk)
            .sorted { left, right in
                if left.isStartupDisk != right.isStartupDisk {
                    return left.isStartupDisk
                }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
    }

    /// Ağ, aygıt ve otomatik bağlama birimleri ile `nobrowse` olanlar listelenmez
    /// Network, device and automount volumes are not listed, nor those marked `nobrowse`
    static func isListed(flags: UInt32, fileSystem: String) -> Bool {
        flags & UInt32(MNT_LOCAL) != 0 && flags & UInt32(MNT_DONTBROWSE) == 0
            && !["devfs", "autofs"].contains(fileSystem)
    }

    /// `statfs`'in adından okunan biçimin bilinen yazılışı
    /// The usual spelling of the format that `statfs` names
    static func formatName(_ fileSystem: String) -> String {
        let names = ["exfat": "exFAT", "msdos": "FAT", "cd9660": "ISO 9660"]
        return names[fileSystem] ?? fileSystem.uppercased()
    }

    /// Başlangıç diskinin kökü mühürlü ve salt okunurdur, ama Data birimi yazılabilir; bu yüzden
    /// salt okunur sayılmaz.
    /// The root of the start-up disk is sealed and read-only while its Data volume is not, so it
    /// does not count as read-only.
    static func viewOnlyReason(
        flags: UInt32, fileSystem: String, isStartupDisk: Bool
    ) -> Disk.ViewOnlyReason? {
        if fileSystem != "apfs", fileSystem != "hfs" {
            return .format(formatName(fileSystem))
        }
        if !isStartupDisk, flags & UInt32(MNT_RDONLY) != 0 {
            return .readOnly
        }
        return nil
    }

    /// `path`'in bulunduğu diskin boyutu; okunamazsa `nil`. Ana iş parçacığında çağrılmamalıdır.
    /// The size of the disk `path` is on; `nil` if unknown. Must not be called on the main thread.
    public static func capacity(at path: String) -> VolumeCapacity? {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        guard let values = try? url.resourceValues(forKeys: keys),
            let total = values.volumeTotalCapacity, total > 0,
            let free = values.volumeAvailableCapacity
        else {
            return nil
        }
        return VolumeCapacity(total: UInt64(total), free: UInt64(max(free, 0)))
    }

    private static func disk(_ status: statfs) -> Disk? {
        let mountPoint = string(status.f_mntonname)
        let isStartupDisk = mountPoint == "/"
        let url = URL(filePath: mountPoint, directoryHint: .isDirectory)
        guard let capacity = capacity(at: mountPoint),
            let values = try? url.resourceValues(forKeys: [.volumeNameKey])
        else {
            return nil
        }
        return Disk(
            mountPoint: mountPoint,
            name: values.volumeName ?? url.lastPathComponent,
            total: capacity.total, free: capacity.free,
            purgeable: purgeableSpace(at: mountPoint),
            viewOnly: viewOnlyReason(
                flags: status.f_flags, fileSystem: string(status.f_fstypename),
                isStartupDisk: isStartupDisk),
            isStartupDisk: isStartupDisk)
    }
}
