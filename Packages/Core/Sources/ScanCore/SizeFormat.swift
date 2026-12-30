import Foundation

/// Boyutların ekranda nasıl yazılacağı.
/// How sizes are written on screen.
public enum SizeFormat {
    /// Bayt sayısını Finder gibi onluk birimlerle yazar (1 GB = 10⁹ bayt).
    /// Writes a byte count in decimal units like Finder does (1 GB = 10⁹ bytes).
    public static func string(bytes: Int64, locale: Locale = .current) -> String {
        // "Zero kB" yerine sayı yazılsın / Write a number instead of "Zero kB"
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    /// Ekrana yazılan boyut: sayı ile birimi satır sonunda ayrılmasın diye aradaki boşluk
    /// bölünmez boşluktur. VoiceOver ikisini aynı okur.
    ///
    /// A size as shown on screen: the space between the number and its unit does not break, so
    /// that a line never ends between the two. VoiceOver reads both spaces alike.
    public static func unbroken(bytes: Int64, locale: Locale = .current) -> String {
        string(bytes: bytes, locale: locale).replacing(" ", with: "\u{00A0}")
    }
}
