import AppKit
import BrowseCore
import ChartLayout
import ScanCore

/// Grafiklerin yazıları ve yazı tipi; yerleşim de çizim de buradan alır
/// The words and the font of the charts, for the layout and the drawing alike
enum ChartStyle {
    static var labelFont: NSFont { .systemFont(ofSize: 12) }
    static var totalFont: NSFont { .systemFont(ofSize: 14, weight: .medium) }

    static func measure(_ text: String, _ font: NSFont) -> CGSize {
        (text as NSString).size(withAttributes: [.font: font])
    }

    /// Uzundan kısaya / Longest first
    static func sizes(_ bytes: UInt64, _ mark: SizeMark) -> [String] {
        switch mark {
        case .exact: [Texts.size(bytes)]
        case .atLeast:
            [Texts.size(bytes, isLowerBound: true, isUnknown: false), "≥ \(Texts.size(bytes))"]
        case .unknown: ["—"]
        }
    }

    static func size(_ bytes: UInt64, _ mark: SizeMark) -> String {
        sizes(bytes, mark)[0]
    }

    static let text = ChartText(
        measure: { measure($0, labelFont) },
        groupName: { Texts.smallerItems($0) },
        shortGroupName: { "+\($0.formatted())" },
        size: { sizes($0, $1) })

    /// Öğenin tam adı; grupta uzun ad / The full name of an element; the long one of a group
    static func name(of element: ChartElement) -> String {
        guard case .group(_, let group) = element.content else {
            return element.name
        }
        return Texts.smallerItems(group.count)
    }
}
