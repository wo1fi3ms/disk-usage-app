import ScanCore

/// Listedeki bir satırın kimliği. Grup satırı klasörünün kimliğini taşır; bir klasörde en çok
/// bir grup vardır.
/// Identifies a row of the list. A group row carries its folder; a folder has at most one group.
public enum RowID: Hashable, Sendable {
    case item(NodeID)
    case group(folder: NodeID)
}

/// Listenin bir satırında gösterilenler / What one row of the list shows
public struct ListRow: Equatable, Sendable {
    public let id: RowID
    /// Grup satırında boştur; adını arayüz sayıdan kurar
    /// Empty for a group row; the interface words it from the count
    public let name: String
    public let size: UInt64
    /// Üst klasördeki pay, 0 ile 1 arası; kökte 1 / Share of the parent, 0 to 1; 1 for the root
    public let share: Double
    public let states: [ItemState]
    public let kind: ItemKind?
    public let isExpandable: Bool
    /// Gruptaki öğe sayısı; öğe satırında 0 / Items in the group; 0 for an item row
    public let groupCount: Int
    /// Grup satırı 100 öğe daha açabilir / The group row can list 100 more
    public let canShowMore: Bool
    /// Boyut bir alt sınırdır / The size is a lower bound
    public let isLowerBound: Bool
    /// Boyut bilinmiyor; sayı yazılmaz / The size is not known; no number is written
    public let isSizeUnknown: Bool
}

/// Ayrıntı panelinde gösterilenler / What the detail panel shows
public struct ItemDetail: Equatable, Sendable {
    public let node: NodeID
    public let name: String
    public let kind: ItemKind
    public let allocated: UInt64
    /// Dosyanın uzunluğu; klasör, disk, sembolik bağ ve özel öğe için `nil`
    /// The length of a file; `nil` for a folder, disk, symbolic link and special item
    public let fileSize: UInt64?
    /// Uzunluk diskteki yerden belirgin büyükse ve nedeni biliniyorsa
    /// When the length is clearly larger than the space on disk and the reason is known
    public let lengthNote: LengthNote?
    public let share: Double?
    public let states: [ItemState]
    public let isLowerBound: Bool
    public let isSizeUnknown: Bool
    public let path: String
    /// Grup satırı seçiliyse gruptaki öğeler; panel o zaman klasörü gösterir
    /// The items of the group when a group row is selected; the panel then shows the folder
    public let selectedGroup: SelectedGroup?

    public struct SelectedGroup: Equatable, Sendable {
        public let count: Int
        public let size: UInt64
        /// Gruptaki bir öğenin boyutu eksik / An item of the group has a missing size
        public let isLowerBound: Bool
    }
}

/// Bir dosyanın uzunluğu diskte tuttuğu yerden neden büyük. Yerelde olmayan ya da başka yerde
/// sayılan dosyada nedeni kendi durum cümlesi söyler.
/// Why the length of a file is larger than the space it takes. For a file that is not local or is
/// counted elsewhere, the sentence of its state says it.
public enum LengthNote: Hashable, Sendable, CaseIterable {
    case compressed, sparse

    public var explanationKey: String {
        switch self {
        case .compressed:
            "Its file size is larger than its space on disk because it is stored compressed."
        case .sparse:
            "Its file size is larger than its space on disk because it has empty parts that take no space."
        }
    }

    /// "Belirgin": yerin en az iki katı ve en az 100 kB fazlası
    /// "Clearly": at least twice the space and at least 100 kB more
    init?(length: UInt64, allocated: UInt64, flags: NodeFlags) {
        guard flags.isDisjoint(with: [.notLocal, .countedElsewhere]), length / 2 >= allocated,
            length - min(allocated, length) >= 100_000
        else {
            return nil
        }
        if flags.contains(.compressed) {
            self = .compressed
        } else if flags.contains(.sparse) {
            self = .sparse
        } else {
            return nil
        }
    }
}

/// Adlarda satır sonu ya da yön değiştiren karakter olabilir; tek satırda bozulmasın diye
/// görünür bir işaretle değiştirilir. Yol ve Finder işlemleri özgün adı kullanır.
///
/// A name can hold line breaks or characters that change the writing direction; they are
/// replaced by a visible mark so that one line stays one line. Paths and Finder use the real name.
public func displayName(_ name: String) -> String {
    guard name.unicodeScalars.contains(where: isDisruptive) else {
        return name
    }
    var result = String.UnicodeScalarView()
    for scalar in name.unicodeScalars {
        result.append(isDisruptive(scalar) ? "\u{FFFD}" : scalar)
    }
    return String(result)
}

private func isDisruptive(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    // Denetim karakterleri, satır ve paragraf ayırıcılar, yön değiştiriciler
    // Control characters, line and paragraph separators, directional overrides and isolates
    case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069: true
    default: false
    }
}
