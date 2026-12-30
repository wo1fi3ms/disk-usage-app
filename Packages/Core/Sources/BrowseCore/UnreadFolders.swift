import ScanCore

/// Bir klasörün neden okunamadığı / Why a folder could not be read
public enum UnreadReason: Hashable, Sendable, CaseIterable {
    /// `EPERM`: gizlilik ya da sistem koruması / Privacy or system protection
    case privacy
    /// `EACCES`: dosya izni / File permission
    case filePermission
    case readError

    public var titleKey: String {
        switch self {
        case .privacy: "Privacy or system protection"
        case .filePermission: "File permission"
        case .readError: "Read errors"
        }
    }

    public var explanationKey: String {
        switch self {
        case .privacy: "macOS did not let the app read them."
        case .filePermission:
            "Your account has no permission to read them. They usually belong to another user or to the system."
        case .readError: "Reading them failed, or they changed while being scanned."
        }
    }

    /// Ne işe yarar / What helps
    public var helpKey: String {
        switch self {
        case .privacy:
            "Full Disk Access may open many of them. Some places stay closed to every app."
        case .filePermission:
            "Full Disk Access does not change file permissions. For a folder of your own, check Get Info in Finder."
        case .readError: "Scan again. If it fails again, check the disk with Disk Utility."
        }
    }

    init?(_ flags: NodeFlags) {
        if flags.contains(.privacyDenied) {
            self = .privacy
        } else if flags.contains(.permissionDenied) {
            self = .filePermission
        } else if flags.contains(.readFailed) {
            self = .readError
        } else {
            return nil
        }
    }
}

/// Okunamayan klasörler, nedene göre. Sayıların hepsi tutulur; yollar yol sırasında ve her
/// neden için sınırlıdır. Boyutları bilinmez ve tahmin edilmez.
///
/// The folders that could not be read, by reason. All are counted; the paths are in path order
/// and limited for each reason. Their sizes are not known and not estimated.
public struct UnreadFolders: Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: NodeID
        public let path: String
    }

    public static let listLimit = 1_000

    public private(set) var count = 0
    /// Okunamayan dosyalar ve türü öğrenilemeyen öğeler; listelenmez, sayılır
    /// Unread files and items of unknown type; counted, not listed
    public private(set) var otherCount = 0
    private var otherReasons: Set<UnreadReason> = []
    private var counts: [UnreadReason: Int] = [:]
    private var listed: [UnreadReason: [Entry]] = [:]
    /// Listedekiler ve üst klasörleri / Those listed and the folders above them
    private var listedPaths: Set<String> = []

    public init() {}

    /// Eksik boyut yukarı doğru işaretlendiği için yalnızca işaretli klasörlere girmek yeter.
    /// A missing size is marked upwards, so only the marked folders have to be entered.
    public init(in tree: some TreeReading, limit: Int = listLimit) {
        var pending = [tree.root]
        while let folder = pending.popLast() {
            let flags = tree.flags(of: folder)
            if let reason = UnreadReason(flags) {
                count += 1
                counts[reason, default: 0] += 1
                if listed[reason, default: []].count < limit {
                    let path = tree.path(of: folder)
                    listed[reason, default: []].append(Entry(id: folder, path: path))
                    note(path)
                }
            }
            var marked: [NodeID] = []
            for child in tree.children(of: folder) {
                let flags = tree.flags(of: child)
                if flags.contains(.directory) {
                    if flags.contains(.sizeIsLowerBound) {
                        marked.append(child)
                    }
                } else if let reason = UnreadReason(flags) {
                    otherCount += 1
                    otherReasons.insert(reason)
                }
            }
            // Yığın sondan alınır: ada göre tersten konur / Taken from the end: pushed reversed
            pending += marked.map { (node: $0, name: tree.name(of: $0)) }
                .sorted { $1.name.utf8.lexicographicallyPrecedes($0.name.utf8) }
                .map(\.node)
        }
    }

    private mutating func note(_ path: String) {
        var path = path[...]
        // Bilinen bir üst klasörde durulur / Stops at a folder already noted
        while listedPaths.insert(String(path)).inserted, path != "/",
            let slash = path.lastIndex(of: "/")
        {
            path = slash == path.startIndex ? "/" : path[..<slash]
        }
    }

    /// Bu yol ya da altındaki bir klasör listede mi
    /// Whether this path, or a folder below it, is in the list
    public func lists(atOrBelow path: String) -> Bool {
        listedPaths.contains(path)
    }

    /// Listede klasörü olan nedenler / The reasons that have folders
    public var reasons: [UnreadReason] {
        UnreadReason.allCases.filter { count(of: $0) > 0 }
    }

    /// Bu nedenle okunamayan bir şey var mı / Whether anything was unread for this reason
    public func has(_ reason: UnreadReason) -> Bool {
        count(of: reason) > 0 || otherReasons.contains(reason)
    }

    public func count(of reason: UnreadReason) -> Int {
        counts[reason] ?? 0
    }

    public func entries(of reason: UnreadReason) -> [Entry] {
        listed[reason] ?? []
    }

    /// Sınır yüzünden listelenmeyenler / Those left out by the limit
    public func unlisted(of reason: UnreadReason) -> Int {
        count(of: reason) - entries(of: reason).count
    }
}

/// "Taramada görülemeyen" alanın bu sonuçta olası nedenleri. Hiçbirinin payı bilinmez.
/// The likely reasons for the space "not seen by the scan" in this result. No share is known.
public enum NotSeenReason: Hashable, Sendable, CaseIterable {
    case privacyFolders, permissionFolders, failedFolders, changedDuringScan
    case snapshots, fileSystemData

    public var labelKey: String {
        switch self {
        case .privacyFolders: "places macOS keeps private"
        case .permissionFolders: "places your account may not read"
        case .failedFolders: "places that could not be read or changed during the scan"
        case .changedDuringScan: "space that came into use during the scan"
        case .snapshots: "snapshots, if the disk has any"
        case .fileSystemData: "data of the file system itself"
        }
    }

    /// Blok paylaşımı nedeniyle "en az" yazıldığında / When "at least" is written for shared blocks
    public static let atLeastKey =
        "It says “at least” because files that share blocks may be counted more than once in what was found."

    public static func likely(unread: UnreadFolders, usedChange: Int64) -> [NotSeenReason] {
        var result: [NotSeenReason] = []
        if unread.has(.privacy) {
            result.append(.privacyFolders)
        }
        if unread.has(.filePermission) {
            result.append(.permissionFolders)
        }
        if unread.has(.readError) {
            result.append(.failedFolders)
        }
        // Azalan kullanım farkı küçültür, neden olamaz
        // A fall in use makes the difference smaller and cannot be its reason
        if usedChange > 0 {
            result.append(.changedDuringScan)
        }
        return result + [.snapshots, .fileSystemData]
    }
}
