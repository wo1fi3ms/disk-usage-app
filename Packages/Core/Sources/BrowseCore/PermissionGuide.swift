import Foundation

/// Tam Disk Erişimi rehberi: düğmenin açtığı bağlantı ve yazılı adımlar, sistem sürümüne göre.
/// Uygulama iznin verilip verilmediğini bilmez ve söylemez. Metinler uygulamanın kataloğunda.
///
/// The guide to Full Disk Access: what the button opens and the written steps, by system
/// version. The app neither knows nor says whether access was given. The texts are in the app's
/// catalog.
public struct PermissionGuide: Equatable, Sendable {
    /// 27.3 ve sonrası: sayfaya doğrudan bağlantı desteklenmiyor, klasör seçilebiliyor
    /// 27.3 and later: the link to the page is not supported, and folders can be chosen
    public let isFolderChoiceSystem: Bool

    public init(version: OperatingSystemVersion) {
        isFolderChoiceSystem = (version.majorVersion, version.minorVersion) >= (27, 3)
    }

    public static var current: PermissionGuide {
        PermissionGuide(version: ProcessInfo.processInfo.operatingSystemVersion)
    }

    public var settingsURL: URL {
        let pane = "x-apple.systempreferences:com.apple.preference.security"
        // Sabit ve geçerli bir adres / A fixed, valid address
        return URL(string: isFolderChoiceSystem ? pane : pane + "?Privacy_AllFiles")!
    }

    public var openButtonKey: String {
        isFolderChoiceSystem ? "Open Privacy & Security" : "Open Full Disk Access"
    }

    /// Bütün erişimin ne demek olduğu; her sürümde yazılır. 27.3'ten itibaren klasör seçmek
    /// bunu vermez
    /// What full access means, written on every version. From 27.3 on, choosing folders does not
    /// give it
    public var warningKey: String {
        isFolderChoiceSystem
            ? "With access to everything, an app can read, change and delete your files."
            : "With Full Disk Access an app can read, change and delete your files."
    }

    public var stepKeys: [String] {
        // macOS kapattığı uygulamayı her zaman yeniden açmaz
        // macOS does not always open the app again after quitting it
        let restart =
            "macOS may ask for your password, and ask you to quit and reopen the app. If the app does not come back, open it yourself."
        guard isFolderChoiceSystem else {
            return [
                "Turn on this app in Full Disk Access.",
                "If it is not in the list, click Add (+), choose the app and click Open.",
                restart,
            ]
        }
        return [
            "In Privacy & Security, click Full Disk Access.",
            "Click Add (+), choose this app and click Open. If it is already listed, turn it on.",
            "If macOS only asks whether to allow access, click Allow.",
            "If macOS offers Choose Folder, pick the protected folders to measure. The rest stays protected.",
            "If macOS offers Bypass System Protections, use it only to give access to everything.",
            restart,
            "To change chosen folders later, open Files & Folders and click the Info button next to the app.",
        ]
    }
}

/// İlk bütün disk taramasından önceki açıklama gösterildi mi
/// Whether the explanation before the first scan of a whole disk has been shown
public struct IntroMemory: Sendable {
    /// Başlangıç diski ve öteki diskler ayrı sayılır: bir USB belleği taramak, asıl önemli olan
    /// diskteki açıklamayı tüketmez
    /// The start-up disk and other disks count apart: scanning a USB stick does not use up the
    /// explanation for the disk where it matters
    public var wasShown: @Sendable (_ isStartupDisk: Bool) -> Bool
    public var markShown: @Sendable (_ isStartupDisk: Bool) -> Void

    public init(
        wasShown: @escaping @Sendable (Bool) -> Bool,
        markShown: @escaping @Sendable (Bool) -> Void
    ) {
        self.wasShown = wasShown
        self.markShown = markShown
    }

    private static let startupKey = "permissionIntroShown"
    private static let otherKey = "permissionIntroShownForOtherDisk"

    public static let userDefaults = IntroMemory.stored(
        read: { UserDefaults.standard.bool(forKey: $0) },
        write: { UserDefaults.standard.set(true, forKey: $0) })

    /// Kural, saklanan yerden ayrı / The rule, apart from where it is kept
    static func stored(
        read: @escaping @Sendable (String) -> Bool,
        write: @escaping @Sendable (String) -> Void
    ) -> IntroMemory {
        IntroMemory(
            wasShown: { isStartupDisk in
                // Başlangıç diskinde gören öteki disklerde yeniden görmez
                // Seen for the start-up disk, it is not shown for other disks again
                read(startupKey) || !isStartupDisk && read(otherKey)
            },
            markShown: { isStartupDisk in
                write(isStartupDisk ? startupKey : otherKey)
            })
    }
}
