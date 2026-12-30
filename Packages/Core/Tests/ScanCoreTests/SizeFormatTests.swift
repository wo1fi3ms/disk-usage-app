import Foundation
import Testing

@testable import ScanCore

struct SizeFormatTests {
    private let english = Locale(identifier: "en_US")
    private let turkish = Locale(identifier: "tr_TR")

    @Test func usesDecimalUnits() {
        #expect(SizeFormat.string(bytes: 1_000_000_000, locale: english) == "1 GB")
    }

    // Ondalık ayırıcı yerel ayardan gelir / The decimal separator follows the locale
    @Test func followsLocale() {
        #expect(SizeFormat.string(bytes: 1_500_000_000, locale: english) == "1.5 GB")
        #expect(SizeFormat.string(bytes: 1_500_000_000, locale: turkish) == "1,5 GB")
    }

    @Test func keepsTheNumberWithItsUnit() {
        let bytes: Int64 = 202_580_000_000
        #expect(SizeFormat.unbroken(bytes: bytes, locale: english) == "202.58\u{00A0}GB")
        #expect(SizeFormat.unbroken(bytes: bytes, locale: turkish) == "202,58\u{00A0}GB")
    }

    @Test func writesZeroAsNumber() {
        #expect(SizeFormat.string(bytes: 0, locale: english).hasPrefix("0"))
    }
}
