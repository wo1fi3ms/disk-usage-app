import Foundation

/// Bir rengin açık, koyu ve "Kontrastı Artır" karşılıkları, `0xRRGGBB`.
/// A colour in light, dark and the two "Increase Contrast" appearances, as `0xRRGGBB`.
public struct Tone: Hashable, Sendable {
    public struct Value: Hashable, Sendable {
        public let rgb: UInt32
        public let opacity: Double

        public init(_ rgb: UInt32, opacity: Double = 1) {
            self.rgb = rgb
            self.opacity = opacity
        }
    }

    public let light: Value
    public let dark: Value
    public let lightContrast: Value
    public let darkContrast: Value

    public init(light: Value, dark: Value, lightContrast: Value, darkContrast: Value) {
        self.light = light
        self.dark = dark
        self.lightContrast = lightContrast
        self.darkContrast = darkContrast
    }
}

/// Listenin ve ekranların renkleri. Açık görünümdeki griler onaylanan çizimden gelir; koyu ve
/// yüksek kontrast karşılıkları kontrast ölçülerek seçildi (`PaletteTests`).
///
/// The colours of the list and the screens. The light greys come from the approved drawing; the
/// dark and high contrast ones were chosen by measured contrast (`PaletteTests`).
public enum Palette {
    /// Liste ve ekran zemini / The background of the list and the screens
    public static let background = Tone(
        light: .init(0xFFFFFF), dark: .init(0x1E1E1E), lightContrast: .init(0xFFFFFF),
        darkContrast: .init(0x1E1E1E))
    /// Sabit mavi "en büyük" demektir; macOS vurgu rengini izlemez
    /// The fixed blue means "largest"; it does not follow the accent colour
    public static let largest = Tone(
        light: .init(0x378ADD), dark: .init(0x378ADD), lightContrast: .init(0x378ADD),
        darkContrast: .init(0x378ADD))
    public static let item = Tone(
        light: .init(0x878787), dark: .init(0x9C9C9C), lightContrast: .init(0x595959),
        darkContrast: .init(0xC8C8C8))
    public static let group = Tone(
        light: .init(0xB3B3B3), dark: .init(0x6E6E6E), lightContrast: .init(0x767676),
        darkContrast: .init(0x919191))
    public static let track = Tone(
        light: .init(0x000000, opacity: 0.07), dark: .init(0xFFFFFF, opacity: 0.12),
        lightContrast: .init(0x000000, opacity: 0.07),
        darkContrast: .init(0xFFFFFF, opacity: 0.12))
    /// Seçili satırın zemini; seçim renkle değil bu gri ve kenarla gösterilir. Dolgu, üstündeki
    /// çubuklar 3:1'i koruyacak kadar açıktır; seçimi asıl kenar taşır.
    ///
    /// The background of the selected row; selection is this grey and the edge, not a colour.
    /// The fill is light enough for the bars on it to keep 3:1; the edge carries the selection.
    public static let selection = Tone(
        light: .init(0x000000, opacity: 0.07), dark: .init(0xFFFFFF, opacity: 0.13),
        lightContrast: .init(0x000000, opacity: 0.07),
        darkContrast: .init(0xFFFFFF, opacity: 0.13))
    /// Ana düğme; üstündeki yazı beyazdır / The primary button; its text is white
    public static let primaryButton = Tone(
        light: .init(0x185FA5), dark: .init(0x185FA5), lightContrast: .init(0x12497F),
        darkContrast: .init(0x12497F))

    /// WCAG karşıtlık oranı, 1 ile 21 arası / The WCAG contrast ratio, 1 to 21
    public static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        let luminances = [luminance(first), luminance(second)].sorted()
        return (luminances[1] + 0.05) / (luminances[0] + 0.05)
    }

    /// Yarı saydam rengin zeminle karışmışı / A translucent colour laid over a background
    public static func composite(_ value: Tone.Value, over background: UInt32) -> UInt32 {
        var result: UInt32 = 0
        for shift in [16, 8, 0] as [UInt32] {
            let top = Double((value.rgb >> shift) & 0xFF)
            let bottom = Double((background >> shift) & 0xFF)
            let mixed = (top * value.opacity + bottom * (1 - value.opacity)).rounded()
            result |= UInt32(mixed) << shift
        }
        return result
    }

    private static func luminance(_ rgb: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 0xFF) / 255
            return value <= 0.04045
                ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
