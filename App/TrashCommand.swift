import AppKit
import BrowseCore

/// Listenin, panelin ve grafiğin taşıma komutu: neden kapalı olduğu ve istendiğinde yapılacak iş.
/// İş yalnızca onay penceresini açar.
///
/// The move command of the list, panel and chart: why it is off and what asking does. Asking only
/// opens the confirmation.
struct TrashCommand {
    /// Her soruluşta yeniden okunur: sağ tık, menü kurulmadan hemen önce seçimi değiştirir
    /// Read anew at every asking: a right click changes the selection just before the menu is
    /// built
    var refusal: @MainActor () -> TrashRefusal? = { .notAvailable }
    var ask: () -> Void = {}
    /// Grafikte adı verilen öğe için; seçime hiçbir zaman dönülmez
    /// For the item named in a chart; never falls back to the selection
    var targetRefusal: @MainActor (ChartTarget) -> TrashRefusal? = { _ in .notAvailable }
    var askFor: @MainActor (ChartTarget) -> Void = { _ in }
}

/// "Çöp Sepeti'ni Aç": Finder'da açar, hiçbir zaman boşaltmaz; resimler boş bir iş koyar
/// "Open Trash": opens it in Finder and never empties it; the pictures put a stand-in in its place
enum TrashFolder {
    @MainActor
    static func open() {
        if let url = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first {
            NSWorkspace.shared.open(url)
        }
    }
}

extension Texts {
    /// `%@` yerlerine sözleri konmuş katalog metni
    /// The catalog's text with the words put into its `%@` places
    static func phrase(_ phrase: Phrase) -> String {
        let format = Bundle.main.localizedString(forKey: phrase.key, value: nil, table: nil)
        guard !phrase.arguments.isEmpty else {
            return format
        }
        return String(format: format, locale: .current, arguments: phrase.arguments)
    }
}
