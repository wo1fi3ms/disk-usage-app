import AppKit
import BrowseCore
import ScanCore
import SwiftUI

/// macOS'un erişilebilirlik görüntü ayarları. `forced` yalnızca resimler ve testler içindir:
/// ekran dışı çizimde sistem yüksek karşıtlık görünümünü vermez.
///
/// The accessibility display settings of macOS. `forced` is for the pictures and tests only: off
/// screen the system gives no high contrast appearance.
struct DisplayOptions: Equatable {
    var increaseContrast = false
    var differentiateWithoutColour = false
    var reduceMotion = false

    nonisolated(unsafe) static var forced: DisplayOptions?

    static var current: DisplayOptions {
        if let forced {
            return forced
        }
        let workspace = NSWorkspace.shared
        return DisplayOptions(
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            differentiateWithoutColour: workspace
                .accessibilityDisplayShouldDifferentiateWithoutColor,
            reduceMotion: workspace.accessibilityDisplayShouldReduceMotion)
    }

    /// Ayar değişince `view` yeniden çizdirilir / Calls `selector` of `observer` on a change
    static func observe(_ observer: Any, _ selector: Selector) {
        NSWorkspace.shared.notificationCenter.addObserver(
            observer, selector: selector,
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
}

extension Tone {
    /// Görünüme göre kendiliğinden değişen renk / A colour that follows the appearance
    var nsColor: NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .aqua, .darkAqua, .accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua,
            ])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let isContrast =
                match == .accessibilityHighContrastAqua
                || match == .accessibilityHighContrastDarkAqua
                || DisplayOptions.current.increaseContrast
            let value: Value =
                isDark ? (isContrast ? darkContrast : dark) : (isContrast ? lightContrast : light)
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
        SizeFormat.unbroken(bytes: Int64(clamping: bytes))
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

    /// Saklanan sonucun ne zaman tarandığı; günün adı uygulamanın dilinde, saat ve tarih sistemin
    /// bölgesine göre yazılır
    /// When a kept result was scanned; the word for the day in the app's language, the time and date
    /// as the region of the system writes them
    static func scanTime(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) {
            return String(localized: "Scanned today at \(time)")
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return String(localized: "Scanned yesterday at \(time)")
        }
        let day = date.formatted(date: .abbreviated, time: .omitted)
        return String(localized: "Scanned on \(day) at \(time)")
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
