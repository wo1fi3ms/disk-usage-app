import Foundation
import Testing

@testable import UpdateCheck

private let current = AppVersion("1.2.3")!

private func answer(
    _ tag: String = "\"v1.2.4\"", draft: String = "false", prerelease: String = "false"
) -> Data {
    Data(#"{"tag_name":\#(tag),"draft":\#(draft),"prerelease":\#(prerelease)}"#.utf8)
}

private func reading(_ body: Data, status: Int = 200) -> UpdateResult {
    .reading(status: status, body: body, current: current)
}

@Test(arguments: ["0.0.0", "1.2.3", "10.20.30", "999999999.0.1"])
func aVersionOfThreeNumbersIsRead(text: String) {
    #expect(AppVersion(text)?.description == text)
    #expect(AppVersion(tag: "v\(text)")?.description == text)
}

@Test(arguments: [
    "", "1", "1.2", "1.2.3.4", "01.2.3", "1.02.3", "1.2.03", "-1.2.3", "+1.2.3", "1.2.3 ",
    " 1.2.3", "1.2.3\n", "1..3", "1.2.3-rc.1", "1.2.3+build", "a.b.c", "1,2,3", "١.٢.٣",
    "1000000000.0.0", "99999999999999999999.0.0",
])
func anythingElseIsNotAVersion(text: String) {
    #expect(AppVersion(text) == nil)
    #expect(AppVersion(tag: "v\(text)") == nil)
}

@Test func aTagNeedsItsLetter() {
    #expect(AppVersion(tag: "1.2.3") == nil)
    #expect(AppVersion(tag: "V1.2.3") == nil)
    #expect(AppVersion(tag: "vv1.2.3") == nil)
    #expect(AppVersion("v1.2.3") == nil)
}

@Test func versionsCompareAsNumbers() {
    #expect(AppVersion("1.10.0")! > AppVersion("1.9.9")!)
    #expect(AppVersion("2.0.0")! > AppVersion("1.99.99")!)
    #expect(AppVersion("1.2.10")! > AppVersion("1.2.9")!)
    #expect(AppVersion("1.2.3") == current)
}

@Test func onlyAHigherVersionIsNewer() {
    #expect(reading(answer()) == .newer(AppVersion("1.2.4")!))
    #expect(reading(answer("\"v2.0.0\"")) == .newer(AppVersion("2.0.0")!))
    #expect(reading(answer("\"v1.2.3\"")) == .upToDate)
    #expect(reading(answer("\"v1.2.2\"")) == .upToDate)
    #expect(reading(answer("\"v0.9.0\"")) == .upToDate)
}

@Test func draftsAndPreReleasesNeverCount() {
    #expect(reading(answer("\"v9.0.0\"", draft: "true")) == .noRelease)
    #expect(reading(answer("\"v9.0.0\"", prerelease: "true")) == .noRelease)
    #expect(reading(answer("\"v9.0.0-rc.1\"")) == .unexpected)
}

@Test(arguments: [
    "", "Not JSON", "[]", "null", "\"v9.0.0\"", "{}", #"{"tag_name":"v9.0.0"}"#,
    #"{"tag_name":"v9.0.0","draft":false}"#,
    #"{"tag_name":9,"draft":false,"prerelease":false}"#,
    #"{"tag_name":"v9.0.0","draft":"false","prerelease":false}"#,
    #"{"tag_name":null,"draft":false,"prerelease":false}"#,
    #"{"tag_name":"v9.0","draft":false,"prerelease":false}"#,
    #"{"tag_name":"9.0.0","draft":false,"prerelease":false}"#,
    #"{"tag_name":"v9.0.0/../../evil","draft":false,"prerelease":false}"#,
    #"{"tag_name":"v9.0.0","draft":false,"prerelease":false"#,
])
func aMalformedAnswerIsUnexpected(body: String) {
    #expect(reading(Data(body.utf8)) == .unexpected)
}

/// Derin iç içe geçmiş bir yanıt uygulamayı düşürmez / A deeply nested answer does not crash
@Test func aDeeplyNestedAnswerIsUnexpected() {
    let nested = String(repeating: "[", count: 200_000) + String(repeating: "]", count: 200_000)
    #expect(reading(Data(nested.utf8)) == .unexpected)
    #expect(reading(Data(#"{"tag_name":\#(nested)}"#.utf8)) == .unexpected)
}

@Test func theStatusIsReadBeforeTheBody() {
    #expect(reading(answer(), status: 404) == .noRelease)
    #expect(reading(answer(), status: 403) == .rateLimited)
    #expect(reading(answer(), status: 429) == .rateLimited)
    for status in [201, 204, 301, 302, 304, 400, 401, 500, 502, 503] {
        #expect(reading(answer(), status: status) == .unexpected, "\(status)")
    }
}

/// Yanıttaki bağlantılar ve metinler sonuca girmez; adres sabit adresten ve sayılardan kurulur
/// Links and texts of an answer do not reach the outcome; the page is built from the fixed address
/// and the numbers
@Test func theAddressNeverComesFromTheAnswer() {
    let body = Data(
        #"""
        {"tag_name":"v9.0.0","draft":false,"prerelease":false,
         "html_url":"https://evil.example/download","body":"run this",
         "assets":[{"browser_download_url":"https://evil.example/a.zip"}]}
        """#.utf8)
    guard case .newer(let version) = reading(body) else {
        Issue.record("not read")
        return
    }
    #expect(
        Repository("made-up/sample-app")!.releasePage(version).absoluteString
            == "https://github.com/made-up/sample-app/releases/tag/v9.0.0")
}

@Test func theAddressesAreBuiltFromTheRepository() {
    let repository = Repository("made-up/sample-app")!
    #expect(
        repository.latestReleaseAddress.absoluteString
            == "https://api.github.com/repos/made-up/sample-app/releases/latest")
    #expect(repository.upgradeCommand == "brew upgrade --cask made-up/tap/sample-app")
}

@Test(arguments: [
    "", "sample-app", "made-up/", "/sample-app", "made-up/sample-app/more", "made up/sample-app",
    "made-up/Sample", "made-up/sample app", "made-up/..", "../sample-app", "made-up/a?b",
    "made-up/a#b", "made-up/a%2Fb", "made-up/sample-app;rm", "-made/sample-app",
    "made-up/$(RELEASE_SLUG)", "$(RELEASE_OWNER)/sample-app",
])
func aRepositoryIsAnOwnerAndAName(path: String) {
    #expect(Repository(path) == nil)
}

@Test func theRepositoryOfTheSettingsFileIsAccepted() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../Config/App.xcconfig").standardized
    let settings = try String(contentsOf: root, encoding: .utf8)
    func value(_ key: String) -> String? {
        settings.split(separator: "\n").first { $0.hasPrefix("\(key) = ") }
            .map { String($0.dropFirst(key.count + 3)) }
    }
    let owner = try #require(value("RELEASE_OWNER"))
    let slug = try #require(value("RELEASE_SLUG"))
    #expect(Repository("\(owner)/\(slug)") != nil)
    #expect(AppVersion(try #require(value("MARKETING_VERSION"))) != nil)
}
