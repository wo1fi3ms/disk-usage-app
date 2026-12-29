import Darwin
import Foundation

public struct FixtureError: Error, CustomStringConvertible {
    public let operation: String
    public let code: Int32

    public var description: String {
        "\(operation): \(String(cString: strerror(code)))"
    }
}

func check(_ result: Int32, _ operation: String) throws {
    if result < 0 {
        throw FixtureError(operation: operation, code: errno)
    }
}

/// Geçici klasörde kurulan bir dosya ağacı. Yalnızca kendi oluşturduğu klasörü siler.
/// A file tree built in a temporary folder. It removes only the folder it created.
public final class FixtureTree {
    private static let namePrefix = "disk-usage-fixture-"

    /// Sembolik bağsız tam yol / The full path, free of symbolic links
    public let root: String
    private var restricted: [String] = []
    private var isRemoved = false

    public init() throws {
        let pattern = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent(Self.namePrefix + "XXXXXX")
        guard let template = strdup(pattern) else {
            throw FixtureError(operation: "strdup", code: ENOMEM)
        }
        defer { free(template) }
        guard let created = mkdtemp(template) else {
            throw FixtureError(operation: "mkdtemp", code: errno)
        }
        guard let resolved = realpath(created, nil) else {
            throw FixtureError(operation: "realpath", code: errno)
        }
        defer { free(resolved) }
        root = String(cString: resolved)
    }

    deinit {
        remove()
    }

    public var url: URL {
        URL(filePath: root, directoryHint: .isDirectory)
    }

    public func path(_ relative: String) -> String {
        relative.isEmpty ? root : root + "/" + relative
    }

    public func remove() {
        guard !isRemoved, (root as NSString).lastPathComponent.hasPrefix(Self.namePrefix) else {
            return
        }
        for path in restricted {
            chmod(path, 0o700)
        }
        // `removefile` sembolik bağları izlemez ve bağlı birimlere geçmez
        // `removefile` does not follow symbolic links or cross into mounted volumes
        let flags = REMOVEFILE_RECURSIVE | REMOVEFILE_ALLOW_LONG_PATHS
        isRemoved = workingFolderLock.withLock {
            removefile(root, nil, removefile_flags_t(flags)) == 0
        }
    }

    public func directory(_ relative: String) throws {
        try check(mkdir(path(relative), 0o755), "mkdir \(relative)")
    }

    public func file(_ relative: String, size: Int = 0) throws {
        let descriptor = open(path(relative), O_WRONLY | O_CREAT | O_EXCL, 0o644)
        try check(descriptor, "create \(relative)")
        defer { close(descriptor) }
        try write(randomBytes(size), to: descriptor, operation: relative)
    }

    public func hardLink(_ relative: String, to existing: String) throws {
        try check(link(path(existing), path(relative)), "link \(relative)")
    }

    public func clone(_ relative: String, of existing: String) throws {
        try check(clonefile(path(existing), path(relative), 0), "clonefile \(relative)")
    }

    /// Var olan dosyanın başına rastgele bayt yazar; klonda yalnızca o bloklar ayrılır
    /// Writes random bytes at the start of a file; in a clone only those blocks are unshared
    public func overwrite(_ relative: String, count: Int) throws {
        let descriptor = open(path(relative), O_WRONLY)
        try check(descriptor, "open \(relative)")
        defer { close(descriptor) }
        try write(randomBytes(count), to: descriptor, operation: relative)
    }

    public func symbolicLink(_ relative: String, to target: String) throws {
        try check(symlink(target, path(relative)), "symlink \(relative)")
    }

    public func fifo(_ relative: String) throws {
        try check(mkfifo(path(relative), 0o644), "mkfifo \(relative)")
    }

    public func sparseFile(_ relative: String, length: Int) throws {
        let descriptor = open(path(relative), O_WRONLY | O_CREAT | O_EXCL, 0o644)
        try check(descriptor, "create \(relative)")
        defer { close(descriptor) }
        try check(ftruncate(descriptor, off_t(length)), "ftruncate \(relative)")
        var byte: UInt8 = 1
        try check(Int32(pwrite(descriptor, &byte, 1, off_t(length - 1))), "pwrite \(relative)")
    }

    public func resourceFork(_ relative: String, size: Int) throws {
        let bytes = randomBytes(size)
        try check(
            setxattr(path(relative), XATTR_RESOURCEFORK_NAME, bytes, bytes.count, 0, 0),
            "resource fork \(relative)")
    }

