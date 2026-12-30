/// Grafiklerin tonları. Açık görünümdekiler onaylanan çizimden gelir. Koyu görünümde düzeyler
/// zemine doğru solar; ortadaki daire, içindeki beyaz yazı okunsun diye orta gridir. Birinci
/// düzey `item`, "en büyük" `largest` tonudur, listedeki çubuklarla aynı.
///
/// The tones of the charts. The light ones come from the approved drawing. In dark the levels
/// fade towards the background; the centre is a middle grey, so that the white text in it reads.
/// The first level is `item` and "largest" is `largest`, the same as the bars of the list.
extension Palette {
    public static let chartCentre = Tone(
        light: .init(0x444444), dark: .init(0x5A5A5A), lightContrast: .init(0x2B2B2B),
        darkContrast: .init(0xEDEDED))
    public static let chartDeeper = Tone(
        light: .init(0xB3B3B3), dark: .init(0x6E6E6E), lightContrast: .init(0x767676),
        darkContrast: .init(0x919191))
    /// "N küçük öğe" / "N smaller items"
    public static let chartRest = Tone(
        light: .init(0xD1D1D1), dark: .init(0x4C4C4C), lightContrast: .init(0x8E8E8E),
        darkContrast: .init(0x6E6E6E))
    /// Tarama çizgileri ve noktalar / The scan lines and the dots
    public static let chartPattern = Tone(
        light: .init(0x5E5E5E), dark: .init(0xC4C4C4), lightContrast: .init(0x303030),
        darkContrast: .init(0xF0F0F0))

    /// Dolgunun üstünde okunan yazı: beyaz ya da koyu / The text that reads on a fill
    public static func text(on fill: UInt32) -> UInt32 {
        contrast(fill, 0xFFFFFF) >= contrast(fill, 0x1D1D1F) ? 0xFFFFFF : 0x1D1D1F
    }
}
