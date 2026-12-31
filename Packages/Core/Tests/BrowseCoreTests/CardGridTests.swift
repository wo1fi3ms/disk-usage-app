import Foundation
import Testing

@testable import BrowseCore

struct CardGridTests {
    /// 980 en geniş içerik, 852 en küçük pencerenin içeriğidir
    /// 980 is the widest content, 852 the content of the smallest window
    @Test(arguments: [
        (980, [1, 2, 3, 2, 3, 3, 3]),
        (924, [1, 2, 3, 2, 3, 3, 3]),
        (923, [1, 2, 2, 2, 2, 2, 2]),
        (852, [1, 2, 2, 2, 2, 2, 2]),
        (612, [1, 2, 2, 2, 2, 2, 2]),
        (611, [1, 1, 1, 1, 1, 1, 1]),
        (200, [1, 1, 1, 1, 1, 1, 1]),
    ])
    func columnsForOneToSevenDisks(width: Int, expected: [Int]) {
        let columns = (1...7).map { CardGrid.columns(cards: $0, width: CGFloat(width)) }
        #expect(columns == expected)
    }

    @Test(arguments: 1...7, [CGFloat(980), 852, 500])
    func cardsFillTheWidthAndShortRowsAreCentred(count: Int, width: CGFloat) {
        let frames = CardGrid.frames(heights: Array(repeating: 100, count: count), width: width)
        #expect(frames.count == count)
        #expect(Set(frames.map(\.width)).count == 1)
        let rows = Dictionary(grouping: frames, by: \.minY).sorted { $0.key < $1.key }.map(\.value)
        for row in rows {
            let left = row.first!.minX
            let right = width - row.last!.maxX
            #expect(abs(left - right) < 0.001)
        }
        // İlk satır her zaman doludur / The first row is always full
        #expect(abs(rows[0].first!.minX) < 0.001)
        #expect(abs(rows[0].last!.maxX - width) < 0.001)
    }

    @Test func cardsOfARowAreEquallyTall() {
        let frames = CardGrid.frames(heights: [80, 120, 90, 70, 60], width: 980)
        #expect(frames.map(\.height) == [120, 120, 120, 70, 70])
        #expect(frames.map(\.minY) == [0, 0, 0, 132, 132])
    }

    @Test func noCardsTakeNoPlace() {
        #expect(CardGrid.frames(heights: [], width: 980).isEmpty)
    }
}
