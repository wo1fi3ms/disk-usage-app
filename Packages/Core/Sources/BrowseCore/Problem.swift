import Darwin
import ScanCore

/// Liste yerine gösterilen durum: ne olduğu ve ne yapılacağı. Metinler uygulamanın kataloğunda,
/// anahtarları burada.
///
/// A state shown instead of the list: what happened and what to do. The texts are in the app's
/// catalog, their keys here.
public enum Problem: Equatable, Sendable {
    case notAFolder
    case folderGone
    case diskEjected
    case diskRenamed
    case networkVolume
    case memoryLimit
    case stuckWorkers
    case downloadsNotOff
    /// Konum açılamadı (`errno`) / The location could not be opened (`errno`)
    case cannotOpen(code: Int32)
    case scanFailed(code: Int32)
    case emptyFolder
    /// Kökün kendisi okunamadı / The root itself could not be read
    case permissionDenied
    case privacyDenied
    case unreadable
    /// Klasör iCloud'da, listelenmedi / The folder is in iCloud and was not listed
    case notDownloaded

    public var titleKey: String {
        switch self {
        case .notAFolder: "That is not a folder"
        case .folderGone: "The folder is no longer there"
        case .diskEjected: "The disk was ejected"
        case .diskRenamed: "The disk was renamed"
        case .networkVolume: "Network disks are not scanned"
        case .memoryLimit: "Too much to hold in memory"
        case .stuckWorkers: "Earlier scans are still waiting"
        case .downloadsNotOff: "Scanning is not safe right now"
        case .cannotOpen: "The folder cannot be opened"
        case .scanFailed: "The scan stopped"
        case .emptyFolder: "This folder is empty"
        case .permissionDenied, .privacyDenied, .unreadable: "Nothing could be read"
        case .notDownloaded: "This folder is in iCloud"
        }
    }

    public var adviceKey: String {
        switch self {
        case .notAFolder:
            "Drop a folder or a disk, or use Choose Folder."
        case .folderGone:
            "It was moved, renamed or deleted. Choose it again where it is now."
        case .diskEjected:
            "Its results were discarded. Connect the disk again and scan it."
        case .diskRenamed:
            "Its results were discarded. Scan it again under its new name."
        case .networkVolume:
            "This version scans disks of this Mac only. Choose a folder on a local disk."
        case .memoryLimit:
            "There are too many items to scan at once. Choose a smaller folder."
        case .stuckWorkers:
            "A disk is not answering. Wait a moment and try again, or disconnect that disk."
        case .downloadsNotOff:
            "Downloads of iCloud files could not be turned off. Quit and open the app again."
        case .cannotOpen:
            "Check that the disk is connected and the folder can be opened, then try again."
        case .scanFailed:
            "Try again. If it stops again, choose a smaller folder."
        case .emptyFolder:
            "There is nothing to measure. Choose another folder."
        case .permissionDenied:
            "Your account has no permission to read it. Choose a folder you can open."
        case .privacyDenied:
            "macOS keeps it private from this app. Access settings may open it; some places stay closed to every app."
        case .unreadable:
            "Reading it failed. Check the disk, then try again."
        case .notDownloaded:
            "It is not on this Mac and nothing was downloaded. Download it in Finder to scan it."
        }
    }

    /// Aynı konumu yeniden taramak anlamlı mı / Whether scanning the same location again can help
    public var canRetry: Bool {
        switch self {
        case .stuckWorkers, .cannotOpen, .scanFailed, .emptyFolder, .permissionDenied,
            .privacyDenied, .unreadable, .notDownloaded:
            true
        case .notAFolder, .folderGone, .diskEjected, .diskRenamed, .networkVolume, .memoryLimit,
            .downloadsNotOff:
            false
        }
    }

    public var errorCode: Int32? {
        switch self {
        case .cannotOpen(let code), .scanFailed(let code): code == 0 ? nil : code
        default: nil
        }
    }

    /// İptal bir durum değildir; `nil` / A cancel is not a state; `nil`
    public init?(_ error: ScanError) {
        switch error {
        case .cancelled: return nil
        case .downloadPolicyNotInEffect: self = .downloadsNotOff
        case .tooManyStuckWorkers: self = .stuckWorkers
        case .treeTooLarge: self = .memoryLimit
        case .locationUnavailable(let code):
            switch code {
            case ENOENT: self = .folderGone
            case ENOTDIR: self = .notAFolder
            case ENXIO, ENODEV: self = .diskEjected
            // Kök hiç açılamadıysa da neden izindir / The reason is access also if the root
            // could not even be looked at
            case EPERM: self = .privacyDenied
            case EACCES: self = .permissionDenied
            default: self = .cannotOpen(code: code)
            }
        case .systemFailure(let code):
            self = code == ENOMEM ? .memoryLimit : .scanFailed(code: code)
        case .itemChanged, .accessReleased: self = .scanFailed(code: 0)
        }
    }

    /// Kökte hiçbir şey yoksa nedeni; bir şey varsa `nil`
    /// Why the root holds nothing; `nil` if it holds something
    public init?(emptyRootOf tree: some TreeReading) {
        guard tree.children(of: tree.root).isEmpty else {
            return nil
        }
        let flags = tree.flags(of: tree.root)
        if flags.contains(.privacyDenied) {
            self = .privacyDenied
        } else if flags.contains(.permissionDenied) {
            self = .permissionDenied
        } else if flags.contains(.notLocal) {
            self = .notDownloaded
        } else if flags.contains(.readFailed) {
            self = .unreadable
        } else {
            self = .emptyFolder
        }
    }
}
