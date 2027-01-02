import Foundation
import Synchronization

/// Okuma izni verilmiş tek bir konum. Uygulama kodu kirayı yalnızca bir `LocationAccess`'ten
/// alabilir. Bu sınır yanlışlıkla kullanımı önler: bırakılan öğeyi alan yol, bir URL'yi öğe
/// sağlayıcısına koyan koda da kira verir. `release()` sonrasında kira üzerinden
/// okunamaz. Doğrudan dağıtımda başlangıç ve bitiş ek bir iş yapmaz.
///
/// A single location the app may read. App code can only get a lease from a `LocationAccess`.
/// The boundary stops accidental use: the way that takes a dropped item also gives a lease to
/// code that puts a URL into an item provider. After `release()` nothing can be read through
/// it. In the direct distribution build, starting and ending access need no extra work.
///
/// Arka planda okuyan kod kirayı `hold()` ile tutar; erişim, bırakıldıktan sonra da son tutan
/// ayrılana dek bitmez, böylece sistem çağrısındaki bir işçinin altından çekilmez.
///
/// Code that reads in the background keeps the lease with `hold()`; after a release the access
/// does not end until the last holder has let go, so it is not pulled from under a worker that
/// is inside a system call.
public final class AccessLease: Sendable {
    private struct Holders {
        var count = 0
        var hasEnded = false
    }

    private let url: URL
    private let released = Atomic<Bool>(false)
    private let holders = Mutex(Holders())
    private let end: @Sendable () -> Void

    /// `package`: paketin dışındaki kod kirayı yalnızca bir `LocationAccess`'ten alır
    /// `package`: code outside the package gets a lease from a `LocationAccess` only
    package init(url: URL, end: @escaping @Sendable () -> Void = {}) {
        self.url = url
        self.end = end
    }

    public var isReleased: Bool {
        released.load(ordering: .acquiring)
    }

    /// Erişimi bitirir; geri alınamaz / Ends the access; it cannot be resumed
    public func release() {
        released.store(true, ordering: .releasing)
        endIfUnused(dropping: 0)
    }

    /// Verilen değer yaşadıkça erişim sürer. Bırakılmış kira reddedilir.
    /// The access lasts as long as the returned value lives. A released lease is refused.
    package func hold() throws(AccessLeaseError) -> AccessHold {
        let isHeld = holders.withLock { holders in
            guard !isReleased else {
                return false
            }
            holders.count += 1
            return true
        }
        guard isHeld else {
            throw .released
        }
        return AccessHold(self)
    }

    /// Erişim gerçekten bitti / The access has really ended
    package var hasEnded: Bool {
        holders.withLock { $0.hasEnded }
    }

    fileprivate func endIfUnused(dropping count: Int) {
        let endsNow = holders.withLock { holders in
            holders.count -= count
            guard holders.count == 0, !holders.hasEnded, isReleased else {
                return false
            }
            holders.hasEnded = true
            return true
        }
        if endsNow {
            end()
        }
    }

    /// Kiralanan konum. Okuyan her kod konumu buradan alır, böylece bırakılmış kira reddedilir.
    /// The leased location. Every reader takes it from here, so a released lease is refused.
    package func location() throws(AccessLeaseError) -> URL {
        if isReleased {
            throw .released
        }
        return url
    }

    /// Yalnızca testler ve `scan-bench` için; `package` olduğu için uygulama hedefi çağıramaz.
    /// For tests and `scan-bench` only; being `package`, the app target cannot call it.
    package static func forTesting(
        directory: URL, end: @escaping @Sendable () -> Void = {}
    ) -> AccessLease {
        AccessLease(url: directory, end: end)
    }
}

/// Bir kirayı tutan; yok olunca bırakır / A holder of a lease; lets go when destroyed
package final class AccessHold: Sendable {
    private let lease: AccessLease

    fileprivate init(_ lease: AccessLease) {
        self.lease = lease
    }

    deinit {
        lease.endIfUnused(dropping: 1)
    }
}

public enum AccessLeaseError: Error, Equatable, Sendable {
    case released
}
