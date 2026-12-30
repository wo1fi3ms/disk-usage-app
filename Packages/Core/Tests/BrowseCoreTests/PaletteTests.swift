import Testing

@testable import BrowseCore

private struct Appearance: Sendable {
    let name: String
    let value: @Sendable (Tone) -> Tone.Value
}

private let light = Appearance(name: "light", value: { $0.light })
private let dark = Appearance(name: "dark", value: { $0.dark })
private let lightContrast = Appearance(name: "light contrast", value: { $0.lightContrast })
private let darkContrast = Appearance(name: "dark contrast", value: { $0.darkContrast })
private let appearances = [light, dark, lightContrast, darkContrast]

private func ratio(_ tone: Tone, _ appearance: Appearance) -> Double {
    Palette.contrast(appearance.value(tone).rgb, appearance.value(Palette.background).rgb)
}

@Test func theContrastRatioMatchesKnownValues() {
    #expect(abs(Palette.contrast(0x000000, 0xFFFFFF) - 21) < 0.001)
    #expect(abs(Palette.contrast(0x777777, 0xFFFFFF) - 4.48) < 0.01)
    #expect(Palette.composite(.init(0x000000, opacity: 0.5), over: 0xFFFFFF) == 0x808080)
}

/// Çubuklar metin dışı çizimdir: WCAG 2.1 en az 3:1 ister
/// The bars are non-text graphics: WCAG 2.1 asks for at least 3:1
@Test func theBarsStandOutFromTheBackground() {
    for appearance in appearances {
        #expect(ratio(Palette.item, appearance) >= 3, "item \(appearance.name)")
        #expect(ratio(Palette.largest, appearance) >= 3, "largest \(appearance.name)")
        // Açık görünümdeki grup grisi onaylanan çizimindir (2,1:1); satırın yazısı da söyler
        // The light group grey is that of the approved drawing (2.1:1); the row says it in text
        #expect(ratio(Palette.group, appearance) >= (appearance.name == "light" ? 2 : 3))
    }
}

@Test func increaseContrastRaisesTheContrast() {
    for (normal, raised) in [(light, lightContrast), (dark, darkContrast)] {
        #expect(ratio(Palette.item, raised) > ratio(Palette.item, normal))
        #expect(ratio(Palette.group, raised) > ratio(Palette.group, normal))
    }
}

@Test func theGroupBarIsFainterThanTheItemBars() {
    for appearance in appearances {
        #expect(ratio(Palette.group, appearance) < ratio(Palette.item, appearance))
    }
}

@Test func theWhiteTextOfTheButtonIsReadable() {
    for appearance in appearances {
        let button = appearance.value(Palette.primaryButton).rgb
        #expect(Palette.contrast(button, 0xFFFFFF) >= 4.5, "\(appearance.name)")
    }
}

/// Seçili satırın dolgusu çubukları soldurmaz / The fill of a selected row does not fade the bars
@Test func theBarsStandOutOnASelectedRowToo() {
    for appearance in appearances {
        let row = Palette.composite(
            appearance.value(Palette.selection),
            over: appearance.value(Palette.background).rgb)
        for tone in [Palette.item, Palette.largest] {
            #expect(
                Palette.contrast(appearance.value(tone).rgb, row) >= 3, "\(appearance.name)")
        }
    }
}

private let chartFills = [
    Palette.largest, Palette.item, Palette.chartDeeper, Palette.chartRest, Palette.chartCentre,
]

/// "Kontrastı Artır"da grafiğin her dolgusu zeminden, noktaları her dolgudan, "okunamadı"
/// çizgileri de altındaki açık tondan ayrılır
/// With Increase Contrast every fill of a chart stands out from the background, the dots from
/// every fill, and the "not read" lines from the light tone under them
@Test func increaseContrastMakesEveryChartFillStandOut() {
    for appearance in [lightContrast, darkContrast] {
        for tone in chartFills {
            #expect(ratio(tone, appearance) >= 3, "\(appearance.name) \(tone)")
            let dots = appearance.value(Palette.chartDots(on: tone)).rgb
            #expect(
                Palette.contrast(dots, appearance.value(tone).rgb) >= 3,
                "dots, \(appearance.name) \(tone)")
        }
        let lines = appearance.value(Palette.chartPattern).rgb
        #expect(Palette.contrast(lines, appearance.value(Palette.chartRest).rgb) >= 3)
    }
}

@Test func theTextOnEveryChartFillIsReadable() {
    for appearance in appearances {
        for tone in chartFills {
            let fill = appearance.value(tone).rgb
            #expect(
                Palette.contrast(Palette.text(on: fill), fill) >= 4.5,
                "\(appearance.name) \(tone)")
        }
    }
}
