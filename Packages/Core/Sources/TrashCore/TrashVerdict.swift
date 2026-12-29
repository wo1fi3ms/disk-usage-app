import Darwin

/// Bir öğenin Çöp Sepeti'ne taşınıp taşınamayacağı / Whether an item may be moved to the Trash
public enum TrashVerdict: Hashable, Sendable {
    /// Olağan onay yeter / The ordinary confirmation is enough
    case allowed
    /// Olağan onaydan önce nedenler kullanıcıya gösterilmelidir; hiç boş değildir
    /// The reasons have to be shown to the user before the confirmation; never empty
    case needsConfirmation([Concern])
    case blocked(BlockReason)
}

/// Ek onay nedeni, bulunan sayısı ve ilk örnekleriyle
/// A reason for extra confirmation, with how many were found and the first examples
public struct Concern: Hashable, Sendable {
    /// Gösterim sırasındadır / In the order they are listed
    public enum Kind: Int, CaseIterable, Hashable, Sendable {
        /// Öğe diğer aygıtlardan da kalkar / The item also disappears from other devices
        case synced
        /// Eşzamanlanan öğe başkalarıyla paylaşılıyor / The synced item is shared with others
        case sharedWithOthers
        /// Fotoğraf ve videoların tamamını taşıyabilir / May hold all photos and videos
        case photoLibrary
        /// Örnekler uygulama adlarıdır / The examples are names of applications
        case runningApplication
        /// Yedek ya da bir yedeğin içi / A backup, or inside one
        case backup
        /// Ev kökünde nokta ile başlayan öğe: gizli ayar, anahtar ya da kimlik bilgisi
        /// An item starting with a dot at the home root: hidden settings, keys or credentials
        case hiddenHomeItem
        /// `~/Library` içinde ikinci düzey ve altı / Second level and below in `~/Library`
        case insideLibrary
        /// `/opt/homebrew` ya da `/usr/local` içi / Inside `/opt/homebrew` or `/usr/local`
        case installedTools
        /// Birim sahipliği yok sayıyor / The volume ignores ownership
        case unknownOwner
        /// Alt ağaçta sistemin koruduğu öğe / An item below that the system protects
        case systemProtected
        /// Alt ağaçta kilitli öğe / A locked item below
        case locked
        /// Alt ağaçta okunamayan bölüm / A part below that could not be read
        case unreadable
    }

    public let kind: Kind
    public let count: Int
    /// En çok `exampleLimit` ad ya da öğeye göre yol / At most `exampleLimit` names, or paths
    /// relative to the item
    public let examples: [String]

    public static let exampleLimit = 5

    package init(kind: Kind, count: Int, examples: [String]) {
        self.kind = kind
        self.count = count
        self.examples = Array(examples.prefix(Self.exampleLimit))
    }

    /// Kullanıcının onayladığı bu neden, taşımadan hemen önce bulunanı da kapsıyor mu
    /// Whether this reason, as confirmed by the user, also covers what is found just before
    /// the move
    func covers(_ found: Concern) -> Bool {
        guard kind == found.kind, count >= found.count else {
            return false
        }
        // Bunlar adıyla onaylanır / These are confirmed by name
        let isNamed = kind == .runningApplication || kind == .photoLibrary
        return !isNamed || Set(examples).isSuperset(of: found.examples)
    }
}

public enum BlockReason: Hashable, Sendable {
    // Konum / Location
    /// İzin listesinde yok / Not on the allow list
    case outsideAllowedLocations
    case volumeRoot
    case mountPoint
    case firmlink
    /// Data biriminin firmlink'lerle ulaşılmayan bölümü / The part of the Data volume that no
    /// firmlink leads to
    case otherSystemData
    /// Taranan konumun kendisi / The scanned location itself
    case scannedLocation
    /// Ev, evdeki standart klasör ya da izinli yerin kendisi
    /// The home folder, a standard folder in it, or an allowed place itself
    case protectedFolder
    /// `~/Library`'nin doğrudan alt klasörü / A direct child of `~/Library`
    case libraryFolder
    case keychains
    case alreadyInTrash
    case insidePackage
    case thisApplication

    // Birim / Volume
    case networkVolume
    case readOnlyVolume
    /// Kalıcı kimlik yok ya da denenmemiş dosya sistemi
    /// No persistent ids, or a file system that was not tried
    case unsupportedVolume
    /// macOS'in kendi birimi ya da anlık görüntü / A volume of macOS itself, or a snapshot
    case systemVolume
    /// Harici birimde macOS kurulu; tamamı salt görüntülenir
    /// macOS is installed on the external volume; all of it is view only
    case macOSInstallation
    /// Harici birimin kökündeki `Library`, `System`, `Users` ya da noktalı klasör
    /// `Library`, `System`, `Users` or a dot item at the root of an external volume
    case externalSystemFolder
    /// Harici birimde yedek ya da yedek taşıyan klasör
    /// A backup on an external volume, or a folder holding one
    case backup

    // Öğe / Item
    case notOwned
    case systemProtected
    /// Kullanıcı önce Finder'da kilidini açmalıdır / The user has to unlock it in Finder first
    case locked
    /// Birden çok yolu olan klasör (HFS+) / A folder with more than one path (HFS+)
    case linkedFolder

    // İçerik; yollar öğeye göredir / Contents; paths are relative to the item
    case containsMountPoint(String)
    case containsProtectedFolder(String)
    case containsThisApplication
    case containsLinkedFolder(String)

    /// Denetlenemeyen öğe taşınmaz / An item that cannot be checked is not moved
    case notVerified(InspectionFailure)
}

/// Öğenin neden denetlenemediği / Why an item could not be checked
public enum InspectionFailure: Error, Hashable, Sendable {
    /// Taramada görülen öğe ya da üst klasörü artık başka bir şey
    /// The item, or its parent, is no longer the one the scan saw
    case changedSinceScan
    case missing
    case symbolicLinkInPath
    case permissionDenied
    case pathTooLong
    /// Yol, öğenin biriminin içinde görünmüyor / The path does not appear to be in the volume
    case unexpectedLocation
    /// Kira bırakılmış ya da ağacın konumu için değil
    /// The lease was released, or is not for the location of the tree
    case accessEnded
    case downloadPolicyNotInEffect
    case systemError(code: Int32)

    init(code: Int32) {
        self =
            switch code {
            case ENOENT, ENOTDIR: .missing
            case ELOOP: .symbolicLinkInPath
            case EACCES, EPERM: .permissionDenied
            case ENAMETOOLONG: .pathTooLong
            default: .systemError(code: code)
            }
    }
}
