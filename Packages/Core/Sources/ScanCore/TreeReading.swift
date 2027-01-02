import Foundation

/// Ağaçtaki bir düğümün kimliği; yalnızca onu veren ağaçta (ve onu saran katmanda) anlamlıdır.
/// Identifies a node; meaningful only in the tree that returned it (and in a wrapper of it).
public struct NodeID: Hashable, Sendable {
    package let index: UInt32

    /// `TreeReading` uygulayan sahte ağaçlar için de açıktır
    /// Public so that stand-in trees can conform to `TreeReading` too
    public init(index: UInt32) {
        self.index = index
    }
}

/// Bayt cinsinden boyutlar. Klasörde alt ağacın toplamıdır; ayrılmış toplama klasörün kendi
/// blokları da girer (APFS'te sıfır), uzunluk toplamına yalnızca klasör olmayanlar girer.
/// Sizes in bytes. For a folder, the total of its subtree; the allocated total includes the
/// folder's own blocks (none on APFS), the logical total only what is not a folder.
public struct NodeSizes: Hashable, Sendable {
    /// Diskte ayrılmış, bütün çatallar / Allocated on disk, all forks
    public var allocated: UInt64
    /// Veri çatalının uzunluğu (`st_size`) / Length of the data fork (`st_size`)
    public var logical: UInt64

    public init(allocated: UInt64, logical: UInt64) {
        self.allocated = allocated
        self.logical = logical
    }
}

public struct NodeFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let directory = NodeFlags(rawValue: 1 << 0)
    public static let symbolicLink = NodeFlags(rawValue: 1 << 1)
    /// Bağlama noktası; `otherSystemData` dışında içine girilmez
    /// A mount point; not entered, except for `otherSystemData`
    public static let mountPoint = NodeFlags(rawValue: 1 << 2)
    public static let firmlink = NodeFlags(rawValue: 1 << 3)
    /// `EACCES`: dosya izni / `EACCES`: file permission
    public static let permissionDenied = NodeFlags(rawValue: 1 << 4)
    /// `EPERM`: gizlilik ya da sistem koruması / `EPERM`: privacy or system protection
    public static let privacyDenied = NodeFlags(rawValue: 1 << 5)
    /// Başka bir okuma hatası ya da tarama sırasında değişen öğe
    /// Another read error, or an item that changed during the scan
    public static let readFailed = NodeFlags(rawValue: 1 << 6)
    /// Bu Mac'te değil (iCloud); indirilmedi / Not on this Mac (iCloud); nothing was downloaded
    public static let notLocal = NodeFlags(rawValue: 1 << 7)
    public static let mayShareBlocks = NodeFlags(rawValue: 1 << 8)
    /// Klasör, dosya ya da sembolik bağ değil (FIFO, soket, aygıt) ya da türü bilinmiyor
    /// Not a folder, file or symbolic link (FIFO, socket, device), or of unknown type
    public static let special = NodeFlags(rawValue: 1 << 9)
    /// Öğenin ya da altındaki bir şeyin boyutu eksik: toplam bir alt sınırdır. Bağlama
    /// noktaları sayılmaz. Ağacı saran katman düğüm çıkarırsa kendisi yeniden hesaplar.
    /// The size of the item or of something below it is missing: the total is a lower bound.
    /// Mount points do not count. A wrapper that removes nodes has to work it out again.
    public static let sizeIsLowerBound = NodeFlags(rawValue: 1 << 10)

    /// Birden çok sabit bağı olan dosya ya da (yalnızca HFS+) klasör
    /// A file, or (HFS+ only) a folder, with more than one hard link
    public static let hardLink = NodeFlags(rawValue: 1 << 11)
    /// Boyutu başka yerde sayılan öğe; burada 0 görünür. `countedAsCopy` ile: saf kopya.
    /// Yoksa `hardLink` ile: ilk sırada olmayan sabit bağ. `hardLink` olmayan klasör: başlangıç diskinde firmlink üzerinden sayılmıştır ve
    /// taşınmaya hiç sunulmamalıdır. İşaretli klasöre girilmez.
    /// Counted somewhere else and shown as 0 here. With `countedAsCopy`: a pure copy. Else with
    /// `hardLink`: a link that does not sort first. A folder without `hardLink`: counted through its firmlink on the start-up disk; it
    /// must never be offered for removal. A folder so flagged is not entered.
    public static let countedElsewhere = NodeFlags(rawValue: 1 << 12)
    /// Finder'ın tek öğe gibi gösterdiği klasör / A folder that Finder shows as one item
    public static let package = NodeFlags(rawValue: 1 << 13)
    /// Başlangıç diskinin Data birimi: altında yalnızca firmlink'lerle ulaşılmayanlar sayılır.
    /// `mountPoint` bayrağı da taşır ama içine girilmiştir.
    /// The Data volume of the start-up disk: below it only what no firmlink leads to is counted.
    /// It also carries `mountPoint` but has been entered.
    public static let otherSystemData = NodeFlags(rawValue: 1 << 14)
    /// Bütün bloklarını daha önce sayılan bir dosyayla paylaşan kopya (aynı klon kimliği ve boyut).
    /// `countedElsewhere` ile birlikte gelir; kaldırmak çok az yer açar ya da hiç açmaz.
    /// A copy that shares all its blocks with a file counted before (same clone id and size). Comes
    /// with `countedElsewhere`; removing it frees little or nothing.
    public static let countedAsCopy = NodeFlags(rawValue: 1 << 15)
    /// Dosya sıkıştırılmış saklanıyor (`UF_COMPRESSED`) / Stored compressed (`UF_COMPRESSED`)
    public static let compressed = NodeFlags(rawValue: 1 << 16)
    /// Dosyanın yer tutmayan boş bölgeleri var (`EF_IS_SPARSE`)
    /// The file has empty regions that take no space (`EF_IS_SPARSE`)
    public static let sparse = NodeFlags(rawValue: 1 << 17)
    /// Bu sürecin okuyamadığı, başka haklarla okuyan yardımcı bir sürecin okuduğu öğe; klasörde
    /// içindekiler böyle okundu. Hiçbir zaman taşınmaya sunulmaz.
    /// An item this process could not read and a helper process with other rights did; for a
    /// folder, what is in it was read that way. It is never offered for removal.
    public static let readByHelper = NodeFlags(rawValue: 1 << 18)

    /// Klasörün içeriği eksik olabilir / The contents of a folder may be incomplete
    public static let unreadable: NodeFlags = [.permissionDenied, .privacyDenied, .readFailed]
}

