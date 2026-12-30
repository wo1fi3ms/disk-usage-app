/// Çöp Sepeti'ne Taşı komutunun neden kapalı olduğu. Yalnızca ağaçtan bilinenlerdir; gerçek
/// karar, onay penceresinden önce `TrashPolicy`'nindir.
///
/// Why the Move to Trash command is off. These are only what the tree tells; the real decision is
/// that of `TrashPolicy`, before the confirmation.
public enum TrashRefusal: Hashable, Sendable {
    /// Taşıma servisi yok / There is no service to move with
    case notAvailable
    /// Tarama ya da taşıma sürüyor, ya da bir seçime bakılıyor; neden yazılmaz
    /// A scan or a move is under way, or a choice is being looked at; no reason is written
    case busy
    /// Ayrıntı panelinin yerinde okunamayanlar listesi var
    /// The list of unread folders is in place of the detail panel
    case unreadListShown
    case scannedLocation
    case groupRow
    /// Grafiğin ortasındaki klasör grafikten taşınmaz
    /// The folder in the middle of a chart is not moved from the chart
    case chartCentre
    /// Grafikte işaretli öğe kaydırılıp görünümden çıkmış
    /// The item marked in a chart has been scrolled out of sight
    case markOutOfSight
    case mountPoint
    case otherSystemData
    /// APFS ya da HFS+ olmayan disk; dosya sisteminin adıyla
    /// A disk that is not APFS or HFS+, with the name of its file system
    case viewOnlyFormat(String)
    case readOnlyDisk

    /// Kullanıcının merak edebileceği yerde yazılan neden
    /// The reason written where the user could wonder
    public var phrase: Phrase? {
        switch self {
        case .notAvailable, .busy: nil
        case .unreadListShown:
            Phrase("Close the list of unread folders to move items.")
        case .scannedLocation:
            Phrase("This is the scanned location itself, so it cannot be moved.")
        case .groupRow:
            Phrase("A group of smaller items cannot be moved. Open it and select items.")
        case .chartCentre:
            Phrase(
                "The folder in the middle cannot be moved from the chart. Select it in the list.")
        case .markOutOfSight:
            Phrase("The marked item is out of sight. Scroll to it to move it.")
        case .mountPoint:
            Phrase("Another volume is attached here, so it cannot be moved.")
        case .otherSystemData:
            Phrase("This is data of the system, so it cannot be moved.")
        case .viewOnlyFormat(let format):
            Phrase("This disk is %@, so items on it can only be viewed.", format)
        case .readOnlyDisk:
            Phrase("This disk is read-only, so items on it can only be viewed.")
        }
    }
}
