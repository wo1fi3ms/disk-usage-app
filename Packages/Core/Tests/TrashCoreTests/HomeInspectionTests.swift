import Darwin
import Foundation
import LeasedAccess
import ScanCore
import TestSupport
import Testing

@testable import TrashCore

/// Başlangıç diskinin kuralları, geçici klasördeki uydurma bir evde. Yalnızca okuyan
/// `ItemInspector` kullanılır; servis çağrılmaz ve ortamın taşıma işlevi hep hata verir.
/// The rules of the start-up disk, in a made-up home folder inside a temporary folder. Only
/// `ItemInspector` is used, which reads; the service is not called, and the move of this
/// environment always fails.
private struct HomeFixture {
    let tree: FixtureTree
    var environment: TrashEnvironment

    init(_ folders: [String], files: [String] = []) throws {
        tree = try FixtureTree()
        try tree.directory("home")
        for folder in folders {
            try tree.directory("home/" + folder)
        }
        for file in files {
            try tree.file("home/" + file, size: 10)
        }
        environment = TrashCoreTests.environment(home: tree.path("home"))
    }

    func verdict(_ path: String) throws -> TrashVerdict {
        let session = try Session(tree, "home", environment: environment)
        let target = TrashTarget(try session.node(path), in: session.scanned)
        return try ItemInspector(environment: environment, lease: session.lease)
            .inspect(target).verdict
    }
}

@Test func aHomeFolderOnTheStartupDisk() throws {
    let home = try HomeFixture(
        [
            "Documents", "Library", "Library/Keychains", "Library/Caches", "Library/Caches/App",
            ".ssh", ".Trash", "Tool.app", "Tool.app/Contents", "Projects", "Projects/.git",
            "Library/CloudStorage", "Library/CloudStorage/Provider",
            "Library/CloudStorage/Provider/folder", "Library/Mobile Documents",
            "Library/Mobile Documents/com~apple~CloudDocs",
            "Library/Mobile Documents/com~apple~CloudDocs/folder", "Bundle", "Bundle/part",
        ],
        files: [
            "Documents/file", "Library/Keychains/login", ".ssh/key", ".Trash/old",
            "Tool.app/Contents/tool",
        ])
    defer { home.tree.remove() }
    // Uzantısız paket yalnızca Finder bitinden tanınır
    // A package without an ending is known only by the bit Finder sets
    var finderInfo = [UInt8](repeating: 0, count: 32)
    finderInfo[8] = 0x20
    try #require(
        setxattr(home.tree.path("home/Bundle"), "com.apple.FinderInfo", finderInfo, 32, 0, 0) == 0)
    let allowed = ["Documents/file", "Tool.app", "Projects", "Projects/.git", "Bundle"]
    for path in allowed {
        #expect(try home.verdict(path) == .allowed, "\(path)")
    }
    let blocked: [String: BlockReason] = [
        "Documents": .protectedFolder, "Library": .protectedFolder,
        "Library/Caches": .libraryFolder, "Library/Keychains": .keychains,
        "Library/Keychains/login": .keychains, ".Trash": .alreadyInTrash,
        ".Trash/old": .alreadyInTrash, "Tool.app/Contents": .insidePackage,
        "Bundle/part": .insidePackage, "Library/CloudStorage": .syncRoot,
        "Library/CloudStorage/Provider": .syncRoot,
        "Library/Mobile Documents/com~apple~CloudDocs": .syncRoot,
    ]
    for (path, reason) in blocked {
        #expect(try home.verdict(path) == .blocked(reason), "\(path)")
    }
    #expect(try home.verdict("Library/Caches/App").concernKinds == [.insideLibrary])
    #expect(try home.verdict(".ssh").concernKinds == [.hiddenHomeItem])
    #expect(try home.verdict(".ssh/key").concernKinds == [.hiddenHomeItem])
    for folder in ["CloudStorage/Provider", "Mobile Documents/com~apple~CloudDocs"] {
        #expect(
            try home.verdict("Library/" + folder + "/folder").concernKinds == [
                .synced, .insideLibrary,
            ])
    }
}

