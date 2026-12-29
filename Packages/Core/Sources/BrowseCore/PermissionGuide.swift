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

    public var stepKeys: [String] {
        let restart = "macOS may ask for your password, and ask you to quit and reopen the app."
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
            "If macOS offers Choose Folder, pick the protected folders to measure. The rest stays protected.",
            "To give access to everything instead, click Bypass System Protections and confirm. That also lets an app change and delete all your files.",
            restart,
        ]
    }
}

/// İlk bütün disk taramasından önceki açıklama gösterildi mi
/// Whether the explanation before the first scan of a whole disk has been shown
public struct IntroMemory: Sendable {
    public var wasShown: @Sendable () -> Bool
    public var markShown: @Sendable () -> Void

    public init(wasShown: @escaping @Sendable () -> Bool, markShown: @escaping @Sendable () -> Void)
    {
        self.wasShown = wasShown
        self.markShown = markShown
    }

    private static let key = "permissionIntroShown"

    public static let userDefaults = IntroMemory(
        wasShown: { UserDefaults.standard.bool(forKey: key) },
        markShown: { UserDefaults.standard.set(true, forKey: key) })
}
