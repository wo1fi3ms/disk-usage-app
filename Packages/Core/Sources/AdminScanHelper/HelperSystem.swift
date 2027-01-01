import AdminScan
import Darwin
import Foundation
import ScanCore
import VolumeInfo

/// Yardımcının sisteme dokunduğu yerler; testler yerlerine kendi işlevlerini koyar
/// Where the helper touches the system; tests put functions of their own in place
struct HelperSystem: Sendable {
    /// `open`'ın sonucu gibi: tanıtıcı ya da eksi `errno`
    /// The descriptor, or minus `errno`
    var openFolder: @Sendable ([UInt8]) -> Int32 = Self.openFolder
    /// Beklemeyen bağlama tablosu / The mount table, which does not wait
    var mountedVolumes: @Sendable () -> [MountedVolume] = { Volumes.mounted() }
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

    /// Yola bakılarak, açmadan önce: ağ birimine yetkili süreçten hiç dokunulmaz. Kuşkuda yol ağda
    /// sayılır: harf farkı gözetilmez ve Data biriminin iki yazılışı bir tutulur. Asıl denetim
    /// açık tanıtıcıdadır (`isLocal`).
    ///
    /// By the path, before opening: the process with rights does not touch a network volume at
    /// all. In doubt the path counts as on the network: case is ignored and the two spellings of
    /// the Data volume are taken as one. What decides is the check on the open descriptor
    /// (`isLocal`).
    func leadsToTheNetwork(_ path: [UInt8]) -> Bool {
        // Bayt üzerinde: birleştirici işaretle başlayan ad `/` ile tek harf sayılır
        // On bytes: a name starting with a combining mark merges with `/` as a character
        func plain(_ path: String) -> [UInt8] {
            let path = Array(path.lowercased().decomposedStringWithCanonicalMapping.utf8) + [47]
            let data = Array("/system/volumes/data".utf8)
            return path.starts(with: data + [47]) ? Array(path.dropFirst(data.count)) : path
        }
        let path = plain(String(decoding: path, as: UTF8.self))
        // `/.vol/<aygıt>/<inode>` hangi birime gittiğini söylemez
        // `/.vol/<device>/<inode>` does not tell which volume it leads to
        return path.starts(with: "/.vol/".utf8)
            || mountedVolumes().contains { !$0.isLocal && path.starts(with: plain($0.mountPoint)) }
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
