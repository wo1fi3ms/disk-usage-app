/// Taramayı bütünüyle durduran hatalar. Tek tek okunamayan klasörler burada değil, düğüm
/// bayraklarındadır.
///
/// Errors that stop a whole scan. Single unreadable folders are not here but in the node flags.
public enum ScanError: Error, Equatable, Sendable {
    /// `DatalessPolicy.disableDownloads()` çağrılmamış / Has not been called
    case downloadPolicyNotInEffect
    case accessReleased
    /// Konum yok, klasör değil ya da açılamıyor (`errno`)
    /// The location is missing, not a folder or cannot be opened (`errno`)
    case locationUnavailable(code: Int32)
    /// Öğe artık taramanın gördüğü öğe değil ya da kiralanan konumda değil
    /// The item is no longer the one the scan saw, or is not in the leased location
    case itemChanged
    /// Ad belleği 4 GB'ı ya da öğe sayısı `UInt32`'yi aştı
    /// The name store passed 4 GB or the item count passed `UInt32`
    case treeTooLarge
    /// Bellek ya da dosya tanıtıcısı tükendi ya da beklenmeyen bir hata (`errno`)
    /// Out of memory or file descriptors, or an unexpected error (`errno`)
    case systemFailure(code: Int32)
    /// Tarama iptal edildi / The scan was cancelled
    case cancelled
    /// İptal edilen taramaların 16'dan fazla işçisi hâlâ çıkmadı; yeni tarama başlamaz
    /// More than 16 workers of cancelled scans have not left yet; no new scan starts
    case tooManyStuckWorkers
}
