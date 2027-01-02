import AdminScanLink
import Darwin
import Dispatch
import Foundation

/// Yardımcı programın tamamı; `main` yalnızca bunu çağırır
/// The whole helper program; `main` only calls this
public enum HelperProcess {
    public static func run() -> Never {
        // Dosyaya bakmadan önce / Before anything looks at a file
        HelperService.prepareProcess()
        guard let (name, requirement) = peer(of: RunningCode()) else {
            // Developer ID imzası olmayan kopya hiçbir şey dinlemez
            // A copy without a Developer ID signature listens to nothing
            exit(EX_CONFIG)
        }
        let check = ConfirmationCheck(source: SystemAuthorization(), abandon: { _exit(0) })
        let served = HelperListener(service: HelperService(check: check), end: { _exit(0) })
        let listener = NSXPCListener(machServiceName: name)
        served.start(on: listener, peer: requirement)
        withExtendedLifetime((served, listener)) { dispatchMain() }
    }

    /// Dinlenecek ad ve karşı tarafın sağlayacağı koşul; ikisi de kendi doğrulanmış imzasından
    /// The name to listen on and the requirement for the peer; both from its own verified signature
    static func peer(of code: some CodeSignature) -> (name: String, requirement: String)? {
        guard let own = SignedIdentity(of: code), let names = HelperNames(helper: own.identifier),
            let requirement = own.requirement(for: names.app)
        else {
            return nil
        }
        return (names.helper, requirement)
    }
}
