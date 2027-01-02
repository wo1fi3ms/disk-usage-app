import Foundation
import Security

/// Gerçek yetki hizmeti. Yönetici penceresi açabilen tek yer burasıdır; hiçbir test kullanmaz
/// (`scripts/check_privileges.py`).
///
/// Sorulan hak, başlıklarda belgelenen `kAuthorizationRightExecute`: root haklarıyla bir iş
/// yaptırma. Sistemin yetki veri tabanına hiçbir şey yazılmaz.
///
/// The real authorization service. This is the only place that can raise an administrator dialog;
/// no test uses it (`scripts/check_privileges.py`).
///
/// The right it asks for is `kAuthorizationRightExecute`, documented in the headers: having
/// something done with root's rights. Nothing is written to the system's authorization database.
struct SystemAuthorization: AuthorizationSource {
    fileprivate static let right = kAuthorizationRightExecute

    /// Okuması serbesttir ve kimseye sormaz (`AuthorizationDB.h`, `AuthorizationRightGet`)
    /// Free to read, and asks nobody (`AuthorizationDB.h`, `AuthorizationRightGet`)
    func rule() -> AuthorizationRule? {
        var definition: CFDictionary?
        guard AuthorizationRightGet(Self.right, &definition) == errAuthorizationSuccess,
            let definition = definition as? [String: Any]
        else {
            return nil
        }
        return AuthorizationRule(definition)
    }

    func session(from form: Data) -> (any AuthorizationSession)? {
        var external = AuthorizationExternalForm()
        let isCopied = withUnsafeMutableBytes(of: &external) { bytes in
            bytes.count == form.count && form.copyBytes(to: bytes) == bytes.count
        }
        var authorization: AuthorizationRef?
        guard isCopied,
            AuthorizationCreateFromExternalForm(&external, &authorization)
                == errAuthorizationSuccess,
            let authorization
        else {
            return nil
        }
        return SystemSession(authorization: authorization)
    }
}

extension AuthorizationRule {
    init(_ definition: [String: Any]) {
        ruleClass = definition["class"] as? String
        group = definition["group"] as? String
        authenticates = definition["authenticate-user"] as? Bool ?? true
        // Kuralda yazmıyorsa gevşek sayılır / Taken as loose if the rule does not say
        isShared = definition["shared"] as? Bool ?? true
        acceptsSessionOwner = definition["session-owner"] as? Bool ?? false
    }
}

private struct SystemSession: AuthorizationSession, @unchecked Sendable {
    let authorization: AuthorizationRef

    /// `Authorization.h`: etkileşime izin verilmezse, etkileşim gereken çağrı bu hatayla biter
    /// `Authorization.h`: without the interaction flag a call that needs interaction ends with this error
    func hasToAskSomeone() -> Bool {
        copyRight(prompt: nil, flags: [.extendRights, .destroyRights])
            == errAuthorizationInteractionNotAllowed
    }

    /// `destroyRights`: bu çağrıda alınan hak çağrıdan sonra kalmaz (`Authorization.h`)
    /// `destroyRights`: a right gained in this call does not outlive it (`Authorization.h`)
    func ask(prompt: String) -> Bool {
        copyRight(prompt: prompt, flags: [.interactionAllowed, .extendRights, .destroyRights])
            == errAuthorizationSuccess
    }

    func end() {
        AuthorizationFree(authorization, .destroyRights)
    }

    private func copyRight(prompt: String?, flags: AuthorizationFlags) -> OSStatus {
        SystemAuthorization.right.withCString { name in
            var right = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &right) { right in
                var rights = AuthorizationItemSet(count: 1, items: right)
                guard let prompt else {
                    return AuthorizationCopyRights(authorization, &rights, nil, flags, nil)
                }
                var text = Array(prompt.utf8)
                return text.withUnsafeMutableBytes { text in
                    kAuthorizationEnvironmentPrompt.withCString { name in
                        var item = AuthorizationItem(
                            name: name, valueLength: text.count, value: text.baseAddress, flags: 0)
                        return withUnsafeMutablePointer(to: &item) { item in
                            var environment = AuthorizationItemSet(count: 1, items: item)
                            return AuthorizationCopyRights(
                                authorization, &rights, &environment, flags, nil)
                        }
                    }
                }
            }
        }
    }
}
