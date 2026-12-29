import Darwin

/// Yerelde olmayan (iCloud) dosya ve klasörlerin indirilmesini süreç genelinde kapatır.
/// Uygulama açılışta bir kez kapatır; tarayıcı kapalı değilse başlamaz.
///
/// Turns off the download of files and folders that are not on this Mac (iCloud), for the whole
/// process. The app turns it off once at launch; the scanner does not start otherwise.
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
