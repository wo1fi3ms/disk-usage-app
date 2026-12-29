import Foundation

/// Metni verilen genişliğe sığdırır; uzunsa ortasını "…" ile kısaltır.
/// Fits text into a width, shortening the middle with "…" when it is too long.
enum LabelFitting {
    static let ellipsis = "…"

    static func fit(_ text: String, width: Double, measure: (String) -> CGSize) -> String {
        // Satır sonu gibi karakterler etiketi iki satıra bölmesin
        // Line breaks and the like must not split a label in two
        let characters: [Character] = text.map { character in
            character.unicodeScalars.contains { $0.properties.generalCategory == .control }
                || character.isNewline ? " " : character
        }
        let clean = String(characters)
        if measure(clean).width <= width {
            return clean
        }
        func shortened(_ kept: Int) -> String {
            let head = (kept + 1) / 2
            return String(characters.prefix(head)) + ellipsis
                + String(characters.suffix(kept - head))
        }
        var low = 0
        var high = characters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if measure(shortened(middle)).width <= width {
                low = middle
            } else {
                high = middle - 1
            }
        }
        let result = shortened(max(low, 0))
        return measure(result).width <= width ? result : ""
    }
}
