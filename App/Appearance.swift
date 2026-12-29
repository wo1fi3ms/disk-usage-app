import AppKit
import BrowseCore
import ScanCore
import SwiftUI

extension Tone {
    /// Görünüme göre kendiliğinden değişen renk / A colour that follows the appearance
    var nsColor: NSColor {
        NSColor(name: nil) { appearance in
            let value: Value =
                switch appearance.bestMatch(from: [
                    .aqua, .darkAqua, .accessibilityHighContrastAqua,
                    .accessibilityHighContrastDarkAqua,
                ]) {
                case .darkAqua: dark
                case .accessibilityHighContrastAqua: lightContrast
                case .accessibilityHighContrastDarkAqua: darkContrast
                default: light
                }
            return NSColor(
                srgbRed: CGFloat((value.rgb >> 16) & 0xFF) / 255,
                green: CGFloat((value.rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(value.rgb & 0xFF) / 255,
                alpha: value.opacity)
        }
    }

    var color: Color {
        Color(nsColor: nsColor)
    }
}

/// Sayıların ve anahtarlı metinlerin yazılışı / How numbers and keyed texts are written
enum Texts {
    /// `BrowseCore`'daki anahtarın katalogdaki karşılığı
    /// The catalog's text for a key of `BrowseCore`
    static func keyed(_ key: String) -> String {
        String(localized: String.LocalizationValue(key))
    }

    static func size(_ bytes: UInt64) -> String {
        SizeFormat.string(bytes: Int64(clamping: bytes))
    }

    static func size(_ bytes: UInt64, isLowerBound: Bool, isUnknown: Bool) -> String {
        if isUnknown {
            return "—"
        }
        return isLowerBound ? String(localized: "at least \(size(bytes))") : size(bytes)
    }

    static func percent(_ share: Double) -> String {
        share.formatted(.percent.precision(.fractionLength(0)))
    }

    /// "99 %" ya da sistemin yazdığı biçimde / "99 %", or as the system writes it
    static func wholePercent(_ percent: Int) -> String {
        self.percent(Double(percent) / 100)
    }

    static func usedWithPercent(_ use: DiskUse) -> String {
        guard let percent = use.usedPercent else {
            return size(use.used)
        }
        return String(localized: "\(size(use.used)) (\(wholePercent(percent)))")
    }

    static func smallerItems(_ count: Int) -> String {
        String(localized: "\(count) smaller items")
    }
}

/// "Finder'da Göster"; testler ve resimler yerine boş bir iş koyar
/// "Show in Finder"; tests and pictures put a stand-in in its place
struct Reveal {
    /// Öğe artık yoksa `false` / `false` if the item is no longer there
    var show: @MainActor (String) async -> Bool

    static let finder = Reveal { path in
        let exists = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var status = stat()
                continuation.resume(returning: lstat(path, &status) == 0)
            }
        }
        if exists {
            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
        }
        return exists
    }
}
