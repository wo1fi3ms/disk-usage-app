import Foundation

/// Adları korumayı aşırtmayacak biçimde karşılaştırır. Katlama dosya sisteminden bilerek daha
/// geniştir: büyük-küçük harf, birleşik ve ayrık Unicode, `ſ` gibi harfler ve HFS+'ın yok
/// saydığı görünmez karakterler fark sayılmaz. Bu yüzden yalnızca engel ve uyarı ararken
/// kullanılır; izin için baytlar aynı olmalıdır.
///
/// Compares names so that a protection cannot be dodged. The folding is wider than that of the
/// file systems on purpose: case, composed and decomposed Unicode, letters such as `ſ` and the
/// invisible characters HFS+ ignores make no difference. So it is used only to look for blocks
/// and warnings; to be allowed, the bytes have to match.
enum NameFolding {
    static func fold(_ name: String) -> String {
        if name.utf8.allSatisfy({ $0 < 0x80 }) {
            return name.lowercased()
        }
        var visible = String.UnicodeScalarView()
        visible.append(
            contentsOf: name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint })
        // `ſ` ancak büyük harfe çevrilince `S` olur / `ſ` becomes `S` only when upper-cased
        return String(visible).decomposedStringWithCanonicalMapping.uppercased().lowercased()
            .decomposedStringWithCanonicalMapping
    }

    /// Bayta bakar: noktayı izleyen birleştirici işaret onu başka bir karakter yapardı
    /// Looks at bytes: a combining mark after the dot would make it another character
    static func isHidden(_ name: String) -> Bool {
        let dot = UInt8(ascii: ".")
        return name.utf8.first == dot || fold(name).utf8.first == dot
    }

    /// `ending` küçük harfli ASCII olmalıdır / `ending` has to be lower case ASCII
    static func hasEnding(_ name: String, _ ending: String) -> Bool {
        fold(name).utf8.reversed().starts(with: ending.utf8.reversed())
    }

    static func isPhotoLibrary(_ name: String) -> Bool {
        hasEnding(name, ".photoslibrary")
    }

    static func isBackup(_ name: String) -> Bool {
        fold(name) == "backups.backupdb"
            || [".backupbundle", ".sparsebundle", ".backup"].contains { hasEnding(name, $0) }
    }

    /// Time Machine'in bir APFS diskinin kökündeki adları
    /// The names Time Machine uses at the root of an APFS disk
    static func isTimeMachine(_ name: String) -> Bool {
        fold(name) == "backup_manifest.plist"
            || [".previous", ".inprogress", ".interrupted"].contains { hasEnding(name, $0) }
    }

    static func isTrash(_ name: String) -> Bool {
        [".trash", ".trashes"].contains(fold(name))
    }
}

/// Mutlak yolun bileşenleri / The components of an absolute path
struct PathComponents: Equatable {
    var names: [String]

    static let dataVolume = ["System", "Volumes", "Data"]

    /// Mutlak değilse ya da `.`, `..` içeriyorsa `nil`. Baştaki `/System/Volumes/Data`
    /// kaldırılır: firmlink'ler iki yazımı aynı yere götürür.
    /// `nil` if not absolute or if it holds `.` or `..`. A leading `/System/Volumes/Data` is
    /// removed: the firmlinks make both spellings lead to the same place.
    init?(_ path: String) {
        let slash = UInt8(ascii: "/")
        guard path.utf8.first == slash else {
            return nil
        }
        // Bayt üzerinde bölünür: birleştirici işaretle başlayan ad `/` ile tek harf sayılır
        // Split on bytes: a name starting with a combining mark merges with `/` as a character
        names = path.utf8.split(separator: slash).map { String(decoding: $0, as: UTF8.self) }
        guard !names.contains("."), !names.contains("..") else {
            return nil
        }
        if Self.starts(names, with: Self.dataVolume) {
            names.removeFirst(Self.dataVolume.count)
        }
    }

    /// Bayt bayt; `String` karşılaştırması birleşik ve ayrık yazımı eşit sayar
    /// Byte by byte; comparing as `String` takes composed and decomposed spellings as equal
    static func starts(_ names: [String], with prefix: [String]) -> Bool {
        names.count >= prefix.count
            && zip(names, prefix).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }

    static func startsFolded(_ names: [String], with prefix: some Collection<String>) -> Bool {
        names.count >= prefix.count
            && zip(names, prefix).allSatisfy { NameFolding.fold($0) == NameFolding.fold($1) }
    }
}