/// Bulut klasörlerinin yeri bir bağla başka yere alınmışsa kimliğinden tanınır
/// If the place of the cloud folders was moved elsewhere with a link, its identity tells
@Test func cloudFoldersBehindALinkAreSyncRoots() throws {
    let home = try HomeFixture([
        "Library", "outer", "outer/clouds", "outer/clouds/Provider",
        "outer/clouds/Provider/folder",
    ])
    defer { home.tree.remove() }
    #expect(try home.verdict("outer/clouds") == .allowed)
    try home.tree.symbolicLink("home/Library/CloudStorage", to: "../outer/clouds")
    #expect(try home.verdict("outer/clouds/Provider") == .blocked(.syncRoot))
    #expect(try home.verdict("outer/clouds/Provider/folder").concernKinds == [.synced])
    // Klasörleri listelenemese de korunur / Protected even if its folders cannot be listed
    let clouds = home.tree.path("home/outer/clouds")
    for mode: mode_t in [0o755, 0] {
        try #require(chmod(clouds, mode) == 0)
        #expect(try home.verdict("outer/clouds") == .blocked(.syncRoot))
        #expect(try home.verdict("outer") == .blocked(.containsSyncRoot("clouds")))
    }
    chmod(clouds, 0o755)
}

@Test func theHomePathMayBeSpelledDifferently() throws {
    var home = try HomeFixture(["Documents"], files: ["Documents/file"])
    defer { home.tree.remove() }
    // Büyük harfle yazılan yolu dosya sistemi aynı klasöre götürür
    // The file system takes the upper case spelling to the same folder
    try #require(exists(home.tree.path("HOME")), "needs a case-insensitive volume")
    home.environment.homePath = home.tree.path("HOME")
    #expect(try home.verdict("Documents/file") == .allowed)
    #expect(try home.verdict("Documents") == .blocked(.protectedFolder))
    try home.tree.symbolicLink("link", to: "home")
    home.environment.homePath = home.tree.path("link")
    #expect(try home.verdict("Documents/file") == .allowed)
    #expect(try home.verdict("Documents") == .blocked(.protectedFolder))
}

@Test func theTargetOfALinkedStandardFolderIsProtected() throws {
    let home = try HomeFixture(["media", "outer", "outer/films"])
    defer { home.tree.remove() }
    try home.tree.symbolicLink("home/Pictures", to: "media")
    try home.tree.symbolicLink("home/Movies", to: "outer/films")
    #expect(try home.verdict("media") == .blocked(.protectedFolder))
    #expect(try home.verdict("Pictures") == .blocked(.protectedFolder))
    #expect(try home.verdict("outer") == .blocked(.containsProtectedFolder("films")))
}

@Test func withoutAHomeFolderNothingIsAllowed() throws {
    var home = try HomeFixture(["Projects"])
    defer { home.tree.remove() }
    home.environment.homePath = home.tree.path("nowhere")
    #expect(throws: InspectionFailure.missing) { try home.verdict("Projects") }
    home.environment.homePath = home.tree.path("home/Projects")
    // Ev başka yerde: geçici klasör izin listesinde değildir
    // The home folder is elsewhere: the temporary folder is not on the allow list
    #expect(try home.verdict("Projects") == .blocked(.protectedFolder))
}

@Test func withoutKnowingThisApplicationNothingIsAllowed() throws {
    var home = try HomeFixture(["Projects"])
    defer { home.tree.remove() }
    home.environment.application = nil
    #expect(throws: InspectionFailure.applicationNotFound) { try home.verdict("Projects") }
    // Yolunda duran başka bir paket onun yerine geçmez
    // Another bundle at its path does not stand in for it
    home.environment.applicationPath = home.tree.path("home/Projects")
    #expect(throws: InspectionFailure.applicationNotFound) { try home.verdict("Projects") }
}

