import CoreGraphics

/// Ayrıntı panelinin genişliği ve grafiğin paneldeki boyu.
/// The width of the detail panel and the size of the chart in it.
public enum ChartPanel {
    /// En küçük düğüm yerleşimi (352) ve iki yanda 14 puan boşluk
    /// The smallest node layout (352) and 14 points on each side
    public static let minimumWidth = 380.0
    /// Listeye kalması gereken / What the list must keep
    public static let listMinimumWidth = 440.0
    static let automaticShare = 0.4
    static let automaticLimit = 760.0

    /// Grafiğin çevresinde, seçim çerçevesi için / Around the chart, for the selection frame
    public static let margin = 4.0
    /// En küçük pencerede bütün grafik görünsün diye en çok bu kadar küçültülür
    /// The most a chart is scaled down so that all of it shows in the smallest window
    static let minimumScale = 0.85
    /// Grafiğin altında ad ve boyut için kalan / Left below the chart for the name and size
    static let summaryHeight = 220.0
    /// Seçici, alt yazı ve boşluklar / The picker, the caption and the gaps
    static let chromeHeight = 90.0

    /// `chosen` kullanıcının sürüklediği genişliktir; yoksa pencereyle büyür.
    /// `chosen` is the width the user dragged to; without one it grows with the window.
    public static func width(available: Double, chosen: Double?) -> Double {
        let most = max(minimumWidth, available - listMinimumWidth)
        guard let chosen, chosen.isFinite, chosen > 0 else {
            return min(max(available * automaticShare, minimumWidth), min(most, automaticLimit))
        }
        return min(max(chosen, minimumWidth), most)
    }

    /// Grafiğin yerleşileceği boyut ve çizileceği ölçek. `width` grafiğe ayrılan genişlik,
    /// `panelHeight` panelin görünen yüksekliğidir.
    ///
    /// The size to lay a chart out for and the scale to draw it at. `width` is what the chart
    /// gets across, `panelHeight` the visible height of the panel.
    public static func layout(
        _ kind: ChartKind, width: Double, panelHeight: Double
    ) -> (size: CGSize, scale: Double) {
        let inner = max(width - 2 * margin, 1)
        let designWidth = max(inner, 352)
        let widthScale = min(1, inner / designWidth)
        switch kind {
        case .nodes:
            let wanted = min(designWidth * 0.95, panelHeight - summaryHeight)
            let least = min(390, max(panelHeight - chromeHeight, 390 * minimumScale))
            let height = max(wanted, least)
            let designHeight = max(height, 390)
            return (
                CGSize(width: designWidth, height: designHeight),
                min(widthScale, height / designHeight)
            )
        case .ring:
            let radius = min(designWidth / 2, max(170, panelHeight - summaryHeight))
            return (CGSize(width: designWidth, height: radius), widthScale)
        }
    }
}
