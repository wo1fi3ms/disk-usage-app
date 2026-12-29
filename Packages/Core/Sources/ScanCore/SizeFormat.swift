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
}
