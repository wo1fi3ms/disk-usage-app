import AdminScan
import Foundation
import TestSupport
import Testing

@testable import AdminScanHelper
@testable import ScanCore
@testable import TrashCore

private struct NothingIsMoved: Error {}

/// Uydurma ev; taşıma işlevi hep hata verir / A made-up home; its move always fails
private func service(home: String) -> SystemTrashService {
    SystemTrashService(
        environment: TrashEnvironment(
            userID: getuid(), homePath: home, applicationPath: "/no-such-folder/Test.app",
            application: ApplicationIdentity(key: FileKey(device: -1, inode: 0)),
            runningApplications: { [] }, syncState: { _ in SyncState() },
            moveToTrash: { _ in throw NothingIsMoved() }))
}

/// Yardımcı artık ortada yokken de: engel ağaçtaki işaretten gelir
/// Also when the helper is long gone: the block comes from the mark in the tree
@Test func whatTheHelperReadCannotBeMoved() throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in [
        "outer", "outer/middle", "outer/middle/closed", "outer/middle/closed/sub", "stays",
        "stays/closed", "plain",
    ] {
        try fixture.directory(folder)
    }
    try fixture.file("outer/middle/closed/file", size: 10)
    try fixture.file("outer/middle/closed/sub/file", size: 10)
    try fixture.file("outer/own", size: 10)
    try fixture.file("plain/file", size: 10)
    try fixture.restrict("outer/middle/closed", mode: 0o000)
    try fixture.restrict("stays/closed", mode: 0o000)
    let lease = lease(fixture)
    let own = try scanner().scan(lease)
    chmod(fixture.path("outer/middle/closed"), 0o755)
    let result = try merged(own, system: system())
    let service = service(home: fixture.root)

    func verdict(_ path: String, in tree: any TreeReading, of base: ScanTree) throws -> TrashVerdict
    {
        let review = try #require(
            service.review([try node(path, in: base)], in: tree, lease: lease).first)
        if case .blocked = review.verdict {
            #expect(review.confirmed() == nil)
        }
        return review.verdict
    }

    let helperItems = [
        "outer/middle/closed", "outer/middle/closed/file", "outer/middle/closed/sub",
        "outer/middle/closed/sub/file",
    ]
    for tree in [result, TreeOverlay(result)] as [any TreeReading] {
        for path in helperItems {
            #expect(try verdict(path, in: tree, of: result) == .blocked(.readByHelper), "\(path)")
        }
        #expect(
            try verdict("outer", in: tree, of: result)
                == .blocked(.containsItemsReadByHelper("middle/closed")))
        #expect(
            try verdict("outer/middle", in: tree, of: result)
                == .blocked(.containsItemsReadByHelper("closed")))
    }
    // Yardımcının dokunmadığı öğelerin sonucu değişmez
    // Nothing changes for items the helper had no part in
    for path in ["outer/own", "plain", "plain/file", "stays", "stays/closed"] {
        #expect(
            try verdict(path, in: result, of: result) == verdict(path, in: own, of: own), "\(path)")
    }
    #expect(try verdict("plain/file", in: result, of: result) == .allowed)
}

/// Yardımcının mantığı klasörleri kirasız, yoluyla açar; uygulamaya girmemelidir
/// The logic of the helper opens folders by path and without a lease; it must stay out of the app
@Test func theAppDoesNotImportTheHelper() throws {
    let repository = URL(filePath: #filePath).appending(path: "../../../../..").standardized
    let app = repository.appending(path: "App")
    let files = try #require(
        FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
    var count = 0
    for case let file as URL in files where file.pathExtension == "swift" {
        count += 1
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("import AdminScanHelper"), "\(file.lastPathComponent)")
    }
    #expect(count > 0)
}
