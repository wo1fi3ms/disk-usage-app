import Darwin
import Foundation
import ScanCore

/// Bir dosya sisteminde tek bir öğe / One item of a file system
struct FileKey: Hashable {
    var device: Int32
    var inode: UInt64
}

/// Çalışan bir uygulama paketinin kimliği. macOS indirilen bir uygulamayı rastgele yerdeki salt
/// okunur bir görünümden (`nullfs`) çalıştırabilir: inode aynı kalır, aygıt numarası değişir.
///
/// The identity of a running application bundle. macOS may run a downloaded application from a
/// read-only view at a random place (`nullfs`): the inode stays the same, the device number does
/// not.
struct ApplicationIdentity: Hashable {
    var key: FileKey
    /// Böyle bir görünümden çalışıyor / Runs from such a view
    var isTranslocated = false

    init(key: FileKey, isTranslocated: Bool = false) {
        self.key = key
        self.isTranslocated = isTranslocated
    }

    init?(path: String) {
        var status = stat()
        var volume = statfs()
        guard stat(path, &status) == 0, statfs(path, &volume) == 0 else {
            return nil
        }
        key = ItemStatus(status).key
        let isView = withUnsafeBytes(of: volume.f_fstypename) { $0.starts(with: "nullfs".utf8) }
        isTranslocated = isView || path.contains("/AppTranslocation/")
    }

    /// Asıl paketin aygıtı bilinmediğinde inode yeter; başka bir birimde rastlantıyla aynı olan
    /// öğe de korunmuş olur.
    /// Where the device of the original is not known, the inode is enough; an item on another
    /// volume that has the same one by chance is protected too.
    func matches(_ key: FileKey) -> Bool {
        self.key.inode == key.inode && (isTranslocated || self.key.device == key.device)
    }
}

/// Politikanın baktığı birim bilgisi / What the policy looks at in a volume
struct VolumeFacts {
    var mountPoint: String
    var fileSystem: String
    /// Aynı yere bağlanan başka bir diski ayırır / Tells apart another disk mounted at the same place
    var id: UUID?
    var isLocal = true
    var isReadOnly = false
    var isSnapshot = false
    var hasPersistentIDs = true
    /// `MNT_IGNORE_OWNERSHIP`
    var ignoresOwnership = false
    /// Yalnızca başlangıç diski dışında anlamlıdır / Meaningful only off the start-up disk
    var hasMacOS = false
    /// Kökünde Time Machine'in APFS düzeni var / Its root has the APFS layout of Time Machine
    var hasTimeMachine = false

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
    /// `EF_IS_SYNC_ROOT`
    var isSyncRoot = false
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
    /// Klasör yerelde olmadığı için içi okunmadı
    /// The folder is not local, so what is inside was not read
    var isUnread = false
    /// Görülen uygulama paketleri; biri okuma sürerken başlatılabilir
    /// The application bundles met; one may be started while the reading goes on
    var bundles: [FileKey] = []

    struct Tally: Equatable {
        var count = 0
        var examples: [String] = []
        /// Hepsi; onayın neyi kapsadığı buna göre bulunur
        /// All of them; they decide what a confirmation covers
        var findings: Set<String> = []

        mutating func add(_ example: String, finding: String) {
            count += 1
            findings.insert(finding)
            if examples.count < Concern.exampleLimit {
                examples.append(example)
            }
        }
    }

    /// `finding` bulguyu tekil olarak belirtir; öğenin kendisi için `""`
    /// `finding` stands for this one finding only; `""` for the item itself
    mutating func add(_ kind: Concern.Kind, _ example: String, finding: String? = nil) {
        concerns[kind, default: Tally()].add(example, finding: finding ?? example)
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
    /// Doğrudan altındaki her şey bir eşzamanlama kökü olan klasörler
    /// The folders of which every direct child is a sync root
    var syncParentKeys: Set<FileKey> = []
    /// Yalnızca kendileri korunan klasörler / Folders of which only they themselves are protected
    var protectedFolders: Set<FileKey> = []
    /// İçindekilerle birlikte korunan klasörler / Folders protected with their contents
    var keychainsKey: FileKey?
    var trashKeys: Set<FileKey> = []
    var allowedPlaces: [AllowedPlace] = []
    /// Bu uygulama: açılıştaki ve şu an aynı yolda duran paket
    /// This application: the bundle at launch and the one at that path now
    var applications: [ApplicationIdentity] = []
    var applicationPath: String?

    static let startupPlaces: [(path: [String], concern: Concern.Kind?)] = [
        (["Applications"], nil),
        (["Users", "Shared"], nil),
        (["opt", "homebrew"], .installedTools),
        (["usr", "local"], .installedTools),
    ]

    /// `~/Library` içinde: üçüncü taraf bulut klasörleri ile iCloud Drive ve uygulama klasörleri
    /// In `~/Library`: third-party cloud folders, and iCloud Drive with the folders of apps
    static let syncParents = ["CloudStorage", "Mobile Documents"]

    /// Diskteki adları her dilde İngilizcedir / Their names on disk are English in any language
    static let standardHomeFolders = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music",
        "Pictures", "Public", "Sites",
    ]
}
