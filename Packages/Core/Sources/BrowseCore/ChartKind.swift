/// Ayrıntı panelindeki iki görünüm. Son seçim hatırlanır; ilk açılışta düğüm görünümüdür.
/// The two views of the detail panel. The last choice is remembered; nodes come first.
public enum ChartKind: String, CaseIterable, Sendable {
    case nodes, ring

    /// Son seçimin saklandığı anahtar / The key the last choice is stored under
    public static let storageKey = "chartKind"

    /// Saklanan değer yoksa ya da tanınmıyorsa düğüm görünümü
    /// The node view if nothing, or something unknown, is stored
    public init(stored: String?) {
        self = stored.flatMap(ChartKind.init(rawValue:)) ?? .nodes
    }
}
