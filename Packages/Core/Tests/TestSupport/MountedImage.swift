import Darwin
import Foundation

/// Fixture ağacının içine bağlanan geçici bir disk imajı.
///
/// Hiçbir adım yönetici parolası soramaz. macOS, reddedilen bir bağlama ya da ayırmada
/// `diskutil` adına parola ister; bu yalnızca iç içe bağlamada değil, yük altındaki sıradan bir
/// bağlamada da olur. O yüzden `diskutil` kullanılmaz: imaj `hdiutil` ile oluşturulur ve
/// bağlanmadan takılır, `/sbin/mount` ile bağlanır, `umount` ve `hdiutil detach` ile ayrılır.
/// `mount` sormaz; hakkı yoksa hata verir.
///
/// A temporary disk image mounted inside a fixture tree.
///
/// No step can ask for an administrator password. macOS asks for one on behalf of `diskutil`
/// when a mount or unmount is refused, not only for a nested mount but also for an ordinary one
/// under load. So `diskutil` is not used: the image is made with `hdiutil` and attached
/// unmounted, mounted with `/sbin/mount`, and let go with `umount` and `hdiutil detach`. `mount`
/// never asks; it fails when it lacks the right.
public final class MountedImage {
    private let tree: FixtureTree
    private let mountPoint: String
    /// İmajın tamamının aygıtı / The device of the whole image
    private let disk: String
    private var isMounted = false

    /// İmaj işleri sırayla yapılır: aynı anda onlarcası makineyi ve birbirini yorar
    /// Images are handled one at a time: dozens at once strain the machine and each other
    private static let oneAtATime = NSLock()

    /// ExFAT'in FSKit modülü bağlayamaz; çekirdek uzantısı yüklü değilse yüklemek hak ister
    /// The FSKit module of ExFAT cannot mount; unless the kernel extension is loaded already,
    /// loading it needs rights
    public static func canMount(_ fileSystem: String) -> Bool {
        var found = vfsconf()
        return fileSystem != "ExFAT" || getvfsbyname("exfat", &found) == 0
    }

    /// `image` ve `mountPoint` ağaca göredir; `mountPoint` boş bir klasör olmalıdır.
    /// `ignoresOwnership` verilmezse sahiplik yok sayılır, sistemin imajlarda yaptığı gibi.
    /// Birimin kökü oluşturanındır, iki durumda da yazılabilir.
    /// `image` and `mountPoint` are relative to the tree; `mountPoint` must be an empty folder.
    /// Without `ignoresOwnership` ownership is ignored, as the system does for images. The root
    /// of the volume belongs to its creator, so it can be written to either way.
    public init(
        in tree: FixtureTree, image: String, mountPoint: String, fileSystem: String = "APFS",
        ignoresOwnership: Bool? = nil
    ) throws {
        self.tree = tree
        self.mountPoint = tree.path(mountPoint)
        let path = tree.path(image)
        Self.oneAtATime.lock()
        defer { Self.oneAtATime.unlock() }
        try Self.run(
            "/usr/bin/hdiutil", "create", "-size", "40m", "-fs", fileSystem, "-volname",
            "Fixture", path)
        let output = try Self.run("/usr/bin/hdiutil", "attach", "-nomount", "-nobrowse", path)
        // Aygıt satırları "/dev/… tür" biçimindedir; ötekiler uyarıdır
        // Device lines read "/dev/… type"; the others are warnings
        let devices = output.split(separator: "\n")
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { $0.count == 2 && $0[0].hasPrefix("/dev/") }
        guard let whole = devices.first(where: { $0[1].hasSuffix("_partition_scheme") })?[0]
        else {
            throw FixtureError(operation: "no device for \(path): \(output)", code: ENXIO)
        }
        disk = whole
        do {
            // APFS'te birim, türeyen diskte durur / With APFS the volume is on a derived disk
            let volume = devices.first {
                fileSystem == "APFS"
                    ? $0[1].hasPrefix("41504653-") || $0[1] == "Apple_APFS_Volume"
                    : !$0[1].hasSuffix("_partition_scheme")
            }?[0]
            guard let volume else {
                throw FixtureError(operation: "no volume in: \(output)", code: ENXIO)
            }
            try mount(volume, fileSystem: fileSystem, ignoresOwnership: ignoresOwnership ?? true)
        } catch {
            _ = try? Self.run("/usr/bin/hdiutil", "detach", disk)
            throw error
        }
    }

