import ScanCore
import VolumeInfo

/// Doluluk yüzdesi / How full, in percent
public enum Fullness {
    /// Aşağı yuvarlanır: boş yer varken "%100" denmez. Boyut bilinmiyorsa `nil`.
    /// Rounded down: "100 %" is not said while there is room. `nil` if the size is unknown.
    public static func percent(used: UInt64, total: UInt64) -> Int? {
        guard total > 0 else {
            return nil
        }
        let product = min(used, total).multipliedFullWidth(by: 100)
        return Int(total.dividingFullWidth(product).quotient)
    }
}

/// Bütün bir birim taranınca gösterilen disk rakamları; hepsi tek okumadandır ve parçalar dolu
/// alanı verir.
/// The figures of the disk shown for a scan of a whole volume; all from one reading, and the
/// parts make up what is used.
public struct DiskUse: Equatable, Sendable {
    /// Taramanın görmediği kısım / What the scan did not see
    public enum Unseen: Equatable, Sendable {
        /// `isAtLeast`: blok paylaşan dosyalar bulunanı büyütmüş olabilir
        /// `isAtLeast`: files that share blocks can have inflated what was found
        case notSeen(bytes: UInt64, isAtLeast: Bool)
        /// Tarama kullanılandan çok buldu; paylaşılan bloklar açıklıyor
        /// The scan found more than is used; shared blocks explain it
        case sharedBlocks
        /// Sayılar birbirini tutmuyor / The numbers do not agree
        case mismatch(volumeUsed: UInt64, counted: UInt64)

        /// Parçaların altındaki cümle; uyuşmazlığınki sayı taşıdığından görünümdedir
        /// The sentence under the parts; the one for a mismatch carries numbers and is in the view
        public var explanationKey: String? {
            switch self {
            case .notSeen(let bytes, let isAtLeast):
                bytes == 0 && !isAtLeast ? nil : "Likely reasons; their shares are not known:"
            case .sharedBlocks:
                "Some files share the same blocks, so the total found is too high."
            case .mismatch:
                nil
            }
        }
    }

    /// Çubuğun ve dökümün parçaları / The parts of the bar and the breakdown
    public enum Part: Hashable, Sendable, CaseIterable {
        case found, notSeen, other

        public var labelKey: String {
            switch self {
            case .found: "Found by the scan"
            case .notSeen: "Not seen by the scan"
            case .other: "Other volumes and disk structures"
            }
        }
    }

    /// Diskin boyutu bilinmiyorsa `nil` / `nil` if the size of the disk is unknown
    public let capacity: VolumeCapacity?
    public let used: UInt64
    /// Taramanın saydığı / What the scan counted
    public let found: UInt64
    public let unseen: Unseen
    /// Ölçülmeyen birimler ve diskin kendi yapıları / Volumes not measured and disk structures
    public let other: UInt64
    public let purgeable: UInt64?
    /// Tarama sırasında kullanımın değişimi / How the use changed during the scan
    public let usedChange: Int64

    public init(
        capacity: VolumeCapacity?, used: UInt64, found: UInt64, unseen: Unseen, other: UInt64,
        purgeable: UInt64?, usedChange: Int64 = 0
    ) {
        self.capacity = capacity
        self.used = used
        self.found = found
        self.unseen = unseen
        self.other = other
        self.purgeable = purgeable
        self.usedChange = usedChange
    }

    init(_ space: VolumeSpace) {
        let unseen: Unseen =
            switch space.unseen {
            case .unseen(let bytes, let isAtLeast): .notSeen(bytes: bytes, isAtLeast: isAtLeast)
            case .sharedBlocks: .sharedBlocks
            case .mismatch(let used, let counted): .mismatch(volumeUsed: used, counted: counted)
            }
        self.init(
            capacity: space.capacity, used: space.diskUsed, found: space.counted, unseen: unseen,
            other: space.otherBytes, purgeable: space.purgeable, usedChange: space.usedChange)
    }

    /// "Görülemeyen"in nedenleri yazılıyor mu / Whether the reasons of "not seen" are written
    public var showsNotSeenReasons: Bool {
        if case .notSeen = unseen {
            return unseen.explanationKey != nil
        }
        return false
    }

    public var usedPercent: Int? {
        capacity.flatMap { Fullness.percent(used: used, total: $0.total) }
    }

    /// Dökümün satırları. Sayılar tutmuyorsa "görülmeyen" yoktur, sıfır olan "öteki" yazılmaz.
    /// The lines of the breakdown. There is no "not seen" when the numbers do not add up, and an
    /// "other" of zero is left out.
    public var parts: [(part: Part, bytes: UInt64, isAtLeast: Bool)] {
        var result: [(part: Part, bytes: UInt64, isAtLeast: Bool)] = [(.found, found, false)]
        if case .notSeen(let bytes, let isAtLeast) = unseen {
            result.append((.notSeen, bytes, isAtLeast))
        }
        if other > 0 {
            result.append((.other, other, false))
        }
        return result
    }

    /// Çubuktaki paylar, diskin boyutuna göre; kalan boştur. Bulunan, ölçülen paydan uzun çizilmez.
    /// The shares of the bar, of the size of the disk; the rest is free. What was found is drawn
    /// no longer than the measured share.
    public var shares: [(part: Part, share: Double)] {
        let whole = max(capacity?.total ?? used, 1)
        return parts.map { entry in
            let bytes =
                entry.part == .found ? min(entry.bytes, used - min(other, used)) : entry.bytes
            return (entry.part, min(Double(bytes) / Double(whole), 1))
        }
    }
}

/// Bir birimin taramadan önce başlatılıp ağaçla bitirilen ölçümü
/// The measurement of a volume, started before a scan and finished with its tree
public protocol VolumeMeasuring: Sendable {
    /// Bekleyebilir; ana iş parçacığında çağrılmaz. Ölçülemezse `nil`.
    /// Can wait and is not called on the main thread. `nil` if it cannot be measured.
    func diskUse(after tree: any TreeReading) -> DiskUse?
}

extension VolumeMeasurement: VolumeMeasuring {
    public func diskUse(after tree: any TreeReading) -> DiskUse? {
        guard let tree = tree as? ScanTree, let space = try? finish(tree) else {
            return nil
        }
        return DiskUse(space)
    }
}
