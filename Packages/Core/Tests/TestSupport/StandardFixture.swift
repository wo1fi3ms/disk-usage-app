extension FixtureTree {
    /// Testlerin ortak ağacında geçen adlar / Names used by the shared tree of the tests
    public enum Name {
        public static let emoji = "\u{1F4C1} \u{2615}\u{FE0F}.txt"
        /// Ayrık biçimde "é" / "é" in decomposed form
        public static let decomposed = "de\u{0301}composed.txt"
        public static let longest = String(repeating: "n", count: 255)
        public static let deepLevel = String(repeating: "d", count: 40)
        public static let deepLevels = 60
    }

    public static func standard() throws -> FixtureTree {
        let tree = try FixtureTree()

        try tree.file("small", size: 5)
        try tree.file("empty-file")
        try tree.file("big", size: 100_000)
        try tree.hardLink("hard-link", to: "big")
        try tree.directory("nested")
        try tree.hardLink("nested/hard-link", to: "big")
        try tree.clone("nested/clone", of: "big")
        try tree.sparseFile("sparse", length: 100_000_000)
        try tree.compressedFile("compressed", length: 60_000)
        try tree.file("forked", size: 1)
        try tree.resourceFork("forked", size: 50_000)
        try tree.fifo("pipe")

        try tree.symbolicLink("link-to-file", to: "big")
        try tree.symbolicLink("link-to-folder", to: "nested")
        try tree.symbolicLink("loop", to: ".")
        try tree.symbolicLink("first", to: "second")
        try tree.symbolicLink("second", to: "first")
        try tree.symbolicLink("dangling", to: "missing")

        try tree.directory("locked")
        try tree.file("locked/hidden", size: 10)
        try tree.restrict("locked", mode: 0o000)
        try tree.directory("no-search")
        try tree.file("no-search/hidden", size: 10)
        try tree.restrict("no-search", mode: 0o444)

        try tree.directory("names")
        try tree.file("names/" + Name.emoji, size: 1)
        try tree.file("names/" + Name.decomposed, size: 1)
        try tree.file("names/" + Name.longest, size: 1)

        try tree.deepFolders("deep", levels: Name.deepLevels, name: Name.deepLevel)
        try tree.directory("empty-folder")
        try tree.directory("Sample.app")
        try tree.directory("Sample.app/Contents")
        try tree.directory("Sample.app/Contents/MacOS")
        try tree.file("Sample.app/Contents/MacOS/tool", size: 9_000)

        // Nanosaniyeler de karşılaştırılsın; klasör zamanları en son verilir
        // So nanoseconds are compared too; folder times are set last
        try tree.setModificationTime("small", seconds: 1_000_000_000, nanoseconds: 123_456_789)
        try tree.setModificationTime("empty-file", seconds: 0, nanoseconds: 0)
        try tree.setModificationTime("link-to-file", seconds: 1_100_000_000, nanoseconds: 7)
        try tree.setModificationTime("nested", seconds: 1_200_000_000, nanoseconds: 999_999_999)
        return tree
    }
}
