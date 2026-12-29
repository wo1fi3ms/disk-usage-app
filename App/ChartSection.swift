import BrowseCore
import ScanCore
import SwiftUI

/// Grafiğin paneldeki yeri hakkında bildikleri / What a chart knows about its place
struct ChartPlace {
    /// Panelin genişliği ve görünen yüksekliği / The width and visible height of the panel
    var size = CGSize(width: ChartPanel.minimumWidth, height: 600)
    var reveal: @MainActor (NodeID) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var chartPlace = ChartPlace()
    /// Saklanan seçim yerine; resimler için / In place of the stored choice, for the pictures
    @Entry var chartKindOverride: ChartKind?
}

/// Ayrıntı panelinin başındaki bölüm: görünüm seçici, grafik ve altındaki açıklama
/// The top of the detail panel: the view picker, the chart and the line below it
struct ChartSection: View {
    @Environment(BrowserModel.self) private var browser: BrowserModel?
    @Environment(\.chartPlace) private var place
    @Environment(\.chartKindOverride) private var override
    @AppStorage(ChartKind.storageKey) private var stored: String?
    @State private var cache = ChartSceneCache()

    var body: some View {
        if let browser {
            let kind = override ?? ChartKind(stored: stored)
            // Panelin 14 puanlık boşluğunun 10'u kalır / 10 of the panel's 14 points stay
            let fitted = ChartPanel.layout(
                kind, width: place.size.width - 20, panelHeight: place.size.height)
            let scene = cache.scene(
                kind, of: browser, size: fitted.size, text: ChartStyle.text,
                otherDataName: Texts.keyed(ItemState.otherSystemData.shortKey))
            VStack(spacing: 8) {
                picker(kind)
                ChartCanvas(
                    browser: browser, scene: scene, scale: fitted.scale,
                    framed: scene.framedIndex(in: browser), reveal: place.reveal
                )
                .frame(
                    width: scene.size.width * fitted.scale + 2 * ChartPanel.margin,
                    height: scene.size.height * fitted.scale + 2 * ChartPanel.margin)
                caption(scene)
                Divider()
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, -4)
        }
    }

    private func picker(_ kind: ChartKind) -> some View {
        Picker("View", selection: Binding(get: { kind }, set: { stored = $0.rawValue })) {
            Label("Nodes", systemImage: "point.3.connected.trianglepath.dotted")
                .tag(ChartKind.nodes)
            Label("Ring", systemImage: "chart.pie").tag(ChartKind.ring)
        }
        .pickerStyle(.segmented)
        .labelStyle(.titleAndIcon)
        .labelsHidden()
        .fixedSize()
    }

    /// Uzun ad ortadan kısaltılır; tamamı hemen alttaki özettedir
    /// A long name is shortened in the middle; it is whole in the summary right below
    private static func short(_ name: String) -> String {
        name.count <= 40 ? name : "\(name.prefix(20))…\(name.suffix(19))"
    }

    private func caption(_ scene: ChartScene) -> some View {
        let name = Self.short(scene.folderName)
        return VStack(spacing: 2) {
            if scene.hasLargest {
                Text("Inside \(name) · blue: the largest item and the largest inside it")
            } else {
                Text("Inside \(name)")
            }
            switch scene.note {
            case .empty: Text("This folder is empty")
            case .takesNoSpace: Text("Nothing here takes space on disk.")
            case .state(let state): Text(Texts.keyed(state.explanationKey))
            case nil: EmptyView()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}
