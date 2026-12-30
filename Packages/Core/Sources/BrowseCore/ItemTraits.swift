import ScanCore

/// Listede ya da ayrıntı panelinde yazıyla söylenmesi gereken bir durum. Metinler uygulamanın
/// kataloğundadır; anahtarlar İngilizce cümlelerdir ve burada durur, böylece her durumun iki
/// dilde de karşılığı olduğu test edilir.
///
/// A state the list or the detail panel has to put into words. The texts are in the app's
/// catalog; the keys are English sentences and live here, so that a test can check that every
/// state has both languages.
public enum ItemState: Hashable, Sendable, CaseIterable {
    case permissionDenied
    case privacyDenied
    case readFailed
    /// Kendisi okundu ama altında okunamayan bir şey var
    /// Read itself, but something below it could not be
    case partlyRead
    case notLocal
    /// İlk sırada olmayan sabit bağ / A hard link that does not sort first
    case hardLinkElsewhere
    case hardLink
    /// Başka yerde sayılan saf kopya / A pure copy, counted elsewhere
    case copyElsewhere
    /// Firmlink üzerinden başka yerde sayıldı / Counted elsewhere through a firmlink
    case countedElsewhere
    case mayShareBlocks
    case otherSystemData
    case separateVolume

    /// Satırda adın yanında; `otherSystemData` için satırın adı
    /// Next to the name in a row; for `otherSystemData` the name of the row
    public var shortKey: String {
        switch self {
        case .permissionDenied, .privacyDenied, .readFailed: "could not be read"
        case .partlyRead: "partly read"
        case .notLocal: "in iCloud"
        case .hardLinkElsewhere: "hard link, counted elsewhere"
        case .hardLink: "hard link"
        case .copyElsewhere: "copy, counted elsewhere"
        case .countedElsewhere: "counted elsewhere"
        case .mayShareBlocks: "may share blocks"
        // Satırın adı olarak gösterilir / Shown as the name of the row
        case .otherSystemData: "Other system data"
        case .separateVolume: "separate volume"
        }
    }

    /// Ayrıntı panelinde, ne olduğunu ve ne anlama geldiğini söyler
    /// In the detail panel; says what it is and what it means
    public var explanationKey: String {
        switch self {
        case .permissionDenied:
            "Could not be read: your account has no permission."
        case .privacyDenied:
            "Could not be read: macOS keeps it private from this app."
        case .readFailed:
            "Could not be read, or it changed during the scan."
        case .partlyRead:
            "Parts of it could not be read, so the size is a minimum."
        case .notLocal:
            "In iCloud and not fully on this Mac. Nothing was downloaded."
        case .hardLinkElsewhere:
            "A hard link. Its size is counted under another name."
        case .hardLink:
            "Has more than one hard link. Its size is counted here only."
        case .copyElsewhere:
            "It shares its blocks with another copy, where the size is counted. Removing it frees little or nothing."
        case .countedElsewhere:
            "Already counted in another folder of this disk."
        case .mayShareBlocks:
            "May share blocks with other files, so removing it can free less."
        case .otherSystemData:
            "Data of the system that no other folder here leads to."
        case .separateVolume:
            "Another volume is attached here. It is not part of this scan."
        }
    }
}

/// Öğenin türü / The kind of an item
public enum ItemKind: Hashable, Sendable, CaseIterable {
    case disk, folder, file, application, package, symbolicLink, other

    public var labelKey: String {
        switch self {
        case .disk: "Disk"
        case .folder: "Folder"
        case .file: "File"
        case .application: "Application"
        case .package: "Package"
        case .symbolicLink: "Symbolic link"
        case .other: "Special item"
        }
    }

    init(flags: NodeFlags, name: String) {
        if flags.contains(.directory) {
            if flags.contains(.package) {
                self = name.lowercased().hasSuffix(".app") ? .application : .package
            } else {
                self = .folder
            }
        } else if flags.contains(.symbolicLink) {
            self = .symbolicLink
        } else if flags.contains(.special) {
            self = .other
        } else {
            self = .file
        }
    }
}

extension ItemState {
    /// Bayraklardan gelen durumlar, önem sırasıyla / The states of the flags, the weightiest first
    static func states(of flags: NodeFlags) -> [ItemState] {
        var result: [ItemState] = []
        if flags.contains(.privacyDenied) {
            result.append(.privacyDenied)
        }
        if flags.contains(.permissionDenied) {
            result.append(.permissionDenied)
        }
        if flags.contains(.readFailed) {
            result.append(.readFailed)
        }
        if flags.contains(.notLocal) {
            result.append(.notLocal)
        }
        if result.isEmpty, flags.contains(.sizeIsLowerBound) {
            result.append(.partlyRead)
        }
        if flags.contains(.otherSystemData) {
            result.append(.otherSystemData)
        } else if flags.contains(.mountPoint) {
            result.append(.separateVolume)
        }
        if flags.contains(.countedAsCopy) {
            result.append(.copyElsewhere)
        } else if flags.contains(.hardLink) {
            result.append(flags.contains(.countedElsewhere) ? .hardLinkElsewhere : .hardLink)
        } else if flags.contains(.countedElsewhere) {
            result.append(.countedElsewhere)
        }
        // Kopyanın cümlesi bunu da söyler / The sentence of a copy says this already
        if flags.contains(.mayShareBlocks), !flags.contains(.countedAsCopy) {
            result.append(.mayShareBlocks)
        }
        return result
    }
}

/// Eksik okumanın deseni: hiç okunmayan sık, kısmen okunan seyrek taralıdır. İkisi renk olmadan da
/// ayrılır.
///
/// The pattern of a missing reading: what was not read at all is hatched closely, what was partly
/// read faintly. The two differ without colour too.
public enum UnreadPattern: Hashable, Sendable {
    case notRead
    case partlyRead

    public init?(_ states: [ItemState]) {
        if states.contains(where: {
            [.permissionDenied, .privacyDenied, .readFailed].contains($0)
        }) {
            self = .notRead
        } else if states.contains(.partlyRead) {
            self = .partlyRead
        } else {
            return nil
        }
    }
}
