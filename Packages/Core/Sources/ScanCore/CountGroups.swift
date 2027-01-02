/// Bir dosya sisteminde tek bir öğe / One item of a file system
struct FileID: Hashable, Sendable {
    let device: Int32
    let inode: UInt64
}

/// Boyutu bir kez sayılan adlar, grup grup: bir dosyanın taramada görülen sabit bağları ya da
/// saf kopyalar (aynı klon kimliği ve ayrılmış boyut) ve onların bağları. Boyut yol sırasındaki ilk addadır,
/// ötekiler 0 görünür. Milyonlarca kopyada da küçük kalsın diye düz dizilerde tutulur.
///
/// The names whose size counts once, group by group: the hard links the scan saw of one file, or
/// pure copies (the same clone id and allocated size) and their links. The size is on the first name in path order
/// and the others show 0. Kept in flat arrays so that millions of copies stay small.
struct CountGroups: Sendable {
    private var members: [UInt32] = []
    /// Grup `i`, `members` içinde `starts[i]..<starts[i + 1]`
    /// Group `i` is `starts[i]..<starts[i + 1]` of `members`
    private var starts: [UInt32] = [0]
    /// Düğüm sırasında; `index()` doldurur / In node order; filled by `index()`
    private var byNode: [(node: UInt32, group: UInt32)] = []

    var count: Int { starts.count - 1 }

    mutating func reserve(_ names: Int) {
        members.reserveCapacity(names)
    }

    mutating func append(_ group: some Sequence<UInt32>) {
        members.append(contentsOf: group)
        starts.append(UInt32(members.count))
    }

    /// Bütün gruplar eklenince bir kez / Once, after all groups are in
    mutating func index() {
        byNode.reserveCapacity(members.count)
        for group in 0..<count {
            for member in self.members(of: group) {
                byNode.append((member, UInt32(group)))
            }
        }
        byNode.sort { $0.node < $1.node }
    }

    func group(of node: UInt32) -> Int? {
        let found = sortedPosition(of: node, count: byNode.count) { byNode[$0].node }
        return found.map { Int(byNode[$0].group) }
    }

    func members(of group: Int) -> ArraySlice<UInt32> {
        members[Int(starts[group])..<Int(starts[group + 1])]
    }
}

/// Artan sıralı bir dizide değerin yeri / Where a value sits in ascending order
func sortedPosition(of value: UInt32, count: Int, at: (Int) -> UInt32) -> Int? {
    var low = 0
    var high = count
    while low < high {
        let middle = (low + high) / 2
        if at(middle) < value {
            low = middle + 1
        } else {
            high = middle
        }
    }
    return low < count && at(low) == value ? low : nil
}

/// Yol sırası: kökten başlayarak ad ad, bayt olarak. Yol kurulmaz. Kökün üst düğümü kendisidir.
/// Path order: name by name from the root, as bytes. No path is built. The root is its own
/// parent.
func precedesInPathOrder(
    _ left: UInt32, _ right: UInt32, parent: (UInt32) -> UInt32,
    name: (UInt32) -> ArraySlice<UInt8>
) -> Bool {
    func depth(_ node: UInt32) -> Int {
        var node = node
        var depth = 0
        while node != 0 {
            node = parent(node)
            depth += 1
        }
        return depth
    }
    // Aynı klasördeki iki ad: derinliğe bakmak gerekmez
    // Two names in the same folder: their depth does not matter
    if left != 0, right != 0, parent(left) == parent(right) {
        return name(left).lexicographicallyPrecedes(name(right))
    }
    var a = left
    var b = right
    var depthOfA = depth(a)
    var depthOfB = depth(b)
    let leftIsShallower = depthOfA < depthOfB
    while depthOfA > depthOfB {
        a = parent(a)
        depthOfA -= 1
    }
    while depthOfB > depthOfA {
        b = parent(b)
        depthOfB -= 1
    }
    // Biri ötekinin üstü ya da kendisi / One is above the other, or they are the same
    if a == b {
        return leftIsShallower
    }
    while parent(a) != parent(b) {
        a = parent(a)
        b = parent(b)
    }
    return name(a).lexicographicallyPrecedes(name(b))
}
