import Foundation

/// Uygulamanın dili: sistemin dil sırası ya da katalogdaki iki dilden biri
/// The language of the app: the system's order of languages, or one of the two of the catalog
public enum LanguageChoice: String, CaseIterable, Sendable {
    case system
    case turkish = "tr"
    case english = "en"

    /// Her dil kendi dilinde yazılır; `system` için yoktur, o çevrilir
    /// Each language is written in its own language; `system` has none, it is translated
    public var ownName: String? {
        switch self {
        case .system: nil
        case .turkish: "Türkçe"
        case .english: "English"
        }
    }

    /// `AppleLanguages` değerinden: uygulamada bulunan ilk dil; hiçbiri yoksa `system`
    /// From a value of `AppleLanguages`: the first language the app has; `system` if it has none
    public init(languages: [String]?) {
        let codes = (languages ?? []).map { Locale.Language(identifier: $0).languageCode }
        self =
            codes.lazy.compactMap { code in
                code.flatMap { LanguageChoice(rawValue: $0.identifier) }
            }.first ?? .system
    }
}

/// Dil seçimi, uygulamanın kendi ayar alanındaki `AppleLanguages` anahtarıdır; Sistem Ayarları da
/// uygulamaya dil verirken aynı anahtarı yazar. Okurken yalnızca o alana bakılır: genel alanda
/// sistemin dil sırası durur ve seçim sayılmamalıdır. Değişiklik uygulama yeniden açılınca geçer.
///
/// The choice of language is the `AppleLanguages` key in the app's own preference domain; System
/// Settings writes the same key when it gives the app a language. Only that domain is read: the
/// global one holds the system's order of languages, which is not a choice. A change applies when
/// the app is opened again.
@MainActor
@Observable
public final class LanguageSetting {
    public static let key = "AppleLanguages"

    public private(set) var choice: LanguageChoice
    /// Uygulamanın açıldığı andaki seçim; koşan uygulama bununla çizilir
    /// The choice at launch; the running app is drawn with it
    @ObservationIgnored private let atLaunch: LanguageChoice
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let domain: String

    /// `domain`, `defaults`'un yazdığı ayar alanının adıdır (uygulamada paket kimliği)
    /// `domain` names the preference domain `defaults` writes to (the bundle identifier in the app)
    public init(defaults: UserDefaults, domain: String) {
        self.defaults = defaults
        self.domain = domain
        let stored = Self.stored(defaults, domain)
        choice = stored
        atLaunch = stored
        // Uygulamada olmayan bir dil için kalmış anahtar, "Sistem" görünürken sistemin dilini
        // ezerdi ve seçimle kaldırılamazdı
        // A key left over for a language the app does not have would override the system's
        // language while "System" is shown, and choosing could not remove it
        if stored == .system, defaults.persistentDomain(forName: domain)?[Self.key] != nil {
            defaults.removeObject(forKey: Self.key)
        }
    }

    /// Seçim açılıştakinden farklı: uygulama yeniden açılmalı
    /// The choice differs from the one at launch: the app has to be opened again
    public var needsRestart: Bool {
        choice != atLaunch
    }

    public func choose(_ new: LanguageChoice) {
        guard new != choice else {
            return
        }
        if new == .system {
            defaults.removeObject(forKey: Self.key)
        } else {
            defaults.set([new.rawValue], forKey: Self.key)
        }
        choice = new
    }

    /// Sistem Ayarları'nda yapılan değişikliği alır / Takes over a change made in System Settings
    public func refresh() {
        let stored = Self.stored(defaults, domain)
        if stored != choice {
            choice = stored
        }
    }

    private static func stored(_ defaults: UserDefaults, _ domain: String) -> LanguageChoice {
        LanguageChoice(languages: defaults.persistentDomain(forName: domain)?[key] as? [String])
    }
}
