import AppKit
import BrowseCore

/// Listenin ve panelin taşıma komutu: neden kapalı olduğu ve istendiğinde yapılacak iş. İş
/// yalnızca onay penceresini açar.
///
/// The move command of the list and panel: why it is off and what asking does. Asking only opens
/// the confirmation.
struct TrashCommand {
    /// Her soruluşta yeniden okunur: sağ tık, menü kurulmadan hemen önce seçimi değiştirir
    /// Read anew at every asking: a right click changes the selection just before the menu is
    /// built
    var refusal: @MainActor () -> TrashRefusal? = { .notAvailable }
    var ask: () -> Void = {}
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
