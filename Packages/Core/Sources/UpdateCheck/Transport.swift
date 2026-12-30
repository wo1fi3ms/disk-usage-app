import Foundation

/// Sunucunun söylediği: durum kodu ve yalnızca 200'de gövde
/// What the server said: the status, and the body with 200 only
public struct ReleaseResponse: Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data = Data()) {
        self.status = status
        self.body = body
    }
}

public enum TransportFailure: Error, Equatable {
    case unreachable
    /// Yanıt sınırdan büyük; gerisi okunmadı / The answer is over the limit; the rest was not read
    case tooLarge
}

/// İsteği gönderen; testler yerine sahtesini koyar / Sends the request; tests put a stand-in here
public protocol ReleaseTransport: Sendable {
    func send(_ request: URLRequest, limit: Int) async throws(TransportFailure) -> ReleaseResponse
}

/// Uygulamanın tek ağ bağlantısı. İstek sabittir: uygulamanın ve macOS'un sürümünü, kullanıcının
/// dilini ya da kimliğini taşımaz.
///
/// The one network connection of the app. The request is fixed: it carries neither the version of
/// the app or of macOS, nor the language of the user, nor anything that identifies them.
public enum ReleaseRequest {
    /// GitHub bir `User-Agent` ister; hangisi olduğu fark etmez
    /// GitHub requires a `User-Agent`; which one does not matter
    public static let headers = [
        "Accept": "application/vnd.github+json",
        // Sistemin kendiliğinden koyacakları sürümle ve dille değişirdi
        // What the system would put here by itself changes with its version and the language
        "Accept-Encoding": "identity",
        "Accept-Language": "en",
        "User-Agent": "update-check",
    ]
    static let timeLimit: TimeInterval = 10
    /// Bir sürüm yanıtı birkaç on kilobayttır / An answer about a release is some tens of kilobytes
    public static let sizeLimit = 512 * 1024

    public static func latest(of repository: Repository) -> URLRequest {
        var request = URLRequest(
            url: repository.latestReleaseAddress,
            cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeLimit)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// Yönlendirme yalnızca aynı sunucuya ve HTTPS ile izlenir
    /// A redirect is followed to the same host over HTTPS only
    static func follows(_ target: URL, from origin: URL) -> Bool {
        target.scheme?.lowercased() == "https" && origin.host() != nil
            && target.host()?.lowercased() == origin.host()?.lowercased()
            && (target.port ?? 443) == 443 && target.user() == nil && target.password() == nil
    }
}

/// Her istek için yeni bir geçici oturum: çerez, önbellek ve kayıtlı kimlik yok, hiçbir şey
/// diske yazılmaz ve bir sonraki isteğe taşınmaz
///
/// A new ephemeral session for each request: no cookies, cache or stored credentials, nothing
/// written to disk and nothing carried to the next request
public struct SessionTransport: ReleaseTransport {
    public init() {}

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = ReleaseRequest.timeLimit
        // Damla damla gelen yanıt da bu sürede biter / Ends an answer that trickles in, too
        configuration.timeoutIntervalForResource = ReleaseRequest.timeLimit * 1.5
        configuration.waitsForConnectivity = false
        return configuration
    }

    public func send(
        _ request: URLRequest, limit: Int
    ) async throws(TransportFailure) -> ReleaseResponse {
        let session = URLSession(
            configuration: Self.configuration(), delegate: SessionRules(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else {
                throw TransportFailure.unreachable
            }
            guard response.statusCode == 200 else {
                return ReleaseResponse(status: response.statusCode)
            }
            guard response.expectedContentLength <= limit else {
                throw TransportFailure.tooLarge
            }
            var body = Data()
            for try await byte in bytes {
                guard body.count < limit else {
                    throw TransportFailure.tooLarge
                }
                body.append(byte)
            }
            return ReleaseResponse(status: 200, body: body)
        } catch let failure as TransportFailure {
            throw failure
        } catch {
            throw .unreachable
        }
    }
}

private final class SessionRules: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let origin = task.originalRequest?.url, let target = request.url,
            ReleaseRequest.follows(target, from: origin)
        else {
            return nil
        }
        return request
    }

    /// Sunucu sertifikası sistemin kuralıyla denetlenir; hiçbir kimlik bilgisi sunulmaz
    /// The server's certificate is checked as the system does; no credential is ever offered
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? (.performDefaultHandling, nil) : (.rejectProtectionSpace, nil)
    }
}
