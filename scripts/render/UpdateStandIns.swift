import BrowseCore
import Foundation
import Synchronization
import UpdateCheck

/// Ağa çıkmayan sahte taşıyıcı: resimler ve denetimler yanıtı kendileri söyler
/// A stand-in that uses no network: the pictures and checks say the answer themselves
final class PictureNetwork: ReleaseTransport {
    enum Answer {
        case release(String)
        case status(Int)
        case offline
        /// Hiç yanıt vermez / Never answers
        case silence
    }

    private let state: Mutex<(answer: Answer, count: Int)>

    init(_ answer: Answer = .release("v9.9.9")) {
        state = Mutex((answer, 0))
    }

    var count: Int { state.withLock { $0.count } }

    func answers(_ answer: Answer) {
        state.withLock { $0.answer = answer }
    }

    func send(
        _ request: URLRequest, limit: Int
    ) async throws(TransportFailure) -> ReleaseResponse {
        let answer = state.withLock {
            $0.count += 1
            return $0.answer
        }
        switch answer {
        case .release(let tag):
            let body = #"{"tag_name":"\#(tag)","draft":false,"prerelease":false}"#
            return ReleaseResponse(status: 200, body: Data(body.utf8))
        case .status(let status):
            return ReleaseResponse(status: status)
        case .offline:
            throw .unreachable
        case .silence:
            try? await Task.sleep(for: .seconds(3600))
            throw .unreachable
        }
    }
}

/// Aracın kendi ayarları, geçici klasörde; her isteyen boş bulur
/// Settings of the tool's own, in the temporary folder; empty for each one who asks
@MainActor
func scratchDefaults(named kind: String = "updates") -> (defaults: UserDefaults, name: String) {
    let name = FileManager.default.temporaryDirectory
        .appending(path: "render-screens-\(kind)").path
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return (defaults, name)
}

@MainActor
func pictureUpdates(_ network: PictureNetwork, cask: Bool = false) -> UpdateModel {
    UpdateModel(
        repository: Repository("made-up/sample-app")!, current: AppVersion("1.0.0")!,
        defaults: scratchDefaults().defaults, transport: network,
        // Resimler her gün aynı olsun / So that the pictures are the same every day
        now: { Date(timeIntervalSince1970: 1_790_000_000) },
        isFolder: { _ in cask })
}