    /// APFS sıkıştırmalı dosya: içerik `com.apple.decmpfs` özniteliğinde zlib akışıdır.
    /// Öznitelikte tek blok durabildiği için `length` en çok 64 KB'tır.
    /// A compressed file: the content is a zlib stream in the `com.apple.decmpfs` attribute.
    /// The attribute holds a single block, so `length` is at most 64 KB.
    public func compressedFile(_ relative: String, length: Int) throws {
        let content = Data(repeating: UInt8(ascii: "a"), count: length)
        var attribute = Data("fpmc".utf8)
        withUnsafeBytes(of: UInt32(3).littleEndian) { attribute.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(length).littleEndian) { attribute.append(contentsOf: $0) }
        attribute.append(contentsOf: [0x78, 0x9C])
        attribute.append(try (content as NSData).compressed(using: .zlib) as Data)
        var low: UInt32 = 1
        var high: UInt32 = 0
        for byte in content {
            low = (low + UInt32(byte)) % 65521
            high = (high + low) % 65521
        }
        withUnsafeBytes(of: (high << 16 | low).bigEndian) { attribute.append(contentsOf: $0) }

        try file(relative)
        try attribute.withUnsafeBytes { bytes in
            try check(
                setxattr(
                    path(relative), "com.apple.decmpfs", bytes.baseAddress, bytes.count, 0,
                    XATTR_SHOWCOMPRESSION), "decmpfs \(relative)")
        }
        try check(chflags(path(relative), UInt32(UF_COMPRESSED)), "chflags \(relative)")
        guard FileManager.default.contents(atPath: path(relative)) == content else {
            throw FixtureError(operation: "compressed file reads back wrong", code: EIO)
        }
    }

    public func setModificationTime(_ relative: String, seconds: Int, nanoseconds: Int) throws {
        var times = [
            timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
            timespec(tv_sec: seconds, tv_nsec: nanoseconds),
        ]
        try check(
            utimensat(AT_FDCWD, path(relative), &times, AT_SYMLINK_NOFOLLOW),
            "utimensat \(relative)")
    }

    /// `remove` öncesinde izinler geri verilir / Permissions are restored before `remove`
    public func restrict(_ relative: String, mode: mode_t) throws {
        restricted.append(path(relative))
        try check(chmod(path(relative), mode), "chmod \(relative)")
    }

    /// İç içe klasörler; yol `PATH_MAX`'ı aşabildiği için her düzey `mkdirat` ile açılır.
    /// En dipte `file` adlı bir dosya bırakır.
    ///
    /// Nested folders; the path may pass `PATH_MAX`, so each level is made with `mkdirat`.
    /// Leaves a file named `file` at the bottom.
    public func deepFolders(_ relative: String, levels: Int, name: String) throws {
        try directory(relative)
        var current = open(path(relative), O_RDONLY | O_DIRECTORY)
        try check(current, "open \(relative)")
        defer { close(current) }
        for _ in 0..<levels {
            try check(mkdirat(current, name, 0o755), "mkdirat")
            let next = openat(current, name, O_RDONLY | O_DIRECTORY)
            try check(next, "openat")
            close(current)
            current = next
        }
        let descriptor = openat(current, "file", O_WRONLY | O_CREAT | O_EXCL, 0o644)
        try check(descriptor, "create deep file")
        defer { close(descriptor) }
        try write(randomBytes(10), to: descriptor, operation: "deep file")
    }

    public func move(_ relative: String, to destination: String) throws {
        try check(rename(path(relative), path(destination)), "rename \(relative)")
    }

    /// Bu ağacın içinde açık kalan tanıtıcı sayısı. Yol yerine aygıt ve inode ile eşleştirir:
    /// `F_GETPATH` `PATH_MAX`'tan derindeki bir tanıtıcıda başarısız olur.
    ///
    /// Descriptors still open inside this tree. Matches by device and inode, not by path:
    /// `F_GETPATH` fails on a descriptor deeper than `PATH_MAX`.
    public func openDescriptorCount() throws -> Int {
        let inside = Set(
            try ftsEntries(of: root).map { [UInt64(bitPattern: Int64($0.device)), $0.inode] })
        return (0..<getdtablesize()).count { descriptor in
            var status = stat()
            guard fstat(descriptor, &status) == 0 else {
                return false
            }
            return inside.contains([UInt64(bitPattern: Int64(status.st_dev)), status.st_ino])
        }
    }

    private func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        arc4random_buf(&bytes, count)
        return bytes
    }

    private func write(_ bytes: [UInt8], to descriptor: Int32, operation: String) throws {
        let written = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        guard written == bytes.count else {
            throw FixtureError(operation: "write \(operation)", code: errno)
        }
    }
}
