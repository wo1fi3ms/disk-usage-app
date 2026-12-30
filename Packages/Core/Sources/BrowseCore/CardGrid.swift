import Foundation

/// Başlangıç ekranındaki disk kartlarının yerleşimi. Bütün kartlar aynı genişliktedir, bir
/// satırdakiler aynı yükseklikte; dolu satır eni tam kaplar, dolmayan son satır ortalanır.
///
/// Where the disk cards of the start screen go. All cards are equally wide and those of a row
/// equally tall; a full row covers the whole width and a last row that is not full is centred.
public enum CardGrid {
    public static let spacing: CGFloat = 12
    public static let minimumWidth: CGFloat = 300
    public static let maximumColumns = 3

    /// Kart sayısı kadar sütun; `minimumWidth` ile sığandan ve üçten çok değil. Dört kart üç
    /// sütunda 3 + 1 kalacağından 2 + 2 dizilir.
    ///
    /// As many columns as cards, but no more than fit at `minimumWidth` and no more than three.
    /// Four cards are laid out 2 + 2, as three columns would leave 3 + 1.
    public static func columns(cards: Int, width: CGFloat) -> Int {
        let fitting = Int((width + spacing) / (minimumWidth + spacing))
        let columns = max(1, min(cards, fitting, maximumColumns))
        return cards == 4 && columns == 3 ? 2 : columns
    }

    public static func cardWidth(cards: Int, width: CGFloat) -> CGFloat {
        let columns = CGFloat(columns(cards: cards, width: width))
        return max(0, (width - spacing * (columns - 1)) / columns)
    }

    /// Her kartın çerçevesi, kart sırasıyla. `heights` kartların `cardWidth` genişliğindeki
    /// boylarıdır.
    ///
    /// The frame of each card, in the order of the cards. `heights` are the heights of the cards
    /// at `cardWidth`.
    public static func frames(heights: [CGFloat], width: CGFloat) -> [CGRect] {
        let columns = columns(cards: heights.count, width: width)
        let cardWidth = cardWidth(cards: heights.count, width: width)
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for start in stride(from: 0, to: heights.count, by: columns) {
            let row = heights[start..<min(start + columns, heights.count)]
            let height = row.max() ?? 0
            let empty = CGFloat(columns - row.count)
            var x = empty * (cardWidth + spacing) / 2
            for _ in row {
                frames.append(CGRect(x: x, y: y, width: cardWidth, height: height))
                x += cardWidth + spacing
            }
            y += height + spacing
        }
        return frames
    }
}