/// Değişiklik zamanı, 1970'ten beri nanosaniye; aralık dışı değerler uçlara sabitlenir.
/// Modification time in nanoseconds since 1970; out of range values stick to the ends.
public struct FileTime: Hashable, Sendable {
    public let nanosecondsSince1970: Int64

    public init(nanosecondsSince1970: Int64) {
        self.nanosecondsSince1970 = nanosecondsSince1970
    }

    public init(seconds: Int, nanoseconds: Int) {
        let (scaled, overflow) = Int64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        let (sum, sumOverflow) = scaled.addingReportingOverflow(Int64(nanoseconds))
        if overflow || sumOverflow {
            nanosecondsSince1970 = seconds < 0 ? .min : .max
        } else {
            nanosecondsSince1970 = sum
        }
    }
}

public enum NodeKind: Hashable, Sendable {
    case folder, file, symbolicLink
    /// Başka bir tür ya da bilinmiyor / Another type, or unknown
    case other
}

/// Bir öğenin daha sonra aynı öğe olup olmadığını denetlemeye yeten alanlar. Ağacı saran
/// katman boyutları değiştirse de bunu olduğu gibi aktarır.
///
/// `lstat`'tan farklı olabileceği iki yer: bağlama noktası, örttüğü klasörün kimliğini taşır;
/// exFAT ve FAT'te kalıcı kimlik yoktur, boş dosyanın inode'u ve klasörün zamanı değişebilir.
/// Başlangıç diskinin Data düğümü ve `readdir` yedeğinin gördüğü bağlama noktaları ise bağlı
/// birimin kökünün kimliğini taşır.
///
/// What is needed to later check that an item is still the same one. A wrapper passes it on
/// unchanged, even where it changes sizes.
///
/// It can differ from `lstat` in two places: a mount point carries the identity of the folder it
/// covers; exFAT and FAT have no persistent ids, so an empty file's inode and a folder's time
/// may differ. The Data node of the start-up disk, and mount points seen by the `readdir`
/// fallback, carry the identity of the mounted root instead.
public struct NodeIdentity: Hashable, Sendable {
    /// `st_dev`
    public let device: Int32
    public let inode: UInt64
    public let modificationTime: FileTime
    public let kind: NodeKind
    /// Tarama anındaki `st_size`; klasörde sıfır / `st_size` at scan time; zero for a folder
    public let dataLength: UInt64

    public init(
        device: Int32, inode: UInt64, modificationTime: FileTime, kind: NodeKind,
        dataLength: UInt64
    ) {
        self.device = device
        self.inode = inode
        self.modificationTime = modificationTime
        self.kind = kind
        self.dataLength = dataLength
    }
}

/// Tarama sonucunu okumanın tek yolu. Ağacı saran bir katman düğüm gizleyebilsin ve boyut
/// değiştirebilsin diye çocuklar ve boyutlar yalnızca buradan sorulur.
///
/// The only way to read a scan result. Children and sizes are asked for only here, so a layer
/// wrapping the tree can hide nodes and change sizes.
public protocol TreeReading: Sendable {
    /// Taranan konumun tam yolu; kökün yoludur / Full path of the scanned location, the root
    var rootPath: String { get }
    var root: NodeID { get }

    func parent(of node: NodeID) -> NodeID?
    /// Sıra tanımsızdır / The order is unspecified
    func children(of node: NodeID) -> [NodeID]
    func name(of node: NodeID) -> String
    func sizes(of node: NodeID) -> NodeSizes
    func flags(of node: NodeID) -> NodeFlags
    func identity(of node: NodeID) -> NodeIdentity
    /// Düğümün tarama anındaki biriminin UUID'si: aynı yere sonradan takılan başka bir diski
    /// ayırır. Birimin UUID'si yoksa ya da okunamadıysa `nil`.
    /// The UUID at scan time of the volume the node is on; it tells apart another disk attached
    /// at the same place later. `nil` if the volume has none or it could not be read.
    func volumeID(of node: NodeID) -> UUID?
}

extension TreeReading {
    /// Üst düğümlerden kurulur; tam yollar saklanmaz.
    /// Rebuilt from the parents; full paths are not stored.
    public func path(of node: NodeID) -> String {
        var names: [String] = []
        var current = node
        while let parent = parent(of: current) {
            names.append(name(of: current))
            current = parent
        }
        var path = rootPath
        for name in names.reversed() {
            if !path.hasSuffix("/") {
                path += "/"
            }
            path += name
        }
        return path
    }
}
