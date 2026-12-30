import Foundation
import Testing

@testable import BrowseCore

/// Testin kendi ayar alanı; uygulamanınkine dokunulmaz
/// A preference domain of the test's own; that of the app is not touched
@MainActor
private final class Domain {
    // Geçici klasörde bir dosya: ~/Library/Preferences'ta iz kalmaz
    // A file in the temporary folder: nothing is left in ~/Library/Preferences
    let name = FileManager.default.temporaryDirectory
        .appending(path: "language-setting-tests-\(UUID().uuidString)").path
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(atPath: name + ".plist")
    }

    var stored: [String]? {
        defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String]
    }

    func setting() -> LanguageSetting {
        LanguageSetting(defaults: defaults, domain: name)
    }
}

/// Genel alandaki sistem dil sırası bir seçim değildir
/// The system's order of languages in the global domain is not a choice
@MainActor @Test func withoutAKeyOfItsOwnTheAppFollowsTheSystem() {
    let domain = Domain()
    #expect(domain.defaults.stringArray(forKey: "AppleLanguages") != nil)
    let setting = domain.setting()
    #expect(setting.choice == .system)
    #expect(!setting.needsRestart)
}

@MainActor @Test(arguments: [(LanguageChoice.turkish, "tr"), (.english, "en")])
func aChoiceIsStoredAndSystemRemovesIt(choice: LanguageChoice, code: String) {
    let domain = Domain()
    let setting = domain.setting()
    setting.choose(choice)
    #expect(domain.stored == [code])
    #expect(setting.choice == choice)
    #expect(setting.needsRestart)
    #expect(domain.setting().choice == choice)

    setting.choose(.system)
    #expect(domain.stored == nil)
    #expect(setting.choice == .system)
    #expect(!setting.needsRestart)
}

@MainActor @Test func goingBackToTheChoiceAtLaunchNeedsNoRestart() {
    let domain = Domain()
    domain.defaults.set(["en"], forKey: "AppleLanguages")
    let setting = domain.setting()
    #expect(setting.choice == .english)
    setting.choose(.turkish)
    #expect(setting.needsRestart)
    setting.choose(.english)
    #expect(!setting.needsRestart)
}

@MainActor @Test func aKeyForALanguageTheAppLacksIsRemovedAtLaunch() {
    let domain = Domain()
    domain.defaults.set(["de"], forKey: "AppleLanguages")
    let setting = domain.setting()
    #expect(setting.choice == .system)
    #expect(domain.stored == nil)
}

/// Sistem Ayarları aynı anahtarı bölge ekiyle yazabilir
/// System Settings writes the same key, possibly with a region
@MainActor @Test func aChoiceMadeInSystemSettingsIsShown() {
    let domain = Domain()
    let setting = domain.setting()
    domain.defaults.set(["tr-TR", "en-TR"], forKey: "AppleLanguages")
    setting.refresh()
    #expect(setting.choice == .turkish)
    #expect(setting.needsRestart)
    domain.defaults.removeObject(forKey: "AppleLanguages")
    setting.refresh()
    #expect(setting.choice == .system)
    #expect(!setting.needsRestart)
}

@MainActor
@Test(arguments: [
    (["en-GB"], LanguageChoice.english),
    (["tr"], .turkish),
    (["de", "tr"], .turkish),
    (["de"], .system),
    ([], .system),
])
func theFirstLanguageTheAppHasCounts(languages: [String], choice: LanguageChoice) {
    #expect(LanguageChoice(languages: languages) == choice)
}

@Test func eachLanguageIsWrittenInItsOwn() {
    #expect(LanguageChoice.turkish.ownName == "Türkçe")
    #expect(LanguageChoice.english.ownName == "English")
    #expect(LanguageChoice.system.ownName == nil)
}
