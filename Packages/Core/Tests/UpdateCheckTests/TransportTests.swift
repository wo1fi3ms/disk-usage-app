import Darwin
import Foundation
import Synchronization
import Testing

@testable import UpdateCheck

/// Yalnızca bu Mac'in geri döngü adresinde dinleyen küçük bir sunucu: gerçek ağa çıkılmaz ve
/// gönderilen isteğin baytları olduğu gibi okunur.
///
/// A small server that listens on the loopback address of this Mac only: the real network is not
/// used, and the bytes of the request that was sent are read as they are.
private final class LoopbackServer: Sendable {
    let port: UInt16
    private let descriptor: Int32
    private let received = Mutex<[String]>([])
    private let isClosing = Mutex(false)
    private let closed = DispatchSemaphore(value: 0)

    var requests: [String] { received.withLock { $0 } }

    /// `answers` sırayla verilir; sonuncusu yinelenir / Given in order; the last one repeats
    init(_ answers: [String]) throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = Self.address(port: 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && listen(descriptor, 4) == 0
                    && getsockname(descriptor, $0, &length) == 0
            }
        }
        try #require(bound)
        self.descriptor = descriptor
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [self] in
            serve(answers)
        }
    }

    /// Yuvayı yalnızca onu dinleyen iş parçacığı kapatır: başka yerden kapatılsa numarası hemen
    /// yeniden kullanılır ve eski iş parçacığı başka bir testin isteğini alırdı
    ///
    /// Only the thread that listens closes the socket: closed from elsewhere, its number is used
    /// again at once and the old thread would take the request of another test
    func close() {
        isClosing.withLock { $0 = true }
        // Bekleyen `accept`'i uyandırır / Wakes the `accept` that waits
        let wake = socket(AF_INET, SOCK_STREAM, 0)
        var address = Self.address(port: port)
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(wake, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        closed.wait()
        Darwin.close(wake)
    }

    private static func address(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = port.bigEndian
        return address
    }

    private func serve(_ answers: [String]) {
        var number = 0
        while true {
            let client = accept(descriptor, nil, nil)
            guard client >= 0, !isClosing.withLock({ $0 }) else {
                Darwin.close(client)
                Darwin.close(descriptor)
                closed.signal()
                return
            }
            var yes: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            var request: [UInt8] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            while !request.contains("\r\n\r\n".utf8) {
                let count = read(client, &buffer, buffer.count)
                guard count > 0 else {
                    break
                }
                request += buffer[..<count]
            }
            received.withLock { $0.append(String(decoding: request, as: UTF8.self)) }
            var rest = Array(answers[min(number, answers.count - 1)].utf8)[...]
            while !rest.isEmpty {
                let count = rest.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
                guard count > 0 else {
                    break
                }
                rest = rest.dropFirst(count)
            }
            Darwin.close(client)
            number += 1
        }
    }
}

private func http(_ status: String, _ headers: [String] = [], body: String = "") -> String {
    (["HTTP/1.1 \(status)", "Connection: close"] + headers).joined(separator: "\r\n")
        + "\r\n\r\n" + body
}

private func ok(_ body: String, _ headers: [String] = []) -> String {
    http("200 OK", ["Content-Length: \(body.utf8.count)"] + headers, body: body)
}

private let repository = Repository("made-up/sample-app")!

/// Uygulamanın isteği; yalnızca sunucusu geri döngüye çevrilir
/// The request of the app, with its server alone turned to the loopback
private func request(to port: UInt16) -> URLRequest {
    var request = ReleaseRequest.latest(of: repository)
    var address = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
    address.scheme = "http"
    address.host = "127.0.0.1"
    address.port = Int(port)
    request.url = address.url
    return request
}

private func send(
    to server: LoopbackServer, limit: Int = ReleaseRequest.sizeLimit
) async throws(TransportFailure) -> ReleaseResponse {
    try await SessionTransport().send(request(to: server.port), limit: limit)
}

@Test func theRequestGoesToTheLatestReleaseOfTheRepository() {
    let request = ReleaseRequest.latest(of: repository)
    #expect(
        request.url?.absoluteString
            == "https://api.github.com/repos/made-up/sample-app/releases/latest")
    #expect(request.httpMethod == "GET")
    #expect(request.httpBody == nil)
    #expect(!request.httpShouldHandleCookies)
    #expect(request.allHTTPHeaderFields == ReleaseRequest.headers)
}

