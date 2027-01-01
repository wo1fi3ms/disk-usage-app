import AdminScan
import Darwin
import ScanCore

/// Yardımcının sisteme dokunduğu yerler; testler yerlerine kendi işlevlerini koyar
/// Where the helper touches the system; tests put functions of their own in place
struct HelperSystem: Sendable {
    /// `open`'ın sonucu gibi: tanıtıcı ya da eksi `errno`
    /// The descriptor, or minus `errno`
    var openFolder: @Sendable ([UInt8]) -> Int32 = Self.openFolder
    var isLocal: @Sendable (Int32) -> Bool = Self.isLocal
    var rulesAreInEffect: @Sendable () -> Bool = { ProcessRules.areInEffect }
    var scanner = TreeScanner()
    var chunkSize = AdminScanFormat.maximumChunkSize
    var answerSize = AdminScanFormat.maximumAnswerSize
    /// Aynı anda yolda olabilen dilim sayısı / The chunks that may be on their way at once
    var chunksInFlight = 4
    /// Bu kadar süre hiç karşılık gelmezse karşı taraf yok sayılır; uyku sayılmaz
    /// The other side counts as gone when nothing comes back for this long; sleep does not count
    var patienceInSeconds = 120

    /// `O_NOFOLLOW_ANY`: yolun hiçbir yerinde sembolik bağ izlenmez
    /// `O_NOFOLLOW_ANY`: no symbolic link is followed anywhere in the path
    static func openFolder(_ path: [UInt8]) -> Int32 {
        let terminated = path.map { CChar(bitPattern: $0) } + [0]
        while true {
            let descriptor = open(
                terminated, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
            if descriptor >= 0 {
                return descriptor
            }
            if errno != EINTR {
                return -errno
            }
        }
    }

    private static func isLocal(_ descriptor: Int32) -> Bool {
        var status = statfs()
        return fstatfs(descriptor, &status) == 0 && status.f_flags & UInt32(MNT_LOCAL) != 0
    }
}

/// Yolu çözmenin yan etkisini kapatan süreç kuralları
/// Rules of the process that turn off the side effects of resolving a path
enum ProcessRules {
    static func apply() -> Bool {
        DatalessPolicy.disableDownloads()
            && setiopolicy_np(
                IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS, IOPOL_VFS_TRIGGER_RESOLVE_OFF)
                == 0
    }

    static var areInEffect: Bool {
        DatalessPolicy.downloadsAreDisabled
            && getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS)
                == IOPOL_VFS_TRIGGER_RESOLVE_OFF
    }
}
