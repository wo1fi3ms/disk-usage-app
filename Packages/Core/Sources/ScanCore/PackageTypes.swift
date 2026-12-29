import UniformTypeIdentifiers

/// Bir klasör adının Finder'ın tek öğe gibi gösterdiği bir paket olup olmadığını uzantısından
/// söyler (`.app`, `.photoslibrary`). Uzantı başına bir kez sisteme sorulur.
///
/// Tells from its extension whether a folder name is a package that Finder shows as one item
/// (`.app`, `.photoslibrary`). The system is asked once per extension.
struct PackageTypes {
    private var known: [String: Bool] = [:]

    mutating func isPackage(name: some BidirectionalCollection<UInt8>) -> Bool {
        // Nokta ile başlayan adın uzantısı yoktur / A leading dot does not start an extension
        guard let dot = name.lastIndex(of: UInt8(ascii: ".")), dot != name.startIndex else {
            return false
        }
        let fileExtension = String(decoding: name[name.index(after: dot)...], as: UTF8.self)
            .lowercased()
        if let answer = known[fileExtension] {
            return answer
        }
        let type = UTType(filenameExtension: fileExtension, conformingTo: .directory)
        let answer = !fileExtension.isEmpty && type?.conforms(to: .package) == true
        known[fileExtension] = answer
        return answer
    }
}
