import Darwin
import ScanCore

/// Bir dosya sisteminde tek bir öğe / One item of a file system
struct FileKey: Hashable {
    var device: Int32
    var inode: UInt64
}

/// Politikanın baktığı birim bilgisi / What the policy looks at in a volume
struct VolumeFacts {
    var mountPoint: String
    var fileSystem: String
    var isLocal = true
    var isReadOnly = false
    var isSnapshot = false
    var hasPersistentIDs = true
    /// `MNT_IGNORE_OWNERSHIP`
    var ignoresOwnership = false
    /// Yalnızca başlangıç diski dışında anlamlıdır / Meaningful only off the start-up disk
    var hasMacOS = false

    /// Taşıma yalnızca denenmiş dosya sistemlerinde açıktır
    /// Moving is on only for the file systems that were tried
    static let supportedFileSystems: Set<String> = ["apfs", "hfs"]
}

struct SyncState: Equatable {
    var isSynced = false
    var isShared = false

    mutating func add(_ other: SyncState) {
        isSynced = isSynced || other.isSynced
        isShared = isShared || other.isShared
    }
}

/// Birimin kökünden üst klasöre kadar bir klasör / A folder from the volume root to the parent
struct AncestorFacts {
    var key: FileKey
    var isPackage = false
}

/// Taşınacak öğe. Yol, açık tanıtıcıdan geri okunan yoldur.
/// The item to be moved. The path is the one read back from an open descriptor.
struct ItemFacts {
    var path: String
    var key: FileKey
    var kind: NodeKind
    var owner: uid_t
    /// `st_flags`
    var flags: UInt32 = 0
    /// Birimin kökü ilk, üst klasör son / The volume root first, the parent last
    var ancestors: [AncestorFacts]
    var isMountPoint = false
    var isLinkedFolder = false
    /// Öğenin ve üst klasörlerinin / Of the item and the folders above it
    var sync = SyncState()
    /// Ağacın bayraklarından gelen engel / A block that follows from the flags in the tree
    var scanBlock: BlockReason?

    static let systemFlags = UInt32(
        bitPattern: SF_RESTRICTED | SF_NOUNLINK | SF_IMMUTABLE | UF_DATAVAULT)
    static let lockedFlag = UInt32(UF_IMMUTABLE)
}

/// Alt ağaçta bulunanlar. Alt ağaçta engel sayılan ilk bulguda inceleme durur.
/// What was found below the item. The check stops at the first finding that blocks.
struct ContentsFacts {
    var concerns: [Concern.Kind: Tally] = [:]
    var block: BlockReason?

    struct Tally: Equatable {
        var count = 0
        var examples: [String] = []

        mutating func add(_ example: String) {
            count += 1
            if examples.count < Concern.exampleLimit {
                examples.append(example)
            }
        }
    }

    mutating func add(_ kind: Concern.Kind, _ example: String) {
        concerns[kind, default: Tally()].add(example)
    }
}

/// Kullanıcının evi, izinli yerler ve bu uygulama
/// The user's home, the allowed places and this application
struct PlaceFacts {
    /// Başlangıç diskindeki izinli yer / An allowed place on the start-up disk
    struct AllowedPlace {
        var path: [String]
        var key: FileKey
        var concern: Concern.Kind?
    }

    var userID: uid_t
    var homePath: String
    var homeKey: FileKey
    var libraryKey: FileKey?
    var cloudStorageKey: FileKey?
    /// Yalnızca kendileri korunan klasörler / Folders of which only they themselves are protected
    var protectedFolders: Set<FileKey> = []
    /// İçindekilerle birlikte korunan klasörler / Folders protected with their contents
    var keychainsKey: FileKey?
    var trashKeys: Set<FileKey> = []
    var allowedPlaces: [AllowedPlace] = []
    var applicationKey: FileKey?

    static let startupPlaces: [(path: [String], concern: Concern.Kind?)] = [
        (["Applications"], nil),
        (["Users", "Shared"], nil),
        (["opt", "homebrew"], .installedTools),
        (["usr", "local"], .installedTools),
    ]

    /// Diskteki adları her dilde İngilizcedir / Their names on disk are English in any language
    static let standardHomeFolders = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music",
        "Pictures", "Public", "Sites",
    ]
}
