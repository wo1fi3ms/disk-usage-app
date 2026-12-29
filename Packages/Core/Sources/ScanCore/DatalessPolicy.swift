import Darwin

/// Yerelde olmayan (iCloud) dosya ve klasörlerin indirilmesini süreç genelinde kapatır.
/// Tarayan süreç bunu taramadan önce bir kez kapatmalıdır; kapalı değilse tarayıcı başlamaz.
///
/// Turns off the download of files and folders that are not on this Mac (iCloud), for the whole
/// process. A process that scans has to turn it off once before; the scanner does not start
/// otherwise.
public enum DatalessPolicy {
    /// Başarılıysa `true` / `true` on success
    @discardableResult
    public static func disableDownloads() -> Bool {
        setiopolicy_np(
            IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
    }

    /// Süreç kuralı kapalı olmalı ve bu iş parçacığı onu geri açmamış olmalı.
    /// The process policy must be off and this thread must not have turned it back on.
    public static var downloadsAreDisabled: Bool {
        getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
            == IOPOL_MATERIALIZE_DATALESS_FILES_OFF
            && getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
                != IOPOL_MATERIALIZE_DATALESS_FILES_ON
    }
}
