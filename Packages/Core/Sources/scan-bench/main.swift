// Yerel ölçüm aracı; uygulamanın parçası değildir ve dağıtılmaz.
// A local measurement tool; not part of the app and not shipped.
import Darwin
import Foundation
import LeasedAccess
import ScanCore
import Synchronization

private let usage = """
    usage: scan-bench <path> [--workers 1...8] [--runs N] [--progress] [--allow-home-and-root]
    """

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

private struct Options {
    var path: String
    var workers = 8
    var runs = 5
    var reportsProgress = false
    var allowsHomeAndRoot = false
}

private func parse(_ arguments: [String]) -> Options {
    var path: String?
    var options = Options(path: "")
    var rest = arguments[...]
    func number(_ flag: String, in range: ClosedRange<Int>) -> Int {
        guard let value = rest.popFirst().flatMap(Int.init), range.contains(value) else {
            fail("\(flag) takes a number in \(range)\n\(usage)")
        }
        return value
    }
    while let argument = rest.popFirst() {
        switch argument {
        case "--workers": options.workers = number(argument, in: 1...8)
        case "--runs": options.runs = number(argument, in: 1...1000)
        case "--progress": options.reportsProgress = true
        case "--allow-home-and-root": options.allowsHomeAndRoot = true
        default:
            guard path == nil, !argument.hasPrefix("-") else {
                fail(usage)
            }
            path = argument
        }
    }
    guard let path else {
        fail(usage)
    }
    options.path = path
    return options
}

private struct Folder: Equatable {
    let device: Int32
    let inode: UInt64

    init?(_ path: String) {
        var status = stat()
        guard stat(path, &status) == 0 else {
            return nil
        }
        device = status.st_dev
        inode = status.st_ino
    }
}

/// `path` ve onu içeren klasörler / `path` and the folders that hold it
private func chain(_ path: String) -> [Folder] {
    var url = URL(filePath: path)
    var folders: [Folder] = []
    while true {
        if let folder = Folder(url.path) {
            folders.append(folder)
        }
        guard url.path != "/" else {
            return folders
        }
        url.deleteLastPathComponent()
    }
}

/// Başlangıç diski, ev klasörü, onun içi ya da onu içeren bir klasör. Ada değil kimliğe bakılır,
/// böylece bağlar ve firmlink'ler de yakalanır.
/// The start-up disk, the home folder, something in it or something that holds it. Identities are
/// compared, not names, so links and firmlinks are caught too.
private func isPersonal(_ path: String) -> Bool {
    guard let resolved = realpath(path, nil) else {
        return false
    }
    defer { free(resolved) }
    let target = String(cString: resolved)
    let home = NSHomeDirectory()
    // Kimlik okunamıyorsa güvenli tarafta kalınır / Without identities the safe answer is taken
    guard let folder = Folder(target), let homeFolder = Folder(home) else {
        return true
    }
    let holdsHome = chain(home) + chain("/System/Volumes/Data" + home)
    return holdsHome.contains(folder) || chain(target).contains(homeFolder)
}

private let options = parse(Array(CommandLine.arguments.dropFirst()))
if !options.allowsHomeAndRoot, isPersonal(options.path) {
    fail(
        "refusing to scan the start-up disk or the home folder; "
            + "pass --allow-home-and-root to do it anyway")
}
guard DatalessPolicy.disableDownloads() else {
    fail("cannot turn off the download of dataless files")
}

private let lease = AccessLease.forTesting(
    directory: URL(filePath: options.path, directoryHint: .isDirectory))
private var scanner = TreeScanner()
scanner.workers = options.workers
private let clock = ContinuousClock()
private var seconds: [Double] = []

/// Uygulama gibi, ilerleme sayaçlarıyla / As the app does it, with the progress counters
private nonisolated func scanAsTheAppDoes(
    _ scanner: TreeScanner, _ lease: AccessLease
) throws -> ScanTree {
    let scan = try scanner.start(lease)
    let done = DispatchSemaphore(value: 0)
    let box = Mutex<Result<ScanTree, any Error>?>(nil)
    Task {
        do {
            let tree = try await scan.tree()
            box.withLock { $0 = .success(tree) }
        } catch {
            box.withLock { $0 = .failure(error) }
        }
        done.signal()
    }
    done.wait()
    return try box.withLock { $0! }.get()
}

for _ in 0..<options.runs {
    var tree: ScanTree?
    let elapsed: Duration
    do {
        elapsed = try clock.measure {
            tree =
                try options.reportsProgress ? scanAsTheAppDoes(scanner, lease) : scanner.scan(lease)
        }
    } catch {
        fail("scan failed: \(error)")
    }
    seconds.append(elapsed / .seconds(1))
    guard let tree else {
        continue
    }
    if seconds.count == options.runs {
        var items = 0
        var pending = [tree.root]
        while let node = pending.popLast() {
            items += 1
            pending.append(contentsOf: tree.children(of: node))
        }
        let sizes = tree.sizes(of: tree.root)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        var loads = [Double](repeating: 0, count: 3)
        getloadavg(&loads, 3)
        let sorted = seconds.sorted()
        let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        print(
            String(
                format: "workers %d  runs %d  median %.2f s  range %.2f-%.2f s", options.workers,
                options.runs, median, sorted[0], sorted[sorted.count - 1]))
        print("items \(items)  allocated \(sizes.allocated) B  logical \(sizes.logical) B")
        print(
            String(
                format: "peak resident %.0f MB  load %.1f %.1f %.1f",
                Double(usage.ru_maxrss) / 1_000_000, loads[0], loads[1], loads[2]))
    }
}
