import LeasedAccess
import VolumeInfo

/// Birimin kullanımı ile ağacın saydığı toplam arasındaki farkın üç sonucu. Cümleleri arayüz
/// kurar.
/// The three outcomes of the difference between what a volume uses and what the tree counts. The
/// interface words them.
public enum UnseenSpace: Equatable, Sendable {
    /// Kullanım toplamdan küçük değil. `isAtLeast`: blok paylaşabilen dosyalar toplamı büyütmüş
    /// olabilir, fark daha da büyük olabilir.
    /// The volume uses no less than was counted. `isAtLeast`: files that may share blocks can
    /// have inflated the count, so the difference may be larger.
    case unseen(bytes: UInt64, isAtLeast: Bool)
    /// Fazlalık, blok paylaşabilen dosyaların toplamını aşmıyor
    /// The excess is no more than what the files that may share blocks take
    case sharedBlocks(excess: UInt64)
    /// Sayılar birbirini tutmuyor; klonlar neden gösterilmez
    /// The numbers do not agree; clones are not given as the reason
    case mismatch(used: UInt64, counted: UInt64)

    init(used: UInt64, counted: UInt64, mayShareBlocks: UInt64) {
        if used >= counted {
            self = .unseen(bytes: used - counted, isAtLeast: mayShareBlocks > 0)
        } else if counted - used <= mayShareBlocks {
            self = .sharedBlocks(excess: counted - used)
        } else {
            self = .mismatch(used: used, counted: counted)
        }
    }
}

/// Bütün bir birimin rakamları / The figures of a whole volume
public struct VolumeSpace: Equatable, Sendable {
    /// Taramadan sonra okunan kullanım; başlangıç diskinde Sistem ve Data birlikte
    /// Used space read after the scan; System and Data together on the start-up disk
    public let used: UInt64
    /// Tarama sırasındaki değişim / How it changed during the scan
    public let usedChange: Int64
    /// Ağacın saydığı ayrılmış toplam / The allocated total the tree counted
    public let counted: UInt64
    public let unseen: UnseenSpace
    /// Silinebilir alan tahmini / Estimate of purgeable space
    public let purgeable: UInt64?
    /// Aynı APFS kapsayıcısındaki, rakamlara girmeyen bağlı birimler (Preboot, VM gibi)
    /// Mounted volumes of the same APFS container that the figures leave out (Preboot, VM, ...)
    public let otherVolumes: [MountedVolume]
    /// Diskin boyutu ve boş alanı, taramadan sonra; okunamadıysa `nil`
    /// Size and free space of the disk, read after the scan; `nil` if unknown
    public let capacity: VolumeCapacity?

    /// Diskin dolu alanı: toplam eksi boş. O yoksa ölçülen birimlerin kullanımı.
    /// What the disk holds: total minus free. Without it, what the measured volumes use.
    public var diskUsed: UInt64 { capacity?.used ?? used }
    /// Ölçülen birimlerin diskteki payı; disk tarama sırasında değiştiyse dolu alanı aşmaz
    /// The share of the measured volumes; no more than what the disk holds, if it changed
    public var measuredShare: UInt64 { min(used, diskUsed) }
    /// Dolu alanın ölçülmeyen birimlerde ve disk yapılarında olanı
    /// What the disk holds in volumes that were not measured and in its own structures
    public var otherBytes: UInt64 { diskUsed - measuredShare }

    package init(
        used: UInt64, usedChange: Int64, counted: UInt64, mayShareBlocks: UInt64,
        purgeable: UInt64?, otherVolumes: [MountedVolume], capacity: VolumeCapacity?
    ) {
        self.used = used
        self.usedChange = usedChange
        self.counted = counted
        self.purgeable = purgeable
        self.otherVolumes = otherVolumes
        self.capacity = capacity
        unseen = UnseenSpace(
            used: min(used, capacity?.used ?? used), counted: counted,
            mayShareBlocks: mayShareBlocks)
    }
}

