import Foundation
import Testing

@testable import BrowseCore

/// Uygulamanın metin kataloğu, depodaki dosyadan
/// The app's string catalog, from the file in the repository
private struct Catalog: Decodable {
    struct Unit: Decodable {
        let state: String
        let value: String
    }
    struct Variation: Decodable {
        let stringUnit: Unit
    }
    struct Localization: Decodable {
        let stringUnit: Unit?
        let variations: [String: [String: Variation]]?

        var units: [Unit] {
            (stringUnit.map { [$0] } ?? [])
                + (variations?.values.flatMap { $0.values.map(\.stringUnit) } ?? [])
        }
    }
    struct Entry: Decodable {
        let localizations: [String: Localization]
    }

    let strings: [String: Entry]

    static func app() throws -> Catalog {
        var url = URL(filePath: #filePath)
        for _ in 0..<5 {
            url.deleteLastPathComponent()
        }
        let data = try Data(contentsOf: url.appending(path: "App/Localizable.xcstrings"))
        return try JSONDecoder().decode(Catalog.self, from: data)
    }

    func text(_ key: String, _ language: String) -> String? {
        let unit = strings[key]?.localizations[language]?.stringUnit
        return unit?.state == "translated" ? unit?.value : nil
    }
}

/// Her durum bir kez; yeni bir durum eklenince `switch` derlenmez
/// Every case once; adding a case stops the `switch` from compiling
private let problems: [Problem] = [
    .notAFolder, .folderGone, .diskEjected, .diskRenamed, .networkVolume,
    .memoryLimit, .stuckWorkers, .downloadsNotOff, .cannotOpen(code: 1), .scanFailed(code: 1),
    .emptyFolder,
    .permissionDenied, .privacyDenied, .unreadable, .notDownloaded,
]

private func isListed(_ problem: Problem) -> Bool {
    switch problem {
    case .notAFolder, .folderGone, .diskEjected, .diskRenamed, .networkVolume, .memoryLimit,
        .stuckWorkers, .downloadsNotOff, .cannotOpen, .scanFailed, .emptyFolder, .permissionDenied,
        .privacyDenied, .unreadable, .notDownloaded:
        problems.contains(problem)
    }
}

@Test func everyErrorAndEmptyStateSaysWhatToDoInBothLanguages() throws {
    let catalog = try Catalog.app()
    for problem in problems {
        #expect(isListed(problem))
        for key in [problem.titleKey, problem.adviceKey] {
            #expect(catalog.text(key, "en") == key, "\(key)")
            let turkish = catalog.text(key, "tr")
            #expect(turkish != nil && turkish != key, "\(key)")
        }
    }
}

@Test func everyStateAndKindIsNamedInBothLanguages() throws {
    let catalog = try Catalog.app()
    let keys =
        ItemState.allCases.flatMap { [$0.shortKey, $0.explanationKey] }
        + ItemKind.allCases.map(\.labelKey)
        + LengthNote.allCases.map(\.explanationKey)
        + DiskUse.Part.allCases.map(\.labelKey)
        + [
            DiskUse.Unseen.notSeen(bytes: 1, isAtLeast: false), .sharedBlocks,
        ].compactMap(\.explanationKey)
        + UnreadReason.allCases.flatMap { [$0.titleKey, $0.explanationKey, $0.helpKey] }
        + NotSeenReason.allCases.map(\.labelKey) + [NotSeenReason.atLeastKey]
        + [26, 28].flatMap { major in
            let guide = PermissionGuide(
                version: OperatingSystemVersion(
                    majorVersion: major, minorVersion: 0, patchVersion: 0))
            return guide.stepKeys + [guide.openButtonKey, PermissionGuide.fullAccessKey]
        }
    for key in keys {
        #expect(catalog.text(key, "en") == key, "\(key)")
        #expect(catalog.text(key, "tr") != nil, "\(key)")
    }
}

/// Çeviri, anahtardaki yer tutucuları aynı sayı ve türde taşımalıdır
/// A translation has to carry the placeholders of its key, in the same number and kind
@Test func translationsKeepThePlaceholders() throws {
    let catalog = try Catalog.app()
    let placeholder = /%(\d+\$)?(@|lld)/
    func placeholders(_ text: String) -> [String] {
        text.matches(of: placeholder).map { String($0.output.2) }.sorted()
    }
    for (key, entry) in catalog.strings {
        #expect(Set(entry.localizations.keys) == ["en", "tr"], "\(key)")
        for (language, localization) in entry.localizations {
            #expect(!localization.units.isEmpty, "\(language) \(key)")
            for unit in localization.units {
                #expect(placeholders(unit.value) == placeholders(key), "\(language) \(key)")
            }
        }
    }
}
