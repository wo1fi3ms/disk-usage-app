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
    /// Hak, kimseye sorulmadan verilirdi / The right would be given without anybody being asked
    func isGrantedWithoutAsking() -> Bool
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

    /// Kural, yönetici grubundan birinin kimliğini doğrulatıyor. Bir kurum bu Mac'te kuralı
    /// değiştirmiş olabilir; o zaman evet denmiş sayılmaz.
    /// The rule has someone of the admin group authenticate. An organization may have changed the
    /// rule on this Mac; then nothing counts as a yes.
    var requiresAnAdministrator: Bool {
        ruleClass == "user" && group == "admin" && authenticates
    }
}

/// Her tarama için bir yöneticiye sorar. Evet, yalnızca elindeki istek için ve bir kez geçerlidir:
///
/// - Soru, istek geldikten sonra, burada sorulur; sonuç bu çağrının dönüş değeridir ve hiçbir yerde
///   tutulmaz.
/// - Önce aynı hak etkileşime izin verilmeden istenir. Verilirse eski bir onay ya da gevşek bir
///   kural vardır ve tarama reddedilir; verilmezse sıradaki çağrı birine sormak zorundadır.
/// - Alınan hak, çağrı bitince ve nesneyle birlikte yok edilir.
///
/// Asks an administrator for every scan. A yes is good for the request at hand, and once:
///
/// - The question is asked here, after the request has come; the outcome is the return value of this
///   call and is kept nowhere.
/// - The same right is first asked for without allowing interaction. If it is given, there is an old
///   confirmation or a loose rule, and the scan is refused; if not, the next call has to ask someone.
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

    func isConfirmed(
        _ proof: Data, for request: Data, isWithdrawn: @escaping @Sendable () -> Bool
    ) -> Bool {
        guard let proof = ConfirmationProof(proof),
            let folders = try? ParsedRequest(request).folders.count,
            source.rule()?.requiresAnAdministrator == true,
            let session = source.session(from: proof.form)
        else {
            return false
        }
        guard !session.isGrantedWithoutAsking(), !isWithdrawn() else {
            session.end()
            return false
        }
        let prompt = Self.prompt(folders: folders, language: proof.language)
        let answer = Answer()
        // `ask` bekletir; iptal bu sırada görülebilmelidir
        // `ask` blocks; a cancel has to be seen meanwhile
        let thread = Thread {
            let isGranted = session.ask(prompt: prompt)
            session.end()
            answer.give(isGranted)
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
        return false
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
