/// Ağaçtaki bir düğümün kimliği; yalnızca onu veren ağaçta (ve onu saran katmanda) anlamlıdır.
/// Identifies a node; meaningful only in the tree that returned it (and in a wrapper of it).
public struct NodeID: Hashable, Sendable {
    package let index: UInt32

    package init(index: UInt32) {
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
    /// İçine girilmeyen bağlama noktası / A mount point, not entered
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

/// Bir öğenin daha sonra aynı öğe olup olmadığını denetlemeye yeten alanlar. exFAT ve FAT'te
/// kalıcı kimlik yoktur: boş dosyanın inode'u ve klasörün zamanı `lstat`'tan farklı olabilir.
/// What is needed to later check that an item is still the same one. exFAT and FAT have no
/// persistent ids: an empty file's inode and a folder's time may differ from `lstat`.
public struct NodeIdentity: Hashable, Sendable {
    /// `st_dev`
    public let device: Int32
    public let inode: UInt64
    public let modificationTime: FileTime

    public init(device: Int32, inode: UInt64, modificationTime: FileTime) {
        self.device = device
        self.inode = inode
        self.modificationTime = modificationTime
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