/// Sunucuya giden baytlar: bizim başlıklarımız ve bağlantının kendisininkiler, başka bir şey yok
/// The bytes that reach the server: our headers and those of the connection itself, nothing else
@Test func whatIsSentIdentifiesNeitherTheUserNorTheirMac() async throws {
    let server = try LoopbackServer([ok("{}", ["Set-Cookie: visit=1; Path=/; Max-Age=999"])])
    defer { server.close() }
    _ = try await send(to: server)
    _ = try await send(to: server)

    #expect(server.requests.count == 2)
    for text in server.requests {
        var lines = text.split(separator: "\r\n").map(String.init)
        #expect(lines.removeFirst() == "GET /repos/made-up/sample-app/releases/latest HTTP/1.1")
        var headers: [String: String] = [:]
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1)
            headers[String(parts[0]).lowercased()] =
                parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        }
        #expect(headers.removeValue(forKey: "host") == "127.0.0.1:\(server.port)")
        #expect(
            headers.removeValue(forKey: "connection")?.lowercased() ?? "keep-alive"
                == "keep-alive")
        // Geçici bir önbellek yönergesi olabilir; kimseyi tanıtmaz
        // A cache directive may be there; it tells nothing about anyone
        #expect([nil, "no-cache"].contains(headers.removeValue(forKey: "cache-control")))
        #expect([nil, "no-cache"].contains(headers.removeValue(forKey: "pragma")))
        #expect(
            headers
                == Dictionary(
                    uniqueKeysWithValues: ReleaseRequest.headers.map { ($0.lowercased(), $1) }))
    }
}

@Test func aSessionKeepsNothing() {
    let configuration = SessionTransport.configuration()
    #expect(configuration.httpCookieStorage == nil)
    #expect(!configuration.httpShouldSetCookies)
    #expect(configuration.urlCache == nil)
    #expect(configuration.urlCredentialStorage == nil)
    #expect(configuration.httpAdditionalHeaders == nil)
    #expect(!configuration.waitsForConnectivity)
    #expect(configuration.timeoutIntervalForRequest == 10)
    #expect(configuration.timeoutIntervalForResource == 15)
}

@Test func anAnswerIsReadWhole() async throws {
    let server = try LoopbackServer([ok("{\"a\":1}")])
    defer { server.close() }
    let response = try await send(to: server)
    #expect(response.status == 200)
    #expect(response.body == Data("{\"a\":1}".utf8))
}

@Test func theBodyOfAnotherStatusIsNotRead() async throws {
    let server = try LoopbackServer([
        http("404 Not Found", ["Content-Length: 9"], body: "Not Found")
    ])
    defer { server.close() }
    let response = try await send(to: server)
    #expect(response.status == 404)
    #expect(response.body.isEmpty)
}

@Test func anAnswerThatSaysItIsTooLargeIsNotRead() async throws {
    let server = try LoopbackServer([ok(String(repeating: "x", count: 1001))])
    defer { server.close() }
    await #expect(throws: TransportFailure.tooLarge) {
        _ = try await send(to: server, limit: 1000)
    }
}

/// Boyunu söylemeyen yanıt da sınırda kesilir / An answer that does not say its length is cut off
@Test func anAnswerThatGrowsTooLargeIsCutOff() async throws {
    let server = try LoopbackServer([
        http("200 OK", body: String(repeating: "x", count: ReleaseRequest.sizeLimit * 2))
    ])
    defer { server.close() }
    await #expect(throws: TransportFailure.tooLarge) {
        _ = try await send(to: server)
    }
}

@Test func anAnswerOfTheLimitIsAccepted() async throws {
    let server = try LoopbackServer([http("200 OK", body: String(repeating: "x", count: 1000))])
    defer { server.close() }
    let response = try await send(to: server, limit: 1000)
    #expect(response.body.count == 1000)
}

@Test func aRedirectElsewhereIsNotFollowed() async throws {
    let other = try LoopbackServer([ok("{}")])
    defer { other.close() }
    let server = try LoopbackServer([
        http(
            "302 Found",
            ["Location: http://localhost:\(other.port)/elsewhere", "Content-Length: 0"])
    ])
    defer { server.close() }
    let response = try await send(to: server)
    #expect(response.status == 302)
    #expect(other.requests.isEmpty)
    #expect(server.requests.count == 1)
}

@Test(arguments: [
    ("https://api.github.com/repositories/1/releases/latest", true),
    ("https://API.GitHub.com/x", true),
    ("https://api.github.com:443/x", true),
    ("http://api.github.com/x", false),
    ("https://github.com/x", false),
    ("https://evil.example/x", false),
    ("https://api.github.com.evil.example/x", false),
    ("https://evil.example/api.github.com", false),
    ("https://api.github.com:8443/x", false),
    // `@` kaçışla yazılır: kişisel veri taraması e-posta sanmasın
    // `@` is written as an escape: the personal data check is not to take it for an address
    ("https://user\u{40}api.github.com/x", false),
    ("https://api.github.com\u{40}evil.example/x", false),
    ("ftp://api.github.com/x", false),
])
func aRedirectStaysOnTheSameHostOverHTTPS(target: String, isFollowed: Bool) {
    let origin = ReleaseRequest.latest(of: repository).url!
    #expect(ReleaseRequest.follows(URL(string: target)!, from: origin) == isFollowed)
}

@Test func aServerThatIsNotThereIsUnreachable() async throws {
    let server = try LoopbackServer([ok("{}")])
    let port = server.port
    server.close()
    await #expect(throws: TransportFailure.unreachable) {
        _ = try await SessionTransport().send(request(to: port), limit: 100)
    }
}