@Test func aProtectedFolderThatCannotBeReachedIsAnError() throws {
    let home = try HomeFixture(["Projects", "closed", "closed/pictures"])
    defer { home.tree.remove() }
    try home.tree.symbolicLink("home/Pictures", to: "closed/pictures")
    let closed = home.tree.path("home/closed")
    try #require(chmod(closed, 0) == 0)
    defer { chmod(closed, 0o755) }
    #expect(throws: InspectionFailure.permissionDenied) { try home.verdict("Projects") }
}

/// Yalnızca soran sistem işlevi; geçici klasördeki öğeler eşzamanlanmaz
/// The function that asks the system, nothing else; items in the temporary folder are not synced
@Test func ordinaryItemsAreNotSynced() throws {
    let home = try HomeFixture(["Projects"], files: ["file"])
    defer { home.tree.remove() }
    let folder = URL(filePath: home.tree.path("home/Projects"), directoryHint: .isDirectory)
    #expect(TrashEnvironment.askForSyncState(folder) == SyncState())
    let file = URL(filePath: home.tree.path("home/file"), directoryHint: .notDirectory)
    #expect(TrashEnvironment.askForSyncState(file) == SyncState())
}

@Test func nothingIsLookedAtWhileDownloadsAreOn() throws {
    var home = try HomeFixture(["Projects"])
    defer { home.tree.remove() }
    home.environment.downloadsAreDisabled = { false }
    #expect(throws: InspectionFailure.downloadPolicyNotInEffect) { try home.verdict("Projects") }
}

@Test func aPathTooLongForTheMoveIsRefused() throws {
    let home = try HomeFixture([])
    defer { home.tree.remove() }
    try home.tree.deepFolders("home/deep", levels: 40, name: String(repeating: "d", count: 40))
    // Üst klasörün derinliği taşımayı engellemez; içi okunamayan bölüm sayılır
    // The folder on top can be moved; what is too deep counts as not read
    #expect(try home.verdict("deep").concernKinds == [.unreadable])
    let session = try Session(home.tree, "home", environment: home.environment)
    var node = try session.node("deep")
    while let child = session.scanned.children(of: node).first {
        node = child
    }
    let inspector = ItemInspector(environment: home.environment, lease: session.lease)
    #expect(throws: InspectionFailure.pathTooLong) {
        try inspector.inspect(TrashTarget(node, in: session.scanned))
    }
}

/// Yalnızca iki klasörün kendisine bakar, listelemez / Looks at two folders only, lists nothing
@Test(arguments: ["/usr/local", "/Applications"])
func aFirmlinkedFolderIsPlacedOnTheDataVolume(path: String) throws {
    let folder = try OpenFolder(path)
    let canonical = try folder.canonicalPath()
    #expect(canonical == "/System/Volumes/Data" + path)
    #expect(PathComponents(canonical) == PathComponents(path))
    var status = stat()
    #expect(lstat(path, &status) == 0)
    #expect(try folder.key() == ItemStatus(status).key)
}

@Test func theFakeServiceMovesNothing() throws {
    let home = try HomeFixture(["Projects"], files: ["one", "two"])
    defer { home.tree.remove() }
    let session = try Session(home.tree, "home", environment: home.environment)
    let fake = FakeTrashService(
        verdict: { $0.hasSuffix("two") ? .blocked(.locked) : .allowed },
        outcome: { _ in .notMoved(.failed(.permissionDenied)) })
    let nodes = [try session.node("one"), try session.node("two")]
    let reviews = fake.review(nodes, in: session.scanned, lease: session.lease)
    #expect(reviews.map(\.verdict) == [.allowed, .blocked(.locked)])
    let report = fake.move(reviews.compactMap { $0.confirmed() }, lease: session.lease)
    #expect(report.entries.map(\.outcome) == [.notMoved(.failed(.permissionDenied))])
    #expect(report.movedNodes.isEmpty)
    #expect(fake.requestedPaths == [home.tree.path("home/one")])
    #expect(exists(home.tree.path("home/one")))
}