    /// Ağaç silinmeden önce çağrılmalıdır. Birim meşgulse hata verir; yeniden denenebilir.
    /// Must be called before the tree is removed. Throws while the volume is busy; can be tried
    /// again.
    public func eject() throws {
        Self.oneAtATime.lock()
        defer { Self.oneAtATime.unlock() }
        if isMounted {
            try Self.run("/sbin/umount", mountPoint)
            isMounted = false
        }
        try Self.run("/usr/bin/hdiutil", "detach", disk)
    }

    /// Yeni takılan aygıt kısa süre reddedilebilir: birkaç saniye yinelenir, sonra hata verilir.
    /// Parola sorabilecek bir araca hiç dönülmez.
    ///
    /// A device attached just now can be refused: tried again for some seconds, then an error.
    /// No tool that could ask for a password is ever turned to.
    private func mount(_ volume: String, fileSystem: String, ignoresOwnership: Bool) throws {
        let types = ["APFS": "apfs", "HFS+": "hfs", "MS-DOS": "msdos", "ExFAT": "exfat"]
        guard let type = types[fileSystem], Self.canMount(fileSystem) else {
            throw FixtureError(
                operation: "\(fileSystem) cannot be mounted without rights", code: ENOTSUP)
        }
        // MS-DOS'un çekirdek uzantısını yüklemek hak ister; FSKit modülü istemez
        // Loading the kernel extension of MS-DOS needs rights; its FSKit module does not
        let arguments =
            (type == "msdos" ? ["-F"] : [])
            + [
                "-t", type, "-o", "nobrowse," + (ignoresOwnership ? "noowners" : "owners"),
                volume, mountPoint,
            ]
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            do {
                try Self.run("/sbin/mount", arguments)
                isMounted = true
                return
            } catch {
                guard ContinuousClock.now < deadline else {
                    throw FixtureError(
                        operation: "could not mount \(volume) without rights: \(error)",
                        code: EPERM)
                }
                usleep(500_000)
            }
        }
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: String...) throws -> String {
        try run(tool, arguments)
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        // `fts` sürecin çalışma klasörünü değiştirir; verilmezse `Process` onu okur ve o arada
        // silinen bir klasör yüzünden başlatma başarısız olabilir
        // `fts` changes the working folder of the process; without this `Process` reads it, and
        // the launch can fail on a folder that was removed meanwhile
        process.currentDirectoryURL = URL(filePath: "/", directoryHint: .isDirectory)
        // Boru değil dosya: aracın geride bıraktığı bir yardımcı süreç okumayı bekletemez
        // A file, not a pipe: a helper the tool leaves behind cannot keep the read waiting
        let log = FileManager.default.temporaryDirectory.appending(
            path: "mounted-image-\(UUID().uuidString).log")
        try Data().write(to: log)
        defer { try? FileManager.default.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard process.terminationStatus == 0 else {
            throw ToolError(
                command: "\(tool) \(arguments.prefix(3).joined(separator: " "))",
                status: process.terminationStatus, output: text)
        }
        return text
    }
}

/// Aracın kendi iletisini ve çıkış kodunu taşır / Carries the tool's own message and exit status
private struct ToolError: Error, CustomStringConvertible {
    let command: String
    let status: Int32
    let output: String

    var description: String {
        "\(command): exit \(status): \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
