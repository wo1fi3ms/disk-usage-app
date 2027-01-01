import AdminScan
import Foundation
import TestSupport
import Testing

@testable import AdminScanHelper
@testable import ScanCore

/// Tohumlu; hata veren koşu yeniden kurulabilir / Seeded, so a failing run can be repeated
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    /// SplitMix64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

private func damaged(_ chunks: [Data], _ random: inout SeededGenerator) -> [Data] {
    var chunks = chunks.map { Array($0) }
    for _ in 0..<Int.random(in: 1...3, using: &random) {
        guard let index = chunks.indices.randomElement(using: &random), !chunks[index].isEmpty
        else {
            return chunks.map { Data($0) }
        }
        let position = Int.random(in: 0..<chunks[index].count, using: &random)
        switch Int.random(in: 0..<9, using: &random) {
        case 0, 1, 2: chunks[index][position] = .random(in: 0...255, using: &random)
        case 3: chunks[index][position] ^= 1 << UInt8.random(in: 0..<8, using: &random)
        case 4: chunks[index].removeSubrange(position...)
        case 5: chunks[index].insert(.random(in: 0...255, using: &random), at: position)
        case 6: chunks.insert(chunks[index], at: index)
        case 7: chunks.remove(at: index)
        default:
            let other = chunks.indices.randomElement(using: &random)!
            chunks.swapAt(index, other)
        }
    }
    return chunks.map { Data($0) }
}

/// Zarar görmüş yanıt ya reddedilir ya da kurallara uyan bir ağaç verir: kullanıcının kendi
/// bulduğu hiçbir şey eksilmez ve yabancı bir yere bir şey eklenmez.
/// A damaged answer is either refused or gives a tree that keeps the rules: nothing the user's own
/// scan found is lost, and nothing is added anywhere else.
@Test(arguments: 0..<8 as Range<UInt64>)
func damagedAnswersNeverBreakAnything(seed: UInt64) throws {
    let fixture = try FixtureTree()
    defer { fixture.remove() }
    for folder in ["a", "a/sub", "a/sub/deep", "b", "open"] {
        try fixture.directory(folder)
    }
    try fixture.file("open/file", size: 9_000)
    try fixture.hardLink("a/link", to: "open/file")
    try fixture.clone("a/sub/copy", of: "open/file")
    try fixture.symbolicLink("a/sub/deep/link", to: "/")
    try fixture.file("b/one", size: 10)
    for folder in ["a", "b"] {
        try fixture.restrict(folder, mode: 0o000)
    }
    let own = try scanner().scan(lease(fixture))
    let before = Snapshot(own, keepsMark: true)
    for folder in ["a", "b"] {
        chmod(fixture.path(folder), 0o755)
    }
    let request = try #require(AdminScanRequest(for: own, scan: 7))
    let chunks = answerChunks(to: request, system: system { $0.chunkSize = 150 })
    #expect(chunks.count > 2)
    var random = SeededGenerator(seed: seed)
    var accepted = 0
    var refused = 0

    for _ in 0..<1_500 {
        let broken = damaged(chunks, &random)
        do throws(AdminScanError) {
            let tree = try merged(request, broken)
            accepted += 1
            let snapshot = Snapshot(tree, keepsMark: true)
            for (path, entry) in before.entries {
                let now = try? #require(snapshot.entries[path], "\(path) is gone")
                #expect(now?.inode == entry.inode && now?.kind == entry.kind)
            }
            for (path, entry) in snapshot.entries where before.entries[path] == nil {
                #expect(entry.flags.contains(.readByHelper))
                #expect(
                    path.hasPrefix(fixture.path("a/")) || path.hasPrefix(fixture.path("b/")))
            }
        } catch {
            refused += 1
        }
    }

    #expect(accepted > 0 && refused > 0, "seed \(seed): \(accepted) / \(refused)")
    #expect(Snapshot(own, keepsMark: true) == before)
}

/// Zarar görmüş istekten hiçbir zaman sade olmayan bir yol çıkmaz
/// A path that is not plain never comes out of a damaged request
@Test func damagedRequestsNeverGiveABrokenPath() throws {
    var writer = MessageWriter()
    let paths = ["/a/closed", "/a/other folder", "/b/x/y", "/b/x/z"]
    writer.add(AdminScanFormat.version)
    writer.add(UInt64(7))
    writer.add(UInt32(paths.count))
    for (number, path) in paths.enumerated() {
        writer.add(Int32(1))
        writer.add(UInt64(number))
        writer.add(number == 1 ? UUID() : nil)
        writer.add(UInt16(path.utf8.count))
        writer.add(path.utf8)
    }
    let message = Data(writer.bytes)
    #expect(try ParsedRequest(message).folders.count == paths.count)
    var random = SeededGenerator(seed: 1)
    var accepted = 0

    for _ in 0..<20_000 {
        for broken in damaged([message], &random) {
            guard let request = try? ParsedRequest(broken) else {
                continue
            }
            accepted += 1
            for folder in request.folders {
                let names = folder.path.split(separator: 47, omittingEmptySubsequences: false)
                #expect(folder.path.first == 47 && !folder.path.contains(0))
                #expect(!names.dropFirst().contains { $0.isEmpty || $0 == [46] || $0 == [46, 46] })
            }
        }
    }
    #expect(accepted > 0)
}
