import Darwin
import Foundation

/// Fixture ağacının içine bağlanan geçici bir disk imajı.
/// A temporary disk image mounted inside a fixture tree.
public final class MountedImage {
    private let tree: FixtureTree
    private let mountPoint: String

    /// `image` ve `mountPoint` ağaca göredir; `mountPoint` boş bir klasör olmalıdır.
    /// `image` and `mountPoint` are relative to the tree; `mountPoint` must be an empty folder.
    public init(
        in tree: FixtureTree, image: String, mountPoint: String, fileSystem: String = "APFS"
    ) throws {
        self.tree = tree
        self.mountPoint = tree.path(mountPoint)
        // `diskutil image` HFS+ oluşturamaz / `diskutil image` cannot make HFS+
        if fileSystem == "HFS+" {
            try Self.run(
                "/usr/bin/hdiutil", "create", "-size", "40m", "-fs", fileSystem, "-volname",
                "Fixture", tree.path(image))
            try Self.run(
                "/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", self.mountPoint,
                tree.path(image))
        } else {
            try Self.run(
                "/usr/sbin/diskutil", "image", "create", "blank", "--size", "40m", "--fs",
                fileSystem, "--volumeName", "Fixture", tree.path(image))
            try Self.run(
                "/usr/sbin/diskutil", "image", "attach", "--nobrowse", "--mountPoint",
                self.mountPoint, tree.path(image))
        }
    }

    /// Ağaç silinmeden önce çağrılmalıdır / Must be called before the tree is removed
    public func eject() throws {
        try Self.run("/usr/sbin/diskutil", "eject", mountPoint)
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        // `fts` sürecin çalışma klasörünü değiştirir; verilmezse `Process` onu okur ve o arada
        // silinen bir klasör yüzünden başlatma başarısız olabilir
        // `fts` changes the working folder of the process; without this `Process` reads it, and
        // the launch can fail on a folder that was removed meanwhile
        process.currentDirectoryURL = URL(filePath: "/", directoryHint: .isDirectory)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw FixtureError(
                operation: "\(tool) \(arguments.prefix(3).joined(separator: " "))", code: EIO)
        }
    }
}
