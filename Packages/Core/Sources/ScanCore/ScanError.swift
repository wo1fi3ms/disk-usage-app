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
    /// Dosya sistemi `getattrlistbulk` desteklemiyor / The file system does not support it
    case unsupportedFileSystem
    /// Ad belleği 4 GB'ı ya da öğe sayısı `UInt32`'yi aştı
    /// The name store passed 4 GB or the item count passed `UInt32`
    case treeTooLarge
    /// Bellek ya da dosya tanıtıcısı tükendi ya da beklenmeyen bir hata (`errno`)
    /// Out of memory or file descriptors, or an unexpected error (`errno`)
    case systemFailure(code: Int32)
}
