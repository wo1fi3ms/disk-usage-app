import AdminScan
import Dispatch
import Foundation
import Synchronization
import Testing

@testable import AdminScanHelper
@testable import AdminScanLink

/// Sistemin yetki hizmetinin yerine geçer ve ne istendiğini yazar
/// Stands in for the system's authorization service and notes what was asked of it
private final class FakeAuthorization: AuthorizationSource {
    private struct Session: AuthorizationSession {
        let owner: FakeAuthorization

        func hasToAskSomeone() -> Bool {
            owner.note("probe")
            return owner.probe()
        }

        func ask(prompt: String) -> Bool {
            owner.note("ask \(prompt)")
            return owner.answer()
        }

        func end() {
            owner.note("end")
        }
    }

    private let noted = Mutex<[String]>([])
    private let currentRule: AuthorizationRule?
    private let probe: @Sendable () -> Bool
    private let acceptsForm: Bool
    private let answer: @Sendable () -> Bool

    init(
        rule: AuthorizationRule? = AuthorizationRule(ruleClass: "user", group: "admin"),
        acceptsForm: Bool = true, probe: @escaping @Sendable () -> Bool = { true },
        answer: @escaping @Sendable () -> Bool = { true }
    ) {
        currentRule = rule
        self.probe = probe
        self.acceptsForm = acceptsForm
        self.answer = answer
    }

    var calls: [String] { noted.withLock { $0 } }
    var questions: [String] { calls.filter { $0.hasPrefix("ask ") } }

    func note(_ call: String) {
        noted.withLock { $0.append(call) }
    }

    func rule() -> AuthorizationRule? { currentRule }

    func session(from form: Data) -> (any AuthorizationSession)? {
        note("form \(form.count)")
        return acceptsForm ? Session(owner: self) : nil
    }
}

private final class Flag: Sendable {
    private let value = Atomic<Bool>(false)
    var isSet: Bool { value.load(ordering: .sequentiallyConsistent) }
    func set() { value.store(true, ordering: .sequentiallyConsistent) }
}

private let proof = ConfirmationProof(form: Data(count: 32), language: .english)!.message

/// Gerçek bir istek iletisi / A real request message
private func requestMessage() throws -> Data {
    let (fixture, _, request) = try closedFolder(files: 1)
    defer { fixture.remove() }
    return request.message
}

private func confirms(
    _ check: ConfirmationCheck, _ proof: Data, _ request: Data,
    withdrawn: Flag = Flag()
) -> Bool {
    check.isConfirmed(proof, for: request, isWithdrawn: { withdrawn.isSet })
}

@Test func aYesComesFromTheQuestionAskedForThisRequest() throws {
    let source = FakeAuthorization()
    let check = ConfirmationCheck(source: source, abandon: {})
    let request = try requestMessage()

    // Aynı kanıtla her istek yeniden sorulur / With the same proof every request is asked again
    for scan in 1...3 {
        #expect(confirms(check, proof, request))
        #expect(source.questions.count == scan)
    }
    let round = ["form 32", "probe", source.questions[0], "end"]
    #expect(source.calls == round + round + round)
    #expect(source.questions[0].contains("1 folder with"))
}

@Test func aNoIsANo() throws {
    let source = FakeAuthorization(answer: { false })
    let check = ConfirmationCheck(source: source, abandon: {})
    #expect(!confirms(check, proof, try requestMessage()))
    #expect(source.calls.last == "end")
}

/// Hak sorulmadan verilecekse yeni bir evet alınamaz; kullanılmaz
/// If the right would be given without a question there can be no fresh yes; it is not used
@Test func anOldConfirmationIsNotUsed() throws {
    let source = FakeAuthorization(probe: { false })
    let check = ConfirmationCheck(source: source, abandon: {})
    #expect(!confirms(check, proof, try requestMessage()))
    #expect(source.calls == ["form 32", "probe", "end"])
}

