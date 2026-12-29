import Foundation
import Synchronization

/// Okuma izni verilmiş tek bir konum. Uygulama kodu kirayı yalnızca bir `LocationAccess`'ten
/// alabilir; çıplak yol ya da URL kiraya çevrilemez. `release()` sonrasında kira üzerinden
/// okunamaz. Doğrudan dağıtımda başlangıç ve bitiş ek bir iş yapmaz.
///
/// A single location the app may read. App code can only get a lease from a `LocationAccess`;
/// a bare path or URL cannot be turned into one. After `release()` nothing can be read through
/// it. In the direct distribution build, starting and ending access need no extra work.
public final class AccessLease: Sendable {
    private let url: URL
    private let released = Atomic<Bool>(false)

    init(url: URL) {
        self.url = url
    }

    public var isReleased: Bool {
        released.load(ordering: .acquiring)
    }

    /// Erişimi bitirir; geri alınamaz / Ends the access; it cannot be resumed
    public func release() {
        released.store(true, ordering: .releasing)
    }

    /// Kiralanan konum. Okuyan her kod konumu buradan alır, böylece bırakılmış kira reddedilir.
    /// The leased location. Every reader takes it from here, so a released lease is refused.
    package func location() throws(AccessLeaseError) -> URL {
        if isReleased {
            throw .released
        }
        return url
    }

    /// Yalnızca testler için; `package` olduğu için uygulama hedefi çağıramaz.
    /// For tests only; being `package`, the app target cannot call it.
    package static func forTesting(directory: URL) -> AccessLease {
        AccessLease(url: directory)
    }
}

public enum AccessLeaseError: Error, Equatable, Sendable {
    case released
}
