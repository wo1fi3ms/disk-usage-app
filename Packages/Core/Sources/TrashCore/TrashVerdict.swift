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
        /// Öğe diğer aygıtlardan da kalkar, ya da bunun olmayacağı söylenemiyor
        /// The item also disappears from other devices, or this cannot be ruled out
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
    /// Bulunanların tamamı; öğenin kendisi için `""`
    /// Everything that was found; `""` for the item itself
    let findings: Set<String>

    public static let exampleLimit = 5

    package init(kind: Kind, count: Int, examples: [String]) {
        self.init(kind: kind, count: count, examples: examples, findings: Set(examples))
    }

    init(kind: Kind, count: Int, examples: [String], findings: Set<String>) {
        self.kind = kind
        self.count = count
        self.examples = Array(examples.prefix(Self.exampleLimit))
        self.findings = findings
    }

    /// Yalnızca gösterilenlere bakar / Looks only at what is shown
    public static func == (first: Concern, second: Concern) -> Bool {
        first.kind == second.kind && first.count == second.count
            && first.examples == second.examples
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(count)
        hasher.combine(examples)
    }

    /// Kullanıcının onayladığı bu neden, taşımadan hemen önce bulunanı da kapsıyor mu. Sayı
    /// yetmez: aynı türden başka bir bulgu onaylanmış olmaz.
    /// Whether this reason, as confirmed by the user, also covers what is found just before the
    /// move. The number is not enough: another finding of the same kind was not confirmed.
    func covers(_ found: Concern) -> Bool {
        kind == found.kind && findings.isSuperset(of: found.findings)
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
    /// Eşzamanlanan bir alanın kökü: iCloud Drive, bir bulut klasörünün kendisi ya da bunların
    /// durduğu klasör
    /// The root of a synced area: iCloud Drive, a cloud folder itself, or the folder of these
    case syncRoot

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
    /// Harici birimde yedek, yedek taşıyan klasör ya da bir Time Machine diski
    /// A backup on an external volume, a folder holding one, or a Time Machine disk
    case backup

    // Öğe / Item
    case notOwned
    case systemProtected
    /// Kullanıcı önce Finder'da kilidini açmalıdır / The user has to unlock it in Finder first
    case locked
    /// Birden çok yolu olan klasör (HFS+) / A folder with more than one path (HFS+)
    case linkedFolder
    /// Yönetici olarak tarama buldu; o tarama yalnızca bakar
    /// Found by the administrator scan, which only looks
    case readByHelper

    // İçerik; yollar öğeye göredir / Contents; paths are relative to the item
    case containsMountPoint(String)
    case containsProtectedFolder(String)
    case containsThisApplication
    case containsLinkedFolder(String)
    case containsSyncRoot(String)
    case containsItemsReadByHelper(String)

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
    /// Bu uygulamanın kendisi bulunamadı, bu yüzden korunamaz
    /// This application itself was not found, so it cannot be protected
    case applicationNotFound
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
