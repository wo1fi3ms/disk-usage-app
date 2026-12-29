import Darwin
import Foundation

/// Fixture ağacının içine bağlanan geçici bir disk imajı.
/// A temporary disk image mounted inside a fixture tree.
public final class MountedImage {
    private let tree: FixtureTree
    private let mountPoint: String

    /// `image` ve `mountPoint` ağaca göredir; `mountPoint` boş bir klasör olmalıdır.
    /// `ignoresOwnership` verilmezse sistemin varsayılanı geçerlidir.
    /// `image` and `mountPoint` are relative to the tree; `mountPoint` must be an empty folder.
    /// Without `ignoresOwnership` the default of the system holds.
    ///
    /// Bağlama noktası başka bir imajın içindeyse macOS `diskutil` için yönetici parolası sorar.
    /// O yüzden orada imaj bağlanmadan takılır ve `mount` ile bağlanır: bu yol sormaz, hakkı
    /// yoksa hata verir. Yalnızca APFS ve sistemin varsayılan sahipliğiyle; iç birimin köküne
    /// yazılamaz.
    /// For a mount point inside another image, macOS asks for an administrator password on
    /// behalf of `diskutil`. So there the image is attached unmounted and mounted with `mount`,
    /// which never asks and fails when it lacks the right. Only APFS with the default ownership;
    /// the root of the inner volume cannot be written to.
    public init(
        in tree: FixtureTree, image: String, mountPoint: String, fileSystem: String = "APFS",
        ignoresOwnership: Bool? = nil
    ) throws {
        self.tree = tree
        self.mountPoint = tree.path(mountPoint)
        // Başlangıç diskinde olmayan her yer iç içe sayılır; kökün kendisi de örtülmüş olabilir
        // Any place off the start-up disk counts as nested; the root itself may be covered too
        let isNested = try Self.device(of: self.mountPoint) != Self.device(of: "/")
        guard !isNested || (fileSystem == "APFS" && ignoresOwnership == nil) else {
            throw FixtureError(
                operation: "refused: \(fileSystem) with these options inside an image would "
                    + "prompt for rights",
                code: EPERM)
        }
        // `diskutil image` HFS+ oluşturamaz; APFS'te de kökü root'un olur ve sahiplik geçerliyse
        // oraya yazılamaz
        // `diskutil image` cannot make HFS+, and the root of its APFS volume belongs to root, so
        // it cannot be written to when ownership counts
        if fileSystem == "HFS+" || ignoresOwnership != nil {
            try Self.run(
                "/usr/bin/hdiutil", "create", "-size", "40m", "-fs", fileSystem, "-volname",
                "Fixture", tree.path(image))
            let owners = ignoresOwnership.map { ["-owners", $0 ? "off" : "on"] } ?? []
            try Self.run(
                "/usr/bin/hdiutil",
                ["attach", "-nobrowse"] + owners + [
                    "-mountpoint", self.mountPoint, tree.path(image),
                ])
        } else {
            try Self.run(
                "/usr/sbin/diskutil", "image", "create", "blank", "--size", "40m", "--fs",
                fileSystem, "--volumeName", "Fixture", tree.path(image))
            if isNested {
                try Self.attachAndMount(tree.path(image), at: self.mountPoint)
            } else {
                try Self.run(
                    "/usr/sbin/diskutil", "image", "attach", "--nobrowse", "--mountPoint",
                    self.mountPoint, tree.path(image))
            }
        }
    }

    /// Ağaç silinmeden önce çağrılmalıdır / Must be called before the tree is removed
    public func eject() throws {
        try Self.run("/usr/sbin/diskutil", "eject", mountPoint)
    }

    private static func device(of path: String) throws -> dev_t {
        var status = stat()
        try check(stat(path, &status), "stat \(path)")
        return status.st_dev
    }

    private static func attachAndMount(_ image: String, at mountPoint: String) throws {
        let output = try run("/usr/sbin/diskutil", "image", "attach", "--noMount", image)
        // Her satır bir aygıt ve türüdür; ilki imajın tamamıdır
        // Each line is a device and its type; the first one is the whole image
        let devices = output.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
        guard let disk = devices.first?.first.map(String.init) else {
            throw FixtureError(operation: "no device for \(image)", code: ENXIO)
        }
        do {
            guard let volume = devices.first(where: { $0.last == "Apple_APFS_Volume" })?.first
            else {
                throw FixtureError(operation: "no APFS volume in: \(output)", code: ENXIO)
            }
            try run("/sbin/mount", "-t", "apfs", "-o", "nobrowse", String(volume), mountPoint)
        } catch {
            _ = try? run("/usr/sbin/diskutil", "eject", disk)
            throw error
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
