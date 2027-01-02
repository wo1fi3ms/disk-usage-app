import Foundation
import Security

/// Uygulamanın kimliğinden türeyen bütün adlar. Kimlik `Config/App.xcconfig` içinde durur; kod onu
/// çalışan imzadan okur, burada yazılı değildir.
/// Every name that is derived from the app's identifier. The identifier lives in
/// `Config/App.xcconfig`; the code reads it from the running signature and does not spell it out.
package struct HelperNames: Equatable, Sendable {
    package static let suffix = ".helper"

    package let app: String
    /// İmza kimliği, launchd etiketi ve Mach hizmeti; üçü aynıdır
    /// Signing identifier, launchd label and Mach service; all three are the same
    package var helper: String { app + Self.suffix }
    package var propertyList: String { helper + ".plist" }

    package init(app: String) {
        self.app = app
    }

    /// Yardımcının kendi kimliğinden / From the helper's own identifier
    package init?(helper: String) {
        guard helper.hasSuffix(Self.suffix), helper.count > Self.suffix.count else {
            return nil
        }
        app = String(helper.dropLast(Self.suffix.count))
    }
}

/// Çalışan kodun imzası; testler yerine kendilerininkini koyar
/// The signature of the running code; tests put their own in place
package protocol CodeSignature: Sendable {
    /// İmzada yazan, henüz denetlenmemiş / What the signature says, not checked yet
    func claims() -> (identifier: String, team: String)?
    /// Çalışan kod geçerli ve koşula uyuyor / The running code is valid and meets the requirement
    func satisfies(_ requirement: String) -> Bool
}

/// Sürecin kendi imzasından okunan ve doğrulanan kimlik. Ekip kaynakta, ayarlarda ya da arşivde
/// yazılı değildir. Developer ID imzası olmayan kopyada yoktur; o kopyada yardımcı hiçbir şey
/// dinlemez, uygulama da yardımcıyı ne kaydeder ne arar.
///
/// The identity read from the process's own signature and verified. The team is not written in the
/// source, the settings or the archive. A copy without a Developer ID signature has none; there the
/// helper listens to nothing and the app neither registers nor calls it.
package struct SignedIdentity: Equatable, Sendable {
    package let identifier: String
    private let team: String

    /// Önce okunur, sonra okunan değer çalışan koda karşı sınanır: bilgi kısmen diskten gelir
    /// (`SecCode.h`, `SecCodeCopySigningInformation`), sınama ise diskteki dosyanın
    /// değiştirilmesine karşı güvenlidir (`SecCodeCheckValidity`).
    /// First read, then the value is tested against the running code: the information comes partly
    /// from disk (`SecCode.h`, `SecCodeCopySigningInformation`), while the test is secure against a
    /// changed file on disk (`SecCodeCheckValidity`).
    package init?(of code: some CodeSignature) {
        guard let (identifier, team) = code.claims(),
            let requirement = Self.requirement(identifier: identifier, team: team),
            code.satisfies(requirement)
        else {
            return nil
        }
        self.identifier = identifier
        self.team = team
    }

    /// Aynı ekibin imzaladığı başka bir program için / For another program signed by the same team
    package func requirement(for identifier: String) -> String? {
        Self.requirement(identifier: identifier, team: team)
    }

    /// Apple kökü, Developer ID sertifikaları, ekip ve tam kimlik. Değerler koşul diline gireceği
    /// için biçimleri dardır.
    /// Apple anchor, the Developer ID certificates, the team and the exact identifier. The values go
    /// into the requirement language, so their form is narrow.
    package static func requirement(identifier: String, team: String) -> String? {
        let isLetterOrDigit = { (byte: UInt8) in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        guard team.utf8.count == 10,
            team.utf8.allSatisfy({ isLetterOrDigit($0) && !(97...122).contains($0) }),
            !identifier.isEmpty,
            identifier.utf8.allSatisfy({ isLetterOrDigit($0) || $0 == 45 || $0 == 46 })
        else {
            return nil
        }
        return "anchor apple generic and identifier \"\(identifier)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            + " and certificate leaf[subject.OU] = \"\(team)\""
    }
}

/// Bu sürecin kendisi / This very process
package struct RunningCode: CodeSignature {
    package init() {}

    package func claims() -> (identifier: String, team: String)? {
        guard let information = information(),
            let identifier = information[kSecCodeInfoIdentifier as String] as? String,
            let team = information[kSecCodeInfoTeamIdentifier as String] as? String
        else {
            return nil
        }
        return (identifier, team)
    }

    package func satisfies(_ requirement: String) -> Bool {
        var compiled: SecRequirement?
        guard let code = Self.code(),
            SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess,
            let compiled
        else {
            return false
        }
        return SecCodeCheckValidity(code, [], compiled) == errSecSuccess
    }

    /// İmzadaki kimlik, denetlenmeden / The identifier in the signature, not checked
    package var identifier: String? {
        information()?[kSecCodeInfoIdentifier as String] as? String
    }

    private func information() -> [String: Any]? {
        var file: SecStaticCode?
        var information: CFDictionary?
        guard let code = Self.code(), SecCodeCopyStaticCode(code, [], &file) == errSecSuccess,
            let file,
            SecCodeCopySigningInformation(
                file, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else {
            return nil
        }
        return information as? [String: Any]
    }

    private static func code() -> SecCode? {
        var code: SecCode?
        return SecCodeCopySelf([], &code) == errSecSuccess ? code : nil
    }
}
