/// Kataloğun anahtarı ve içine konacak sözler. Anahtar İngilizce cümledir; arayüz karşılığını
/// bulur ve `%@` yerlerine sırayla sözleri koyar.
///
/// A key of the catalog and the words to put into it. The key is the English sentence; the
/// interface looks it up and puts the words into its `%@` places in order.
public struct Phrase: Hashable, Sendable {
    public let key: String
    public let arguments: [String]

    public init(_ key: String, _ arguments: String...) {
        self.key = key
        self.arguments = arguments
    }
}
