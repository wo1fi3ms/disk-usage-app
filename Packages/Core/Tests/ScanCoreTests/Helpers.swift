import Foundation
import LeasedAccess
import TestSupport

@testable import ScanCore

func scanner() -> TreeScanner {
    DatalessPolicy.disableDownloads()
    var scanner = TreeScanner()
    // Testler koşutken birinin hata veren taraması ötekininkini engellemesin
    // Tests run side by side: the failed scans of one must not refuse those of another
    scanner.stuckWorkers = StuckWorkers()
    return scanner
}

func lease(_ fixture: FixtureTree, _ relative: String = "") -> AccessLease {
    .forTesting(directory: URL(filePath: fixture.path(relative), directoryHint: .isDirectory))
}

/// Köke göre yolun baytlarıyla düğümler. Yalnızca `TreeReading` kullanır.
/// Nodes by the bytes of their path below the root. Uses `TreeReading` only.
func nodes(of tree: some TreeReading) -> [[UInt8]: NodeID] {
    var result: [[UInt8]: NodeID] = [[]: tree.root]
    var pending: [(NodeID, [UInt8])] = [(tree.root, [])]
    while let (node, path) = pending.popLast() {
        for child in tree.children(of: node) {
            let childPath =
                path + (path.isEmpty ? [] : [UInt8(ascii: "/")]) + Array(tree.name(of: child).utf8)
            result[childPath] = child
            pending.append((child, childPath))
        }
    }
    return result
}

func node(_ path: String, in tree: some TreeReading) -> NodeID? {
    nodes(of: tree)[Array(path.utf8)]
}
