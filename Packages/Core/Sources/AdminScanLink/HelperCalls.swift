import Foundation

/// Yardımcının bütün arayüzü / The whole interface of the helper
@objc package protocol HelperCalls {
    /// Biçimin sürümü; uygulama bununla yardımcının yaşadığını da anlar
    /// The version of the format; the app also uses it to see that the helper is alive
    func version(reply: @escaping @Sendable (UInt32) -> Void)
    /// Yanıt bir `StartReply` / The reply is a `StartReply`
    func start(_ request: Data, proof: Data, reply: @escaping @Sendable (UInt8) -> Void)
    func cancel()
}

/// Uygulamanın yardımcıya açtığı tek çağrı / The only call the app offers to the helper
@objc package protocol AppCalls {
    /// Dilim işlenince yanıtlanır / Answered once the chunk has been dealt with
    func receive(_ chunk: Data, reply: @escaping @Sendable () -> Void)
}

/// Kabul edilen sınıflar tek tek yazılır: yalnızca `Data`. Boyut sınırları bizim biçimimiz
/// çözülmeden önce, alan tarafta denetlenir.
/// The accepted classes are named one by one: only `Data`. The receiving side checks the size
/// limits before it decodes our format.
package enum HelperInterfaces {
    package static func helper() -> NSXPCInterface {
        let interface = NSXPCInterface(with: HelperCalls.self)
        for argument in 0...1 {
            allowOnlyData(
                in: interface, #selector(HelperCalls.start(_:proof:reply:)), argument: argument)
        }
        return interface
    }

    package static func app() -> NSXPCInterface {
        let interface = NSXPCInterface(with: AppCalls.self)
        allowOnlyData(in: interface, #selector(AppCalls.receive(_:reply:)), argument: 0)
        return interface
    }

    private static func allowOnlyData(
        in interface: NSXPCInterface, _ selector: Selector, argument: Int
    ) {
        interface.setClasses(
            NSSet(object: NSData.self) as! Set<AnyHashable>, for: selector, argumentIndex: argument,
            ofReply: false)
    }
}

/// `start` çağrısının yanıtı / The reply to `start`
public enum StartReply: UInt8, Sendable {
    /// Gerisi dilimlerle gelir / The rest arrives in chunks
    case started = 0
    /// Bir tarama sürüyor ya da iptal edilen henüz ayrılmadı
    /// A scan is running, or a cancelled one has not left yet
    case busy = 1
    case otherVersion = 2
    case malformedRequest = 3
    /// Bağlantı bitmiş sayılıyor / The connection counts as ended
    case connectionEnded = 4
}

/// Uygulamanın `start` ile gönderdiği kanıt: boş bir yetki nesnesinin dış biçimi ve sorunun dili.
/// Tek başına hiçbir şeye izin vermez; soruyu yardımcı sorar. Metni de yardımcı yazar, uygulama
/// yalnızca dili seçer.
/// The proof the app sends with `start`: the external form of an empty authorization object and the
/// language of the question. On its own it allows nothing; the helper asks the question. The helper
/// also writes the text; the app only picks the language.
package struct ConfirmationProof: Equatable, Sendable {
    package enum Language: UInt8, Sendable {
        case english = 0
        case turkish = 1

        package init(_ identifier: String?) {
            self = identifier?.hasPrefix("tr") == true ? .turkish : .english
        }
    }

    /// `kAuthorizationExternalFormLength`
    package static let formSize = 32

    package let form: Data
    package let language: Language

    package init?(form: Data, language: Language) {
        guard form.count == Self.formSize else {
            return nil
        }
        self.form = form
        self.language = language
    }

    package init?(_ message: Data) {
        guard message.count == Self.formSize + 1, let last = message.last,
            let language = Language(rawValue: last)
        else {
            return nil
        }
        self.init(form: Data(message.prefix(Self.formSize)), language: language)
    }

    package var message: Data { form + [language.rawValue] }
}
