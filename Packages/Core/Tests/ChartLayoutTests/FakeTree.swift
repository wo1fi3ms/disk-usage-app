import CoreGraphics
import Foundation
import ScanCore

@testable import ChartLayout

/// Bellekte uydurma ağaç / A made-up tree in memory
struct FakeTree: TreeReading {
    struct Entry: Sendable {
        var name: String
        var size: UInt64
        var parent: Int?
        var children: [Int] = []
    }

    /// Uydurma bir öğe; klasörün boyutu çocuklarından gelir
    /// An invented item; a folder's size comes from its children
    struct Item {
        var name: String
        var size: UInt64
        var children: [Item]

        static func file(_ name: String, _ size: UInt64) -> Item {
            Item(name: name, size: size, children: [])
        }

        static func folder(_ name: String, _ children: [Item]) -> Item {
            Item(name: name, size: 0, children: children)
        }
    }

    private(set) var entries: [Entry] = []
    let rootPath = "/fixture"
    var root: NodeID { NodeID(index: 0) }

    init(_ children: [Item], name: String = "root") {
        add(.folder(name, children), parent: nil)
    }

    @discardableResult
    private mutating func add(_ item: Item, parent: Int?) -> Int {
        let index = entries.count
        entries.append(Entry(name: item.name, size: item.size, parent: parent))
        for child in item.children {
            let added = add(child, parent: index)
            entries[index].children.append(added)
            let (sum, overflow) = entries[index].size.addingReportingOverflow(entries[added].size)
            entries[index].size = overflow ? .max : sum
        }
        return index
    }

    private func index(_ node: NodeID) -> Int {
        // NodeID numarası paket içinde görünür / A NodeID's number is visible inside the package
        Int(node.index)
    }

    func parent(of node: NodeID) -> NodeID? {
        entries[index(node)].parent.map { NodeID(index: UInt32($0)) }
    }

    func children(of node: NodeID) -> [NodeID] {
        entries[index(node)].children.map { NodeID(index: UInt32($0)) }
    }

    func name(of node: NodeID) -> String { entries[index(node)].name }

    func sizes(of node: NodeID) -> NodeSizes {
        NodeSizes(allocated: entries[index(node)].size, logical: 0)
    }

    func flags(of node: NodeID) -> NodeFlags { [] }

    func volumeID(of node: NodeID) -> UUID? { nil }

    func identity(of node: NodeID) -> NodeIdentity {
        NodeIdentity(
            device: 1, inode: 0, modificationTime: FileTime(seconds: 0, nanoseconds: 0),
            kind: entries[index(node)].children.isEmpty ? .file : .folder, dataLength: 0)
    }
}

/// Sabit tohumlu üreteç / A generator with a fixed seed
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Her karakteri 7 nokta, satırı 15 nokta sayan ölçü
/// A measure counting 7 points a character and 15 points a line
var testText: ChartText {
    ChartText(
        measure: { CGSize(width: Double($0.count) * 7, height: 15) },
        groupName: { "\($0) smaller items" },
        shortGroupName: { "+\($0)" },
        size: { bytes, mark in
            let number = "\(bytes / 1_000_000) MB"
            return switch mark {
            case .exact: [number]
            case .atLeast: ["at least \(number)", "≥ \(number)"]
            case .unknown: ["—"]
            }
        })
}

func randomItems(_ generator: inout SeededGenerator, depth: Int) -> [FakeTree.Item] {
    let count = Int.random(in: 0...(depth < 2 ? 40 : 6), using: &generator)
    return (0..<count).map { number in
        if depth < 7, Int.random(in: 0..<3, using: &generator) == 0 {
            return .folder("folder \(number)", randomItems(&generator, depth: depth + 1))
        }
        let magnitude = Int.random(in: 0...11, using: &generator)
        let size = UInt64.random(in: 0...9, using: &generator)
        return .file("file \(number)", size * UInt64(pow(10, magnitude)))
    }
}

private func pow(_ base: UInt64, _ exponent: Int) -> UInt64 {
    (0..<exponent).reduce(1) { value, _ in value * base }
}