@Test(arguments: [
    nil, AuthorizationRule(ruleClass: "allow"), AuthorizationRule(ruleClass: "rule"),
    AuthorizationRule(ruleClass: "user", group: "staff"), AuthorizationRule(ruleClass: "user"),
    AuthorizationRule(ruleClass: "user", group: "admin", authenticates: false),
    AuthorizationRule(ruleClass: "user", group: "admin", isShared: true),
    AuthorizationRule(ruleClass: "user", group: "admin", acceptsSessionOwner: true),
])
func aRuleThatNeedsNoAdministratorIsRefused(rule: AuthorizationRule?) throws {
    let source = FakeAuthorization(rule: rule)
    let check = ConfirmationCheck(source: source, abandon: {})
    #expect(!confirms(check, proof, try requestMessage()))
    #expect(source.calls.isEmpty)
}

@Test func theRuleIsReadFromItsDefinition() {
    let definition: [String: Any] = [
        "class": "user", "group": "admin", "shared": false, "timeout": 300, "allow-root": true,
    ]
    #expect(AuthorizationRule(definition).requiresAnAdministrator)
    for (key, value) in [
        ("authenticate-user", false), ("shared", true), ("shared", nil), ("session-owner", true),
    ] as [(String, Bool?)] {
        var loose = definition
        loose[key] = value
        #expect(!AuthorizationRule(loose).requiresAnAdministrator, "\(key)")
    }
    #expect(!AuthorizationRule(["class": "allow"]).requiresAnAdministrator)
    #expect(!AuthorizationRule([:]).requiresAnAdministrator)
}

@Test(arguments: [
    Data(), Data(count: 32), Data(count: 34), Data(count: 32) + [2], Data(count: 1_000),
])
func aMalformedProofAsksNobody(proof: Data) throws {
    let source = FakeAuthorization()
    let check = ConfirmationCheck(source: source, abandon: {})
    #expect(!confirms(check, proof, try requestMessage()))
    #expect(source.calls.isEmpty)
}

@Test func anUnknownFormOrRequestAsksNobody() throws {
    let unknown = FakeAuthorization(acceptsForm: false)
    #expect(
        !confirms(ConfirmationCheck(source: unknown, abandon: {}), proof, try requestMessage()))
    #expect(unknown.calls == ["form 32"])
    let source = FakeAuthorization()
    #expect(
        !confirms(ConfirmationCheck(source: source, abandon: {}), proof, Data([1, 2, 3])))
    #expect(source.calls.isEmpty)
}

@Test func aProofKeepsItsParts() throws {
    let form = Data((0..<32).map { UInt8($0) })
    let proof = try #require(ConfirmationProof(form: form, language: .turkish))
    #expect(ConfirmationProof(proof.message) == proof)
    // Dilim olarak gelen veride indisler 0'dan başlamaz / Indices of a slice do not start at 0
    #expect(ConfirmationProof((Data([9]) + proof.message).dropFirst()) == proof)
    #expect(ConfirmationProof(form: form.dropLast(), language: .english) == nil)
}

@Test func aWithdrawnScanIsNotAsked() throws {
    let source = FakeAuthorization()
    let wasAbandoned = Flag()
    let check = ConfirmationCheck(source: source, abandon: { wasAbandoned.set() })
    let wasWithdrawn = Flag()
    wasWithdrawn.set()
    #expect(!confirms(check, proof, try requestMessage(), withdrawn: wasWithdrawn))
    #expect(source.calls.isEmpty)
    // Hiçbir şey sorulmadı; sürecin bitmesi gerekmez / Nothing was asked; the process need not end
    #expect(!wasAbandoned.isSet)
}

@Test func aScanWithdrawnBeforeTheQuestionRaisesNoDialog() throws {
    let wasWithdrawn = Flag()
    let source = FakeAuthorization(probe: {
        wasWithdrawn.set()
        return true
    })
    let check = ConfirmationCheck(source: source, abandon: {})
    #expect(!confirms(check, proof, try requestMessage(), withdrawn: wasWithdrawn))
    #expect(eventually { source.calls == ["form 32", "probe", "end"] })
}

