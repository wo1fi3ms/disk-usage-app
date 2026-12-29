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

/// Listelenen bir diskin kökü; kullanıcı onu tarama düğmesiyle seçer. Kurucusu `package`
/// olduğundan uygulama hedefi kendi yolundan kira yapamaz.
///
/// The root of a listed disk, chosen by the user with its scan button. The initializer is
/// `package`, so the app target cannot turn a path of its own into a lease.
public struct MountPointLocationAccess: LocationAccess {
    private let mountPoint: String

    package init(mountPoint: String) {
        self.mountPoint = mountPoint
    }

    @MainActor
    public func selectLocation() async -> AccessLease? {
        AccessLease(url: URL(filePath: mountPoint, directoryHint: .isDirectory))
    }
}

/// Pencereye bırakılan öğe; bırakma kullanıcının seçimidir. Klasör olup olmadığına tarayıcı
/// karar verir. Birden çok öğe bırakılırsa ilki alınır.
///
/// An item dropped on the window; the drop is the user's choice. Whether it is a folder is for
/// the scanner to say. Of several items the first is taken.
public struct DroppedLocationAccess: LocationAccess {
    private let dropped: AsyncStream<URL>

    /// Adres hemen okunmaya başlanır; bırakma oturumu kısa sürer
    /// Reading of the URL starts at once; a drop session is short-lived
    public init(providers: [NSItemProvider]) {
        let (stream, continuation) = AsyncStream.makeStream(of: URL.self)
        dropped = stream
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else {
            continuation.finish()
            return
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url, url.isFileURL {
                continuation.yield(url)
            }
            continuation.finish()
        }
    }

    /// Bırakılanda dosya adresi yoksa `nil`; yalnızca bir kez sorulur
    /// `nil` when nothing dropped is a file URL; asked once only
    @MainActor
    public func selectLocation() async -> AccessLease? {
        for await url in dropped {
            return AccessLease(url: url)
        }
        return nil
    }
}
