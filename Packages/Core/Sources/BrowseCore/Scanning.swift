import LeasedAccess
import ScanCore

/// Ekranın gördüğü süren bir tarama; testler sahtesini koyar
/// A running scan as the screens see it; tests put a stand-in here
public protocol RunningScan: Sendable {
    var number: Int { get }
    var progress: AsyncStream<ScanProgress> { get }
    func tree() async throws(ScanError) -> any TreeReading
    func cancel()
}

public protocol ScanStarting: Sendable {
    func start(_ lease: AccessLease) throws(ScanError) -> any RunningScan
}

/// Gerçek tarayıcı / The real scanner
public struct TreeScanStarter: ScanStarting {
    private let scanner = TreeScanner()

    public init() {}

    public func start(_ lease: AccessLease) throws(ScanError) -> any RunningScan {
        Running(scan: try scanner.start(lease))
    }

    private struct Running: RunningScan {
        let scan: Scan

        var number: Int { scan.number }
        var progress: AsyncStream<ScanProgress> { scan.progress }

        func tree() async throws(ScanError) -> any TreeReading {
            try await scan.tree()
        }

        func cancel() {
            scan.cancel()
        }
    }
}

/// Tarama ekranında gösterilenler / What the scanning screen shows
public struct ScanStatus: Equatable, Sendable {
    public var title: String
    public var items = 0
    public var bytes: UInt64 = 0
    /// Okunan klasörün taranan köke göre adları; kökte boş
    /// The names of the folder being read, below the scanned root; empty at the root
    public var folder: [String] = []
    /// Yalnızca bütün bir birimde; 0 ile `fractionCap` arası ve yaklaşık
    /// For a whole volume only; 0 to `fractionCap`, and approximate
    public var fraction: Double?
    /// Okuma bitti, sonuç hazırlanıyor / Reading is over, the result is being prepared
    public var isFinishing = false

    /// Klonlar oranı 1'in üstüne çıkarabilir; bitmeden "%100" denmez
    /// Clones can push the share past 1; "100 %" is not said before the end
    public static let fractionCap = 0.99

    public init(title: String) {
        self.title = title
    }

    public init(
        title: String, items: Int, bytes: UInt64, folder: [String], fraction: Double?,
        isFinishing: Bool = false
    ) {
        self.title = title
        self.items = items
        self.bytes = bytes
        self.folder = folder
        self.fraction = fraction
        self.isFinishing = isFinishing
    }

    mutating func update(_ progress: ScanProgress, rootPath: String) {
        items = progress.items
        bytes = progress.allocatedBytes
        if let used = progress.volumeUsedBytes, used > 0 {
            fraction = min(Double(progress.allocatedBytes) / Double(used), Self.fractionCap)
        }
        if progress.isMerging {
            isFinishing = true
        } else {
            folder = Self.names(of: progress.folder, below: rootPath)
        }
    }

    static func names(of folder: String, below root: String) -> [String] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard folder.hasPrefix(prefix) else {
            return []
        }
        return folder.dropFirst(prefix.count).split(separator: "/").map { String($0) }
    }
}
