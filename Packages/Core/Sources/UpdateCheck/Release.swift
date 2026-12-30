import Foundation

/// Sürüm numarası: tam olarak üç sayı. Yanıttan yalnızca bu alınır; ekranda gösterilen ve adrese
/// giren her şey bu sayılardan yeniden yazılır.
///
/// A version number: exactly three numbers. Only this is taken from an answer; whatever is shown
/// or put into an address is written again from these numbers.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    /// `1.2.3`; baştaki sıfır, işaret, boşluk ve ASCII dışı rakam kabul edilmez
    /// `1.2.3`; no leading zero, sign, space or digit outside ASCII is accepted
    public init?(_ text: some StringProtocol) {
        let parts = text.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            return nil
        }
        var numbers: [Int] = []
        for part in parts {
            guard (1...9).contains(part.count), part.allSatisfy({ (0x30...0x39).contains($0) }),
                part.count == 1 || part.first != 0x30
            else {
                return nil
            }
            numbers.append(part.reduce(0) { $0 * 10 + Int($1 - 0x30) })
        }
        (major, minor, patch) = (numbers[0], numbers[1], numbers[2])
    }

    /// Sürüm etiketi: `v1.2.3` / A release tag: `v1.2.3`
    public init?(tag: String) {
        guard tag.utf8.first == UInt8(ascii: "v") else {
            return nil
        }
        self.init(Substring(tag.utf8.dropFirst()))
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (first: AppVersion, second: AppVersion) -> Bool {
        (first.major, first.minor, first.patch) < (second.major, second.minor, second.patch)
    }
}

/// Deponun yeri, `sahip/ad`. Değeri `Config/App.xcconfig` dosyasından pakete yazılır; sürüm
/// betikleri de aynı dosyayı okur. Bütün adresler burada kurulur: hiçbiri bir yanıttan gelmez.
///
/// Where the repository is, `owner/name`. The value is written into the bundle from
/// `Config/App.xcconfig`, which the release scripts read too. Every address is built here: none
/// comes from an answer.
public struct Repository: Equatable, Sendable {
    public let owner: String
    public let name: String

    public init?(_ path: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
            parts[0].wholeMatch(of: /[A-Za-z0-9](?:-?[A-Za-z0-9])*/) != nil,
            parts[1].wholeMatch(of: /[a-z0-9]+(?:-[a-z0-9]+)*/) != nil
        else {
            return nil
        }
        owner = String(parts[0])
        name = String(parts[1])
    }

    /// GitHub'ın en son sürümü veren herkese açık adresi / GitHub's public "latest release"
    public var latestReleaseAddress: URL {
        address("https://api.github.com/repos/\(owner)/\(name)/releases/latest")
    }

    public func releasePage(_ version: AppVersion) -> URL {
        address("https://github.com/\(owner)/\(name)/releases/tag/v\(version)")
    }

    /// Cask'tan kurulmuşsa güncelleme komutu; kullanıcı kendisi çalıştırır
    /// The command that upgrades a cask install; the user runs it
    public var upgradeCommand: String {
        "brew upgrade --cask \(owner)/tap/\(name)"
    }

    private func address(_ text: String) -> URL {
        // Parçalar yukarıda dar bir kalıpla denetlendi / The parts were checked against narrow patterns
        URL(string: text)!
    }
}

/// Bir denetimin sonucu / The outcome of one check
public enum UpdateResult: Equatable, Sendable {
    case newer(AppVersion)
    case upToDate
    /// Henüz yayınlanmış bir sürüm yok / Nothing has been released yet
    case noRelease
    case offline
    case unexpected
    case rateLimited

    /// GitHub'dan bir yanıt alındı ve anlaşıldı / GitHub answered and the answer was understood
    public var isAnswer: Bool {
        switch self {
        case .newer, .upToDate, .noRelease: true
        case .offline, .unexpected, .rateLimited: false
        }
    }

    /// Yanıtın yorumu. Yalnızca durum kodu ile üç alan okunur; yanıttaki hiçbir metin ya da
    /// bağlantı dışarı çıkmaz. Taslak ve ön sürüm sayılmaz.
    ///
    /// Reads an answer. Only the status and three fields are looked at; no text and no link of the
    /// answer goes further. Drafts and pre-releases do not count.
    public static func reading(status: Int, body: Data, current: AppVersion) -> UpdateResult {
        struct Answer: Decodable {
            let tag: String
            let draft: Bool
            let prerelease: Bool

            enum CodingKeys: String, CodingKey {
                case tag = "tag_name"
                case draft
                case prerelease
            }
        }
        switch status {
        case 200:
            guard let answer = try? JSONDecoder().decode(Answer.self, from: body) else {
                return .unexpected
            }
            if answer.draft || answer.prerelease {
                return .noRelease
            }
            guard let latest = AppVersion(tag: answer.tag) else {
                return .unexpected
            }
            return latest > current ? .newer(latest) : .upToDate
        case 404:
            return .noRelease
        case 403, 429:
            return .rateLimited
        default:
            return .unexpected
        }
    }
}
