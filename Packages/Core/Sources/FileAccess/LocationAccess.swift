import AppKit

/// Kullanıcıya bir konum seçtirir ve onun için kira verir.
/// Lets the user pick a location and hands out a lease for it.
public protocol LocationAccess: Sendable {
    /// Kullanıcı vazgeçerse `nil` / `nil` when the user cancels
    @MainActor
    func selectLocation() async -> AccessLease?
}

/// Sistemin açma panelini kullanır / Uses the system open panel
public struct OpenPanelLocationAccess: LocationAccess {
    public init() {}

    @MainActor
    public func selectLocation() async -> AccessLease? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard await panel.begin() == .OK, let url = panel.url else {
            return nil
        }
        return AccessLease(url: url)
    }
}
