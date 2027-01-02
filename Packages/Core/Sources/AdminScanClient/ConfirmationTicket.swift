import AdminScanLink
import Foundation
import Security

/// Yardımcının soruyu kullanıcının oturumunda sorabilmesi için gereken yetki nesnesi. Hak istemez ve
/// hak taşımaz; her tarama için yenisi yapılır ve tarama bitince yok edilir.
/// The authorization object that lets the helper ask its question in the user's session. It asks for
/// no right and carries none; each scan makes a new one and destroys it at the end.
protocol ConfirmationTicket: Sendable {
    var form: Data { get }
    func end()
}

struct SystemTicket: ConfirmationTicket, @unchecked Sendable {
    let form: Data
    private let authorization: AuthorizationRef

    /// Hak istenmeden oluşturulur, bu yüzden pencere açmaz (`Authorization.h`, `AuthorizationCreate`)
    /// Created without asking for a right, so it opens no dialog (`Authorization.h`,
    /// `AuthorizationCreate`)
    init?() {
        var authorization: AuthorizationRef?
        guard AuthorizationCreate(nil, nil, [], &authorization) == errAuthorizationSuccess,
            let authorization
        else {
            return nil
        }
        var external = AuthorizationExternalForm()
        guard AuthorizationMakeExternalForm(authorization, &external) == errAuthorizationSuccess
        else {
            AuthorizationFree(authorization, .destroyRights)
            return nil
        }
        self.authorization = authorization
        form = withUnsafeBytes(of: &external) { Data($0) }
    }

    func end() {
        AuthorizationFree(authorization, .destroyRights)
    }
}
