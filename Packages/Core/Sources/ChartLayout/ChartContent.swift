import ScanCore

/// Bir düğümün ya da yayın neyi gösterdiği; isabet testi de bunu döndürür.
/// What a node or an arc stands for; hit testing returns this too.
public enum ChartContent: Hashable, Sendable {
    case item(NodeID)
    /// Bir klasörün tek tek gösterilmeyen öğeleri / The items of a folder not shown one by one
    case group(folder: NodeID, count: Int)
}

/// Çizimin tonu ve deseni buradan seçilir; yerleşim renk bilmez.
/// The view picks tone and pattern from this; the layout knows no colours.
public enum ChartRole: Hashable, Sendable {
    case centre, firstLevel, deeperLevel, group
    /// Klasörün en büyük öğesi ve onun içindeki en büyük öğe
    /// The largest item of the folder, and the largest item inside that one
    case largest
}
