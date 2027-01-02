import AdminScan
import AdminScanLink
import Dispatch
import Foundation
import Synchronization

/// Sistemin yetki hizmeti; testler yerine kendilerininkini koyar. Gerçeği `SystemAuthorization`.
/// The authorization service of the system; tests put their own in place. The real one is
/// `SystemAuthorization`.
protocol AuthorizationSource: Sendable {
    /// Sorulacak hakkın bu Mac'teki kuralı / The rule of the right to ask for, on this Mac
    func rule() -> AuthorizationRule?
    /// Uygulamanın gönderdiği dış biçimden / From the external form that the app sent
    func session(from form: Data) -> (any AuthorizationSession)?
}

protocol AuthorizationSession: Sendable {
    /// Sistem, hakkın ancak birine sorularak verilebileceğini söylüyor. Başka her yanıt, hata da,
    /// `false` demektir.
    /// The system says that the right can only be given by asking someone. Any other answer, an
    /// error too, means `false`.
    func hasToAskSomeone() -> Bool
    /// Pencereyi açar ve yanıtı bekler; alınan hak saklanmaz
    /// Opens the dialog and waits for the answer; the right it gains is not kept
    func ask(prompt: String) -> Bool
    /// Yetki nesnesini haklarıyla birlikte yok eder / Destroys the authorization with its rights
    func end()
}

/// Bir hakkın kuralından bizi ilgilendirenler / What matters to us in the rule of a right
struct AuthorizationRule: Equatable, Sendable {
    var ruleClass: String?
    var group: String?
    var authenticates = true
    /// Başka bir programa verilmiş onay burada da geçerli olabilir
    /// A confirmation given to another program may count here, too
    var isShared = false
    /// Oturumun sahibi, yönetici olmasa da onaylayabilir
    /// The owner of the session may confirm, even if not an administrator
    var acceptsSessionOwner = false

    /// Kural, yönetici grubundan birinin kimliğini doğrulatıyor. Bir kurum bu Mac'te kuralı
    /// değiştirmiş olabilir; o zaman evet denmiş sayılmaz.
    /// The rule has someone of the admin group authenticate. An organization may have changed the
    /// rule on this Mac; then nothing counts as a yes.
    var requiresAnAdministrator: Bool {
        ruleClass == "user" && group == "admin" && authenticates && !isShared
            && !acceptsSessionOwner
    }
}

/// Her tarama için bir yöneticiye sorar. Evet, yalnızca elindeki istek için ve bir kez geçerlidir:
///
/// - Soru, istek geldikten sonra, burada sorulur; sonuç bu çağrının dönüş değeridir ve hiçbir yerde
///   tutulmaz.
/// - Önce aynı hak etkileşime izin verilmeden istenir. Yalnızca sistem "birine sormam gerekir"
///   derse sorulur; hak verilirse eski bir onay ya da gevşek bir kural vardır ve tarama reddedilir.
/// - Alınan hak, çağrı bitince ve nesneyle birlikte yok edilir.
///
/// Asks an administrator for every scan. A yes is good for the request at hand, and once:
///
/// - The question is asked here, after the request has come; the outcome is the return value of this
///   call and is kept nowhere.
/// - The same right is first asked for without allowing interaction. Only if the system says that it
///   has to ask someone is the question asked; if the right is given, there is an old confirmation or
///   a loose rule, and the scan is refused.
/// - The right that was gained is destroyed when the call ends, and with the object.
struct ConfirmationCheck: AdministratorCheck {
    var source: any AuthorizationSource
    /// Yanıtsız pencere bundan sonra hayır sayılır / A dialog without an answer is a no after this
    var patienceInSeconds = 300.0
    /// Pencere açıkken tarama geri çekildi. Açık bir pencereyi kapatmanın belgeli bir yolu yoktur;
    /// süreç biter ve pencerenin de soranıyla birlikte gitmesi beklenir.
    /// The scan was withdrawn while the dialog is open. There is no documented way to take an open
    /// dialog away; the process ends, and the dialog should go with the one who asked.
    var abandon: @Sendable () -> Void

    /// Yanıtsız pencerede hayır uygulamaya bu sürede ulaşır, sonra süreç biter
    /// After an unanswered dialog the no has this long to reach the app, then the process ends
    var farewellInSeconds = 1.0

    func isConfirmed(
        _ proof: Data, for request: Data, isWithdrawn: @escaping @Sendable () -> Bool
    ) -> Bool {
        guard let proof = ConfirmationProof(proof),
            let folders = try? ParsedRequest(request).folders.count,
            !isWithdrawn()
        else {
            return false
        }
        let prompt = Self.prompt(folders: folders, language: proof.language)
        let answer = Answer()
        // Sistemin her çağrısı bekletebilir; iptal bu sırada görülebilmelidir
        // Every call to the system can block; a cancel has to be seen meanwhile
        let thread = Thread { [source] in
            answer.give(Self.ask(source, proof.form, prompt, isWithdrawn: isWithdrawn))
        }
        thread.name = "admin-scan-confirmation"
        thread.qualityOfService = .userInitiated
        thread.start()
        let deadline = DispatchTime.now() + patienceInSeconds
        while DispatchTime.now() < deadline {
            if let isGranted = answer.wait(seconds: 0.1) {
                return isGranted && !isWithdrawn()
            }
            if isWithdrawn() {
                abandon()
                return false
            }
        }
        // Eski pencere açık kalıp yenisinin yanında durmasın
        // So that the old dialog does not stay open next to a new one
        DispatchQueue.global().asyncAfter(deadline: .now() + farewellInSeconds, execute: abandon)
        return false
    }

    private static func ask(
        _ source: any AuthorizationSource, _ form: Data, _ prompt: String,
        isWithdrawn: () -> Bool
    ) -> Bool {
        guard source.rule()?.requiresAnAdministrator == true,
            let session = source.session(from: form)
        else {
            return false
        }
        defer { session.end() }
        return session.hasToAskSomeone() && !isWithdrawn() && session.ask(prompt: prompt)
    }

    /// Evetin kapsadığı: istekteki bütün klasörler, içlerindeki her şeyle, tek tarama için.
    /// Yardımcı, klasörlerin kullanıcıya gerçekten kapalı olduğunu bilemez ve bunu söylemez.
    /// What a yes covers: all folders of the request with everything in them, for a single scan. The
    /// helper cannot know that the folders really are closed to the user, and does not say so.
    static func prompt(folders: Int, language: ConfirmationProof.Language) -> String {
        switch language {
        case .english:
            """
            Allow reading the names, sizes and dates of everything inside \
            \(folders == 1 ? "1 folder" : "\(folders) folders") with administrator rights? \
            This is for one scan only. Nothing is changed.
            """
        case .turkish:
            """
            \(folders) klasörün içindeki her şeyin adı, boyutu ve tarihi yönetici haklarıyla \
            okunsun mu? İzin yalnızca bu tarama içindir. Hiçbir şey değiştirilmez.
            """
        }
    }

    private final class Answer: Sendable {
        private let isGranted = Mutex(false)
        private let isGiven = DispatchSemaphore(value: 0)

        func give(_ value: Bool) {
            isGranted.withLock { $0 = value }
            isGiven.signal()
        }

        func wait(seconds: Double) -> Bool? {
            isGiven.wait(timeout: .now() + seconds) == .success ? isGranted.withLock { $0 } : nil
        }
    }
}
