import Darwin
import Foundation

/// Bağlı bir birim / A mounted volume
public struct MountedVolume: Hashable, Sendable {
    public let mountPoint: String
    /// `f_mntfromname`, örneğin `/dev/disk3s5` / for example `/dev/disk3s5`
    public let source: String
    /// `f_fstypename`, örneğin `apfs` / for example `apfs`
    public let fileSystem: String
    /// `MNT_LOCAL`; ağ birimi değil / not a network volume
    public let isLocal: Bool

    public init(mountPoint: String, source: String, fileSystem: String, isLocal: Bool) {
        self.mountPoint = mountPoint
        self.source = source
        self.fileSystem = fileSystem
        self.isLocal = isLocal
    }

    /// APFS biriminin kapsayıcısı (`disk3`); birimler boş yeri burada paylaşır
    /// The container of an APFS volume (`disk3`); volumes share free space within one
    public var apfsContainer: String? {
        let prefix = "/dev/disk"
        guard fileSystem == "apfs", source.hasPrefix(prefix) else {
            return nil
        }
        let number = source.dropFirst(prefix.count).prefix { $0.isASCII && $0.isNumber }
        return number.isEmpty ? nil : "disk" + number
    }
}

/// Bağlama tablosu ve birim rakamları. Dosyaları listelemez.
/// The mount table and the figures of volumes. It lists no files.
public enum Volumes {
    /// Bağlı birimler. Ağ birimini beklememek için çekirdeğin tuttuğu bilgiyle yetinilir.
    /// The mounted volumes. Takes what the kernel has at hand, so no network volume is waited on.
    public static func mounted() -> [MountedVolume] {
        let expected = getfsstat(nil, 0, MNT_NOWAIT)
        guard expected > 0 else {
            return []
        }
        // Arada bağlanan birimler için pay / Room for volumes mounted in between
        var table: [statfs] = Array(repeating: statfs(), count: Int(expected) + 8)
        let size = Int32(table.count * MemoryLayout<statfs>.stride)
        let count = getfsstat(&table, size, MNT_NOWAIT)
        return count > 0 ? table.prefix(Int(count)).map(volume) : []
    }

    /// `path` bir birimin bağlama noktasıysa o birim / The volume, if `path` is its mount point
    public static func volume(mountedAt path: String) -> MountedVolume? {
        var status = statfs()
        guard statfs(path, &status) == 0 else {
            return nil
        }
        let found = volume(status)
        return found.mountPoint == path ? found : nil
    }

    /// Açık bir klasörün bulunduğu birimin UUID'si; yoksa `nil`. Başlangıç diskinin System ve Data
    /// birimleri aynı aygıt numarasını taşır ama UUID'leri farklıdır.
    /// The UUID of the volume an open folder is on; `nil` if it has none. The System and Data
    /// volumes of the start-up disk share a device number but have different UUIDs.
    package static func id(ofOpenFolder descriptor: Int32) -> UUID? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr =
            attrgroup_t(truncatingIfNeeded: ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        var result: (length: UInt32, id: uuid_t) = (0, UUID_NULL)
        let size = MemoryLayout.size(ofValue: result)
        guard fgetattrlist(descriptor, &request, &result, size, 0) == 0,
            result.length == UInt32(size), uuid_is_null(&result.id) == 0
        else {
            return nil
        }
        return UUID(uuid: result.id)
    }

    /// Birimde kullanılan bayt (`ATTR_VOL_SPACEUSED`). O yoksa toplam eksi boş; APFS'te bu
    /// bütün kapsayıcının kullanımı olacağından `nil`.
    /// Bytes used on the volume (`ATTR_VOL_SPACEUSED`). Without it, total minus free; on APFS
    /// that would be the use of the whole container, so `nil`.
    public static func usedSpace(at path: String) -> UInt64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.volattr =
            attrgroup_t(truncatingIfNeeded: ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_SPACEUSED)
        // Uzunluk (4), dönen küme (20), değer (8) / Length, returned set, value
        var buffer = [UInt8](repeating: 0, count: 64)
        let used: Int64? = buffer.withUnsafeMutableBytes { raw in
            guard getattrlist(path, &request, raw.baseAddress!, raw.count, 0) == 0 else {
                return nil
            }
            let returned = raw.loadUnaligned(fromByteOffset: 8, as: attrgroup_t.self)
            guard returned & attrgroup_t(ATTR_VOL_SPACEUSED) != 0 else {
                return nil
            }
            return raw.loadUnaligned(fromByteOffset: 24, as: Int64.self)
        }
        if let used, used >= 0 {
            return UInt64(used)
        }
        var status = statfs()
        guard statfs(path, &status) == 0, volume(status).fileSystem != "apfs",
            status.f_blocks >= status.f_bfree
        else {
            return nil
        }
        let (bytes, overflow) = (status.f_blocks - status.f_bfree).multipliedReportingOverflow(
            by: UInt64(status.f_bsize))
        return overflow ? nil : bytes
    }

    /// Silinebilir (purgeable) alanın tahmini: önemli kullanım için kullanılabilir alan eksi şu
    /// an boş alan. Sistem bildirmiyorsa `nil`.
    /// An estimate of purgeable space: what is available for important usage minus what is free
    /// now. `nil` when the system does not say.
    public static func purgeableSpace(at path: String) -> UInt64? {
        let url = URL(filePath: path, directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]
        let values = try? url.resourceValues(forKeys: keys)
        return purgeable(
            important: values?.volumeAvailableCapacityForImportantUsage,
            free: values?.volumeAvailableCapacity)
    }

    /// Sıfır "önemli" alan, sistemin bildirmediği demektir
    /// Zero available for important usage means the system does not say
    static func purgeable(important: Int64?, free: Int?) -> UInt64? {
        guard let important, important > 0, let free else {
            return nil
        }
        return UInt64(max(important - Int64(free), 0))
    }

    private static func volume(_ status: statfs) -> MountedVolume {
        MountedVolume(
            mountPoint: string(status.f_mntonname), source: string(status.f_mntfromname),
            fileSystem: string(status.f_fstypename),
            isLocal: status.f_flags & UInt32(MNT_LOCAL) != 0)
    }

    /// Sabit boyutlu, NUL ile biten C dizisi / A fixed size, NUL terminated C array
    private static func string<Characters>(_ characters: Characters) -> String {
        withUnsafeBytes(of: characters) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