/// Sistem daha soru sorulmadan takılsa da iptal beklemez
/// A cancel does not wait even if the system hangs before the question
@Test func aSystemThatHangsBeforeTheQuestionIsLeft() throws {
    let mayAnswer = DispatchSemaphore(value: 0)
    let (wasWithdrawn, wasAbandoned) = (Flag(), Flag())
    let source = FakeAuthorization(probe: {
        wasWithdrawn.set()
        mayAnswer.wait()
        return true
    })
    let check = ConfirmationCheck(source: source, abandon: { wasAbandoned.set() })
    #expect(!confirms(check, proof, try requestMessage(), withdrawn: wasWithdrawn))
    #expect(wasAbandoned.isSet)
    mayAnswer.signal()
    #expect(eventually { source.calls.last == "end" })
    #expect(source.questions.isEmpty)
}

/// Pencere açıkken geri çekilen tarama süreci bitirtir; sonra gelen evetin etkisi yoktur
/// A scan withdrawn while the dialog is open has the process end; a yes that follows has no effect
@Test func withdrawingWhileTheDialogIsOpenEndsTheProcess() throws {
    let isOpen = DispatchSemaphore(value: 0)
    let mayAnswer = DispatchSemaphore(value: 0)
    let source = FakeAuthorization {
        isOpen.signal()
        mayAnswer.wait()
        return true
    }
    let (wasWithdrawn, wasAbandoned) = (Flag(), Flag())
    let check = ConfirmationCheck(source: source, abandon: { wasAbandoned.set() })
    let request = try requestMessage()
    DispatchQueue.global().async {
        isOpen.wait()
        wasWithdrawn.set()
    }

    #expect(!confirms(check, proof, request, withdrawn: wasWithdrawn))

    #expect(wasAbandoned.isSet)
    mayAnswer.signal()
    #expect(eventually { source.calls.last == "end" })
}

/// Evet ile iptal aynı anda gelirse iptal geçerlidir
/// If the yes and the cancel come at the same time, the cancel counts
@Test func aYesForAScanWithdrawnMeanwhileDoesNotCount() throws {
    let wasWithdrawn = Flag()
    let source = FakeAuthorization {
        wasWithdrawn.set()
        return true
    }
    let check = ConfirmationCheck(source: source, abandon: {})
    #expect(
        !confirms(check, proof, try requestMessage(), withdrawn: wasWithdrawn))
}

@Test func aDialogWithoutAnAnswerIsANo() throws {
    let mayAnswer = DispatchSemaphore(value: 0)
    let source = FakeAuthorization {
        mayAnswer.wait()
        return true
    }
    let wasAbandoned = Flag()
    var check = ConfirmationCheck(source: source, abandon: { wasAbandoned.set() })
    check.patienceInSeconds = 0.3
    check.farewellInSeconds = 0.5
    #expect(!confirms(check, proof, try requestMessage()))
    // Önce hayır gider, sonra süreç ve penceresi / First the no goes out, then the process and its dialog
    #expect(!wasAbandoned.isSet)
    #expect(eventually { wasAbandoned.isSet })
    mayAnswer.signal()
    #expect(eventually { source.calls.last == "end" })
}

@Test func theQuestionSaysWhatAYesCovers() {
    let one = ConfirmationCheck.prompt(folders: 1, language: .english)
    let many = ConfirmationCheck.prompt(folders: 12, language: .english)
    #expect(one.contains("everything inside 1 folder with"))
    #expect(many.contains("everything inside 12 folders with"))
    #expect(many.contains("one scan only") && !many.contains("\n"))
    let turkish = ConfirmationCheck.prompt(folders: 12, language: .turkish)
    #expect(turkish.hasPrefix("12 klasörün") && turkish.contains("yalnızca bu tarama"))
    #expect(!turkish.contains("\n"))
    #expect(ConfirmationProof.Language("tr") == .turkish)
    #expect(ConfirmationProof.Language("tr-TR") == .turkish)
    #expect(ConfirmationProof.Language("de") == .english)
    #expect(ConfirmationProof.Language(nil) == .english)
}
