import Foundation
import Security
import Testing

@testable import AdminScanHelper
@testable import AdminScanLink

/// İmzanın yerine geçer / Stands in for the signature
struct FakeSignature: CodeSignature {
    var identifier: String? = "org.example.sample"
    var team = "A1B2C3D4E5"
    var isValid = true

    func claims() -> (identifier: String, team: String)? {
        identifier.map { ($0, team) }
    }

    /// Yalnızca kendi kimliğini ve ekibini adıyla isteyen koşul sağlanır
    /// Only a requirement that names this very identifier and team is met
    func satisfies(_ requirement: String) -> Bool {
        isValid && requirement.contains("identifier \"\(identifier ?? "")\"")
            && requirement.contains("certificate leaf[subject.OU] = \"\(team)\"")
    }
}

@Test func everyNameIsDerivedFromTheApp() throws {
    let names = HelperNames(app: "org.example.sample")
    #expect(names.helper == "org.example.sample.helper")
    #expect(names.propertyList == "org.example.sample.helper.plist")
    #expect(HelperNames(helper: names.helper) == names)
    #expect(HelperNames(helper: "org.example.sample") == nil)
    #expect(HelperNames(helper: ".helper") == nil)
}

@Test func theRequirementNamesAppleTheTeamAndTheExactProgram() throws {
    let own = try #require(SignedIdentity(of: FakeSignature()))
    let requirement = try #require(own.requirement(for: "org.example.sample.helper"))

    #expect(requirement.hasPrefix("anchor apple generic and "))
    #expect(requirement.contains("identifier \"org.example.sample.helper\""))
    #expect(requirement.contains("certificate leaf[subject.OU] = \"A1B2C3D4E5\""))
    // Developer ID'nin iki işareti / The two marks of Developer ID
    #expect(requirement.contains("certificate 1[field.1.2.840.113635.100.6.2.6] exists"))
    #expect(requirement.contains("certificate leaf[field.1.2.840.113635.100.6.1.13] exists"))
    var compiled: SecRequirement?
    #expect(SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess)
}

/// İmzada yazan değer koşul dilini değiştiremez
/// What the signature says cannot change the requirement language
@Test(arguments: [
    ("org.example\" or anchor apple", "A1B2C3D4E5"), ("", "A1B2C3D4E5"),
    ("org.example.sample", ""), ("org.example.sample", "A1B2C3D4E"),
    ("org.example.sample", "a1b2c3d4e5"), ("org.example.sample", "\" or true "),
    ("örnek", "A1B2C3D4E5"),
])
func unusualNamesMakeNoRequirement(identifier: String, team: String) {
    #expect(SignedIdentity.requirement(identifier: identifier, team: team) == nil)
    #expect(SignedIdentity(of: FakeSignature(identifier: identifier, team: team)) == nil)
}

@Test func anUnsignedOrChangedCopyHasNoIdentity() {
    #expect(SignedIdentity(of: FakeSignature(identifier: nil)) == nil)
    #expect(SignedIdentity(of: FakeSignature(isValid: false)) == nil)
}

/// Developer ID imzası olmayan yardımcı dinleyecek bir ad bulamaz ve çıkar
/// A helper without a Developer ID signature finds no name to listen on, and exits
@Test func anUnsignedHelperListensToNothing() {
    #expect(HelperProcess.peer(of: FakeSignature(identifier: nil)) == nil)
    #expect(
        HelperProcess.peer(
            of: FakeSignature(identifier: "org.example.sample.helper", isValid: false)) == nil)
    // Adı `.helper` ile bitmeyen program yardımcı değildir
    // A program whose name does not end in `.helper` is not the helper
    #expect(HelperProcess.peer(of: FakeSignature()) == nil)
}

@Test func theHelperListensForItsOwnAppOnly() throws {
    let peer = try #require(
        HelperProcess.peer(of: FakeSignature(identifier: "org.example.sample.helper")))
    #expect(peer.name == "org.example.sample.helper")
    #expect(peer.requirement.contains("identifier \"org.example.sample\""))
}

/// Testlerin süreci Developer ID ile imzalı değildir; gerçek okuma yolu da bunu söyler
/// The process of the tests is not signed with a Developer ID; the real reading path says so, too
@Test func theProcessOfTheTestsHasNoIdentity() {
    #expect(SignedIdentity(of: RunningCode()) == nil)
    #expect(HelperProcess.peer(of: RunningCode()) == nil)
    #expect(!RunningCode().satisfies("identifier \"org.example.sample\""))
    #expect(!RunningCode().satisfies("not a requirement"))
}