/// Görülemeyen alanın ölçümü: taramadan önce başlatılır, ağaçla bitirilir. Yalnızca bütün bir
/// birim taranınca anlamlıdır. Aradaki taramayı kimin yaptığı önemli değildir.
///
/// The measurement of unseen space: started before a scan and finished with its tree. It is only
/// meaningful for a whole volume. Who scans in between does not matter.
public struct VolumeMeasurement: Sendable {
    /// İlerleme yüzdesi için de kullanılır / Also the base for a progress percentage
    public let usedBefore: UInt64
    private let lease: AccessLease
    private let scanner: TreeScanner
    private let path: String
    private let measured: [MountedVolume]

    /// Kiralanan konum bir birimin kökü değilse, kullanım okunamıyorsa ya da dataless dosyaların
    /// indirilmesi kapatılmamışsa `nil`
    /// `nil` if the leased location is not the root of a volume, its use cannot be read, or
    /// downloading of dataless files has not been turned off
    public init?(_ lease: AccessLease, scanner: TreeScanner = TreeScanner()) {
        // Yolu çözmek de indirme kapalıyken yapılır / Resolving the path needs the policy too
        guard scanner.downloadsAreDisabled(),
            let path = try? TreeScanner.path(of: lease),
            let volume = Volumes.volume(mountedAt: path)
        else {
            return nil
        }
        var measured = [volume]
        let layout = scanner.startupDisk
        if path == layout.root {
            let parts = [path == "/" ? "" : path] + layout.data
            if let data = Volumes.volume(mountedAt: parts.joined(separator: "/")) {
                measured.append(data)
            }
        }
        guard let used = Self.used(by: measured) else {
            return nil
        }
        self.lease = lease
        self.scanner = scanner
        self.path = path
        self.measured = measured
        usedBefore = used
    }

    /// `tree` aynı konumun taraması olmalıdır.
    /// `tree` must be a scan of the same location.
    public func finish(_ tree: ScanTree) throws(ScanError) -> VolumeSpace {
        guard !lease.isReleased else {
            throw .accessReleased
        }
        guard tree.rootPath == path else {
            throw .itemChanged
        }
        guard let used = Self.used(by: measured) else {
            throw .locationUnavailable(code: 0)
        }
        // Hemen ardından okunur: arada yazılan, öteki birimlerinmiş gibi görünürdü
        // Read right after: what is written in between would look like that of other volumes
        let capacity = Volumes.capacity(at: path)
        let change = Int64(clamping: used) - Int64(clamping: usedBefore)
        let container = measured[0].apfsContainer
        let others = Self.volumes(
            of: container, in: Volumes.mounted(), leftOutOf: measured)
        return VolumeSpace(
            used: used, usedChange: change, counted: tree.sizes(of: tree.root).allocated,
            mayShareBlocks: tree.mayShareBlocksSize,
            purgeable: Volumes.purgeableSpace(at: path), otherVolumes: others,
            capacity: capacity)
    }

    /// `container` kapsayıcısında olup ölçülmeyen birimler
    /// The volumes of `container` that were not measured
    static func volumes(
        of container: String?, in mounted: [MountedVolume], leftOutOf measured: [MountedVolume]
    ) -> [MountedVolume] {
        mounted.filter { volume in
            container != nil && volume.apfsContainer == container
                && !measured.contains { $0.mountPoint == volume.mountPoint }
        }
    }

    private static func used(by volumes: [MountedVolume]) -> UInt64? {
        var total: UInt64 = 0
        for volume in volumes {
            guard let used = Volumes.usedSpace(at: volume.mountPoint) else {
                return nil
            }
            total = saturatingSum(total, used)
        }
        return total
    }
}

extension ScanTree {
    /// Blok paylaşıyor olabilecek, burada sayılan dosyaların toplam ayrılmış boyutu
    /// The allocated total of the files counted here that may share blocks
    var mayShareBlocksSize: UInt64 {
        var total: UInt64 = 0
        for node in nodes {
            let flags = NodeFlags(rawValue: node.flags)
            if flags.contains(.mayShareBlocks),
                flags.isDisjoint(with: [.directory, .countedElsewhere])
            {
                total = saturatingSum(total, node.allocatedSize)
            }
        }
        return total
    }
}
